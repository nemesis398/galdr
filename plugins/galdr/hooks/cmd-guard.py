"""cmd-guard.py: refuses a shell command whose shape is known to hang.

cmd-guard.sh starts it with the PreToolUse hook input on stdin. It looks only
at the command text, in the Bash tool or in a tool named `terminal`, and prints
one JSON line in Claude Code's hook format, or nothing:

  deny     the command would wait forever, for itself, or for a person who has
           not been told; the reason names what to run instead
  ask      a push needs a tap on the user's security key; Claude Code's own
           permission prompt asks for it, and where nobody can answer it the
           call is denied
  context  the command is slow and hides its progress; it still runs

The rules, each from agent commands that hung for minutes to hours:

  wait loop     a loop that sleeps and looks at a file or a process. The agent
                waits for its own job, which run_in_background reports by
                itself. A counted loop of at most 60 s passes, and so does any
                loop in the background or on a remote service.
  pgrep -f      in a loop it matches the shell that runs the loop, so the loop
                waits for itself. Refused in the background too.
  open stdin    Claude Code gives a command /dev/null as stdin, except when
                its text holds "<<", even in quotes: then stdin is a socket
                that never ends, and a cat, grep or rg without a file reads it
                forever. Checked on Claude Code 2.1.352.
  long sleep    over 60 s in the foreground.
  network       curl without --max-time, ssh or scp without BatchMode and
                ConnectTimeout, git push without `timeout`.
  locked agent  a signed commit, or a push whose key lives only in the SSH
                agent, while `ssh-add -l` fails or does not answer. The user
                has to unlock it, so the agent has to say so and stop.
  tap           a push whose key is a security key, asked for and not refused.
                An open ControlMaster connection needs no tap, and a push
                through GIT_SSH_COMMAND or core.sshCommand is not judged.
  firewalld     its D-Bus calls raise a password dialog on the user's screen.

It parses the shell instead of matching patterns, because most commands that
contain these words only quote them: in a message, a search or a heredoc. The
parser knows what the rules need: quotes, heredocs, substitutions, pipes,
redirections, loops, groups, case and `bash -c`. It does not expand variables
and does not look into a remote command.

Fails open on everything: unreadable input, syntax it does not know, an error
of its own. A guard that stops good work gets switched off.
"""

import json
import os
import re
import subprocess
import sys

MAX_SLEEP = 60
AGENT_LIMIT = 5


class Unparsed(Exception):
    """Syntax this parser does not know; the command is let through."""


class Word:
    def __init__(self):
        self.text = ""        # quotes removed, expansions left as written
        self.raw = ""
        self.scripts = []     # commands in $(...), `...` and <(...)

    @property
    def may_vanish(self):
        """An unquoted word that is one substitution and can expand to nothing."""
        return bool(re.match(r"(\$\((?!\()|`)", self.raw)) and self.raw[-1] in ")`"


class Frame:
    """A loop, group, if, case or function around a command."""

    def __init__(self, kind, fed=False):
        self.kind = kind
        self.fed = fed        # its stdin is a pipe or a file
        self.background = False
        self.is_for = False
        self.rounds = None    # how often a for loop runs, when it is countable


class Command:
    def __init__(self, frames, piped, pipeline):
        self.words = []
        self.assigned = {}
        self.redirects = []
        self.frames = frames
        self.piped = piped
        self.pipeline = pipeline
        self.own_background = False

    @property
    def fed(self):
        return (self.piped or any(op.startswith("<") for op, _ in self.redirects)
                or any(f.fed for f in self.frames))

    @property
    def background(self):
        return self.own_background or any(f.background for f in self.frames)


# --- the parser ------------------------------------------------------------

OPERATORS = (";;&", ";;", ";&", "&&", "||", "|&", "&", "|", ";", "\n", "(", ")")
REDIRECT = re.compile(r"(\d*|\{\w+\})(<<<|<<-|<<|<>|<&|>>|>&|>\||<(?!\()|>(?!\()|&>>|&>)")
SEPARATORS = " \t\n;&|()<>"
HEREDOC = re.compile(r"(<<-?)(?!<)[ \t]*(?:'([^'\n]*)'|\"([^\"\n]*)\"|\\?([^\s;&|()<>]+))")


def skip_heredoc(s, i, kind, end_word):
    """The index after the heredoc body that starts at s[i]."""
    while i < len(s):
        end = s.find("\n", i)
        line = s[i:] if end < 0 else s[i:end]
        i = len(s) if end < 0 else end + 1
        if (line.lstrip("\t") if kind == "<<-" else line) == end_word:
            break
    return i


def matching(s, i):
    """The index after the ) that closes the ( before s[i]."""
    depth, heredocs = 1, []
    while i < len(s):
        c = s[i]
        heredoc = HEREDOC.match(s, i) if c == "<" and s[i - 1] != "<" else None
        if heredoc:
            kind, *words = heredoc.groups()
            heredocs.append((kind, next(w for w in words if w is not None)))
            i = heredoc.end()
            continue
        if c == "\n" and heredocs:
            i += 1
            for kind, end_word in heredocs:
                i = skip_heredoc(s, i, kind, end_word)
            heredocs = []
            continue
        if c == "\\":
            i += 1
        elif c == "'":
            i = s.find("'", i + 1)
            if i < 0:
                raise Unparsed
        elif c == '"':
            i = double_quoted(s, i + 1, None) - 1
        elif c == "(":
            depth += 1
        elif c == ")":
            depth -= 1
            if not depth:
                return i + 1
        i += 1
    raise Unparsed


def dollar(s, i, word):
    """Reads the $ expansion at s[i]; returns the index after it."""
    start = i
    if s.startswith("$((", i):
        i = matching(s, i + 2)
    elif s.startswith("$(", i):
        i = matching(s, i + 2)
        if word:
            word.scripts.append(s[start + 2:i - 1])
    elif s.startswith("${", i):
        depth, i = 1, i + 2
        while depth:
            if i >= len(s):
                raise Unparsed
            if s[i] == "\\":
                i += 1
            elif s[i] in "{}":
                depth += 1 if s[i] == "{" else -1
            i += 1
    else:
        i += 1
    if word:
        word.text += s[start:i]
    return i


def backquoted(s, i, word):
    end = s.find("`", i + 1)
    if end < 0:
        raise Unparsed
    if word:
        word.scripts.append(s[i + 1:end])
        word.text += s[i:end + 1]
    return end + 1


def double_quoted(s, i, word):
    """Reads from after the opening quote; returns the index after the closing."""
    while i < len(s):
        c = s[i]
        if c == '"':
            return i + 1
        if c == "\\" and i + 1 < len(s):
            if word:
                word.text += s[i + 1] if s[i + 1] in '"\\$`' else s[i:i + 2]
            i += 2
        elif c == "$":
            i = dollar(s, i, word)
        elif c == "`":
            i = backquoted(s, i, word)
        else:
            if word:
                word.text += c
            i += 1
    raise Unparsed


def read_word(s, i):
    word, start = Word(), i
    while i < len(s):
        c = s[i]
        if c in "<>" and s.startswith("(", i + 1):
            end = matching(s, i + 2)
            word.scripts.append(s[i + 2:end - 1])
            word.text += s[i:end]
            i = end
        elif c in SEPARATORS:
            break
        elif c == "\\":
            if not s.startswith("\n", i + 1):
                word.text += s[i + 1:i + 2]
            i += 2
        elif c == "'" or s.startswith("$'", i):
            first = i + 1 if c == "'" else i + 2
            end = first
            while end < len(s) and s[end] != "'":
                end += 2 if c == "$" and s[end] == "\\" else 1
            if end >= len(s):
                raise Unparsed
            word.text += s[first:end]
            i = end + 1
        elif c == '"':
            i = double_quoted(s, i + 1, word)
        elif c == "$":
            i = dollar(s, i, word)
        elif c == "`":
            i = backquoted(s, i, word)
        else:
            word.text += c
            i += 1
    word.raw = s[start:i]
    return word, i


def tokens(s):
    """Yields ("op", text), ("redirect", op, fd) and ("word", Word)."""
    i, heredocs, delimiter_next = 0, [], None
    while i < len(s):
        c = s[i]
        if c in " \t" or s.startswith("\\\n", i):
            i += 1 if c in " \t" else 2
            continue
        if c == "#":
            end = s.find("\n", i)
            i = len(s) if end < 0 else end
            continue
        m = REDIRECT.match(s, i)
        if m:
            yield "redirect", m.group(2), m.group(1)
            if m.group(2) in ("<<", "<<-"):
                delimiter_next = m.group(2)
            i = m.end()
            continue
        op = next((o for o in OPERATORS if s.startswith(o, i)), None)
        if op:
            i += len(op)
            yield "op", op, None
            if op == "\n":
                for kind, end_word in heredocs:
                    i = skip_heredoc(s, i, kind, end_word)
                heredocs = []
            continue
        word, end = read_word(s, i)
        if end == i:
            raise Unparsed
        i = end
        if delimiter_next:
            heredocs.append((delimiter_next, word.text))
            delimiter_next = None
        yield "word", word, None


def count_rounds(items):
    """How many times `for x in items` runs, or None when that is unknown."""
    total = 0
    for word in items:
        seq = re.fullmatch(r"(?:\$\(|`)\s*seq\s+(\d+)(?:\s+(\d+))?\s*[)`]", word.raw)
        braces = re.fullmatch(r"\{(\d+)\.\.(\d+)\}", word.raw)
        if seq:
            first, last = (seq.group(1), seq.group(2)) if seq.group(2) else (1, seq.group(1))
            total += max(0, int(last) - int(first) + 1)
        elif braces:
            total += abs(int(braces.group(2)) - int(braces.group(1))) + 1
        elif re.search(r"[$`*?\[{]", word.raw):
            return None
        else:
            total += 1
    return total


class Parser:
    def __init__(self, text, frames=()):
        self.commands = []
        self.pipelines = 0
        self.script(text, list(frames))

    def script(self, text, frames):
        """Adds the commands of text, which runs inside the given frames."""
        base = len(frames)
        stack = frames
        toks = list(tokens(text))
        self.pipelines += 1
        piped = False
        current = None        # the simple command being read
        closed = None         # the compound command that just ended
        function_next = False
        i = 0

        def opened(kind):
            nonlocal piped, function_next
            stack.append(Frame(kind, fed=piped or function_next))
            piped = function_next = False

        def close():
            nonlocal closed
            # An unmatched end is syntax this parser got wrong.
            if len(stack) <= base:
                raise Unparsed
            closed = stack.pop()

        while i < len(toks):
            kind, value, _ = toks[i]
            i += 1
            if kind == "redirect":
                if i >= len(toks) or toks[i][0] != "word":
                    raise Unparsed
                target = toks[i][1]
                i += 1
                for inner in target.scripts:
                    self.script(inner, list(stack))
                if closed:
                    closed.fed = closed.fed or value.startswith("<")
                    continue
                if not current:
                    current = self.begin(stack, piped)
                current.redirects.append((value, target.text))
                continue
            if kind == "op":
                if value == "(":
                    if current and len(current.words) == 1 and toks[i:i + 1] and toks[i][1] == ")":
                        # name() starts a function; its caller decides its stdin.
                        self.commands.remove(current)
                        current, function_next = None, True
                        i += 1
                    elif current:
                        raise Unparsed
                    elif toks[i:i + 1] and toks[i][:2] == ("op", "("):
                        i = self.skip_arithmetic(toks, i)
                        closed = Frame("arithmetic")
                    else:
                        opened("group")
                    continue
                if value == ")":
                    current = None
                    close()
                    continue
                if value == "&":
                    if current:
                        current.own_background = True
                    if closed:
                        closed.background = True
                if value in ("|", "|&"):
                    piped = True
                elif value != "\n" or current or closed:
                    piped = False
                    self.pipelines += 1
                current = closed = None
                if value in (";;", ";&", ";;&"):
                    i = self.skip_pattern(toks, i)
                    if i < 0:
                        raise Unparsed
                continue
            word = value.raw
            if not current and not closed:
                if word in ("while", "until"):
                    opened("loop")
                    continue
                if word in ("for", "select"):
                    opened("loop")
                    i = self.for_header(toks, i, stack)
                    continue
                if word == "case":
                    opened("case")
                    while i < len(toks) and not (toks[i][0] == "word" and toks[i][1].raw == "in"):
                        i += 1
                    i = self.skip_pattern(toks, i + 1)
                    if i < 0:
                        raise Unparsed
                    continue
                if word == "if":
                    opened("if")
                    continue
                if word == "{":
                    opened("group")
                    continue
                if word == "function":
                    i += 1
                    if [t[1] for t in toks[i:i + 2]] == ["(", ")"]:
                        i += 2
                    function_next = True
                    continue
                if word in ("then", "else", "elif", "do", "!", "time"):
                    continue
                if word in ("done", "fi", "}", "esac"):
                    close()
                    continue
                if word == "[[":
                    i = self.condition(toks, i, stack, piped)
                    closed = Frame("condition")
                    continue
            if closed:
                raise Unparsed
            for inner in value.scripts:
                self.script(inner, list(stack))
            if not current:
                current = self.begin(stack, piped)
            assignment = re.match(r"(\w+)\+?=", word)
            if assignment and not current.words:
                current.assigned[assignment.group(1)] = value.text[assignment.end():]
                if word.endswith("=") and toks[i:i + 1] and toks[i][:2] == ("op", "("):
                    # An array: its words are data.
                    while i < len(toks) and toks[i][:2] != ("op", ")"):
                        i += 1
                    i += 1
                continue
            current.words.append(value)
        if len(stack) != base:
            raise Unparsed

    def begin(self, stack, piped):
        command = Command(tuple(stack), piped, self.pipelines)
        self.commands.append(command)
        return command

    @staticmethod
    def skip_arithmetic(toks, i):
        """From the second ( of ((...)) to after its closing ))."""
        depth = 1
        while i < len(toks) and depth:
            if toks[i][0] == "op":
                depth += {"(": 1, ")": -1}.get(toks[i][1], 0)
            i += 1
        if depth:
            raise Unparsed
        return i

    @staticmethod
    def skip_pattern(toks, i):
        """To after the ) of the next case pattern, or to esac."""
        while i < len(toks) and toks[i][:2] == ("op", "\n"):
            i += 1
        if i < len(toks) and toks[i][0] == "word" and toks[i][1].raw == "esac":
            return i
        while i < len(toks):
            if toks[i][:2] == ("op", ")"):
                return i + 1
            i += 1
        return -1

    def for_header(self, toks, i, stack):
        stack[-1].is_for = True
        if toks[i:i + 1] and toks[i][0] == "op":
            return self.skip_arithmetic(toks, i + 1)
        items = []
        i += 1
        while i < len(toks) and toks[i][0] == "word":
            items.append(toks[i][1])
            for inner in toks[i][1].scripts:
                self.script(inner, list(stack[:-1]))
            i += 1
        stack[-1].rounds = count_rounds(items[1:])
        return i

    def condition(self, toks, i, stack, piped):
        """[[ ... ]], whose && and ( are not the shell's."""
        command = self.begin(stack, piped)
        command.words.append(toks[i - 1][1])
        while i < len(toks):
            kind, value, _ = toks[i]
            i += 1
            if kind == "word":
                for inner in value.scripts:
                    self.script(inner, list(stack))
                command.words.append(value)
                if value.raw == "]]":
                    return i
        raise Unparsed


# --- what a command is -----------------------------------------------------

# The flags of each prefix that take a value as their own word.
PREFIXES = {
    "env": ("-u", "-C", "-S"), "command": (), "exec": ("-a",), "nohup": (), "time": ("-f", "-o"),
    "nice": ("-n",), "ionice": ("-c", "-n"), "setsid": (), "stdbuf": ("-i", "-o", "-e"),
    "timeout": ("-k", "-s"), "gtimeout": ("-k", "-s"),
    "sudo": ("-u", "-g", "-h", "-p", "-C", "-T", "-U", "-D", "-R"),
}


class Call:
    """A simple command with its prefixes (sudo, timeout, nix develop -c) off."""

    def __init__(self, command):
        self.command = command
        self.limited = self.sudo = False
        self.assigned = dict(command.assigned)
        words = list(command.words)
        while words:
            name = os.path.basename(words[0].text)
            if name in PREFIXES:
                if name in ("timeout", "gtimeout"):
                    self.limited = True
                if name == "sudo":
                    self.sudo = True
                rest = words[1:]
                if name == "command" and rest and rest[0].text in ("-v", "-V"):
                    break
                while rest and (rest[0].text.startswith("-") or re.match(r"\w+=", rest[0].text)):
                    if "=" in rest[0].text and not rest[0].text.startswith("-"):
                        key, _, value = rest[0].text.partition("=")
                        self.assigned[key] = value
                    rest = rest[2 if rest[0].text in PREFIXES[name] else 1:]
                words = rest[1:] if name in ("timeout", "gtimeout") else rest
                continue
            if name == "nix" and len(words) > 1 and words[1].text in ("develop", "shell"):
                at = [n for n, w in enumerate(words) if w.text in ("-c", "--command")]
                if at and words[at[0] + 1:]:
                    words = words[at[0] + 1:]
                    continue
            break
        self.words = words
        self.name = os.path.basename(words[0].text) if words else ""
        self.args = [w.text for w in words[1:]]

    def has(self, *flags):
        return any(a in flags for a in self.args)


def operands(call, with_value):
    """The words of a call that are neither flags nor a flag's value.

    with_value holds the short letters and long names that take one.
    """
    found, words, i = [], call.words[1:], 0
    while i < len(words):
        text = words[i].text
        i += 1
        if text == "--":
            return found + words[i:]
        if text.startswith("--"):
            if text[2:] in with_value:
                i += 1
        elif text.startswith("-") and len(text) > 1:
            for n, letter in enumerate(text[1:], 2):
                if letter in with_value:
                    if n == len(text):
                        i += 1
                    break
        else:
            found.append(words[i - 1])
    return found


def short_flag(call, letter, with_value=""):
    """Whether -x is given, alone or in a cluster such as -sSx."""
    for arg in call.args:
        if re.match(r"-[^-]", arg):
            for c in arg[1:]:
                if c == letter:
                    return True
                if c in with_value:
                    break
    return False


GREP_VALUES = {*"efmABCdD", "regexp", "file", "max-count", "after-context", "before-context", "context",
               "include", "exclude", "exclude-dir", "color", "label", "binary-files", "directories"}
RG_VALUES = {*"efmABCgtTjMrdE", "regexp", "file", "max-count", "after-context", "before-context",
             "context", "glob", "iglob", "type", "type-not", "threads", "max-columns", "replace",
             "max-depth", "encoding", "sort", "sortr", "color", "colors", "max-filesize", "pre",
             "engine", "type-add", "context-separator", "path-separator"}


def read_files(call):
    """The file operands of a reader, or None when it is no reader of stdin."""
    if call.name == "cat":
        return [w for w in operands(call, ()) if w.text != "-"]
    if call.name in ("grep", "egrep", "fgrep", "rg"):
        rg = call.name == "rg"
        if call.has("--help", "--version", "-V", "--files", "--type-list"):
            return None
        if not rg and (short_flag(call, "r", "efmABCdD") or short_flag(call, "R", "efmABCdD")
                       or call.has("--recursive")):
            return None
        values = RG_VALUES if rg else GREP_VALUES
        found = operands(call, values)
        given = (short_flag(call, "e", "fmABC") or short_flag(call, "f", "emABC")
                 or any(a.startswith(("--regexp", "--file=")) or a == "--file" for a in call.args))
        return found if given else found[1:]
    return None


def seconds(text):
    """The length of one sleep argument, or None when it is not literal."""
    if text in ("infinity", "inf"):
        return float("inf")
    m = re.fullmatch(r"(\d*\.?\d+|\d+\.)([smhd]?)", text)
    return float(m.group(1)) * {"": 1, "s": 1, "m": 60, "h": 3600, "d": 86400}[m.group(2)] if m else None


def slept(call):
    """The seconds a call sleeps; 0 for another command, None for unknown."""
    if call.name == "sleep":
        parts = [seconds(a) for a in call.args]
        return None if None in parts else sum(parts)
    if call.name == "read" and "-t" in call.args[:-1] and ("<", "/dev/zero") in call.command.redirects:
        return seconds(call.args[call.args.index("-t") + 1])
    return 0


def looks_at_own_job(call):
    if call.name in ("pgrep", "pidof", "ps"):
        return True
    if call.name == "kill":
        return call.has("-0")
    if call.name in ("test", "[", "[["):
        return call.has("-f", "-e", "-s")
    if call.command.piped:
        return False
    if call.name in ("tail", "head", "wc"):
        return bool(operands(call, ("n", "c", "lines", "bytes")))
    return bool(read_files(call))


SLOW_SCRIPT = re.compile(r"(^|[/._-])(tests?|smoke|e2e|spec)([/._-]|$)")


def is_nix_build(call):
    return (call.name in ("nix-build", "nixos-rebuild", "darwin-rebuild")
            or call.name == "nix" and (call.args[:1] == ["build"] or call.args[:2] == ["flake", "check"]))


def is_flutter(call):
    return call.name == "flutter" and call.args[:1] in (["test"], ["build"], ["drive"])


def is_slow(call):
    name, args = call.name, call.args
    first = args[0] if args else ""
    if is_nix_build(call) or is_flutter(call) or name in ("pytest", "vitest", "jest", "ctest"):
        return True
    if name in ("go", "cargo", "dotnet", "swift", "gradle", "gradlew", "mvn", "bun", "deno"):
        return first in ("test", "build", "nextest", "check")
    if name in ("npm", "pnpm", "yarn", "npx"):
        return any(re.match(r"(test|build|e2e|check|vitest|jest|playwright)", a) for a in args[:3])
    if name == "make":
        return not args or any(a in ("test", "check", "build", "all") for a in args)
    if re.fullmatch(r"python[\d.]*", name) and "-m" in args[:-1]:
        return args[args.index("-m") + 1] in ("pytest", "unittest")
    if re.fullmatch(r"(node|bash|sh|python[\d.]*)", name) and not call.has("-c", "-e"):
        script = next((a for a in args if not a.startswith("-")), "")
        return bool(SLOW_SCRIPT.search(script))
    return False


# --- the rules -------------------------------------------------------------

WAIT_LOOP = (
    "This loop waits in the foreground for a job of your own. Start the job with run_in_background: true; "
    "you are told when it ends. To wait for a line in a log, use the Monitor tool."
)
OWN_SHELL = (
    "`pgrep -f` in a loop matches its own shell, whose command line holds the pattern, so the loop never ends. "
    "Start the job with run_in_background: true and wait for its notice."
)
OPEN_STDIN = (
    "`{}` has no file to read here. The command holds a heredoc, so its stdin is a socket that never closes, "
    "and this would wait forever. Name the file or folder, or add </dev/null."
)
LONG_SLEEP = (
    "A foreground sleep over 60 s only blocks you. Start the job with run_in_background: true and wait "
    "for its notice."
)
CURL = "curl needs a time limit: add --max-time <seconds> (-m)."
SSH = (
    "{} needs `-o BatchMode=yes -o ConnectTimeout=10`, so it fails instead of waiting for a password "
    "or a dead host."
)
PUSH = (
    "git push can wait for a person or a hook without a word. Run it as `timeout 300 git push ...`; when a "
    "pre-push hook runs tests, use a longer limit and run_in_background: true."
)
AGENT = (
    "This needs the user: the SSH agent {}, so `git {}` would hang or fail. Do not retry on your own. Tell the "
    "user to unlock the agent (for example the password manager that holds the key) or to connect the machine "
    "it is forwarded from, stop, and run the command again once they say it is done. Do not work around it with "
    "--no-gpg-sign."
)
TAP = (
    "This push to {} needs a tap on your security key. Is the key in? The push starts when you approve, "
    "so be ready to touch it."
)
FIREWALL = (
    "Without root, firewalld asks through a password dialog on the user's screen and blocks until it is answered. "
    "Use `systemctl is-active firewalld` or read /etc/firewalld/zones/, or ask the user to run it."
)
HIDDEN = (
    "`tail` shows nothing until the command ends, so a slow run and a dead one look the same. Next time write to a "
    "log file and read that afterwards."
)
SLOW = (
    "This can take longer than the tool's time limit. Next time start it with run_in_background: true "
    "and wait for its notice."
)


def loop_problems(calls, background):
    loops = []
    for call in calls:
        for frame in call.command.frames:
            if frame.kind == "loop" and frame not in loops:
                loops.append(frame)
    for loop in loops:
        inside = [c for c in calls if loop in c.command.frames]
        for c in inside:
            if c.name == "pgrep" and short_flag(c, "f", "dgGPstuUF") \
                    and not any("[" in w.text for w in operands(c, "dgGPstuUF")):
                yield OWN_SHELL
        naps = [slept(c) for c in inside]
        if background or loop.background or not any(n is None or n for n in naps):
            continue
        if inside and inside[0].name == "read" and loop.fed:
            continue
        # A for loop that never leaves early paces its work; it waits for nothing.
        if loop.is_for and not any(c.name in ("break", "exit", "return") for c in inside):
            continue
        if loop.rounds is not None and None not in naps and loop.rounds * sum(naps) <= MAX_SLEEP:
            continue
        if any(looks_at_own_job(c) for c in inside):
            yield WAIT_LOOP


def network_problem(call):
    if call.name == "curl":
        values = "AbcCdDeEFHKoPQrtTuUwxXyYzh"
        unknown = any(re.fullmatch(r"\$\w+|\"?\$\{\w+\[@\]\}\"?", w.raw) for w in call.words[1:])
        if not (call.limited or unknown or short_flag(call, "m", values) or not call.args
                or any(a.startswith("--max-time") for a in call.args)
                or call.has("--version", "-V", "--help", "-h")):
            return CURL
    if call.name in ("ssh", "scp"):
        # ssh's own options end at the host; what follows is the remote command.
        options, words, i = [], call.args, 0
        values = "BbcDEeFIiJLlmOoPpQRSWwX"
        while i < len(words) and (words[i].startswith("-") or call.name == "scp"):
            options.append(words[i])
            if re.fullmatch(r"-[A-Za-z]*[%s]" % values, words[i]):
                options[-1] += " " + "".join(words[i + 1:i + 2])
                i += 1
            i += 1
        given = " ".join(options)
        if re.search(r"(^| )-[A-Za-z]*[GVQO]( |$)", given) or not words or "$" in given and "[@]" in given:
            return None
        if not re.search(r"BatchMode[= ]yes", given, re.I) \
                or not (call.limited or re.search(r"ConnectTimeout[= ]\d", given, re.I)):
            return SSH.format(call.name)
    return None


def firewall_problem(call):
    if call.sudo or os.geteuid() == 0:
        return None
    if call.name == "firewall-cmd" and not call.has("--version", "-V", "--help", "-h"):
        return FIREWALL
    if call.name in ("busctl", "gdbus", "dbus-send") and "firewalld" in " ".join(call.args).lower():
        return FIREWALL
    return None


def output(args, env, limit=2):
    try:
        done = subprocess.run(args, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                              stderr=subprocess.DEVNULL, timeout=limit, check=False)
        return done.stdout.decode("utf-8", "replace").strip() if done.returncode == 0 else ""
    except (OSError, subprocess.TimeoutExpired):
        return ""


class Git:
    """A git call: its own options, its subcommand, and the folder it runs in."""

    def __init__(self, call, folder):
        self.options, args = [], list(call.args)
        while args and args[0].startswith("-"):
            take = 2 if args[0] in ("-C", "-c", "--git-dir", "--work-tree", "--namespace") else 1
            self.options += args[:take]
            args = args[take:]
        self.verb, self.args = (args[0], args[1:]) if args else ("", [])
        self.folder = folder
        self.env = {**os.environ, **{k: v for k, v in call.assigned.items() if "$" not in v}}

    def ask(self, *args):
        return output(["git", "-C", self.folder, *self.options, *args], self.env)

    def signs_with_agent(self):
        if self.verb not in ("commit", "merge", "rebase", "cherry-pick", "revert", "am"):
            return False
        if any(a in ("--abort", "--quit", "--ff-only", "--dry-run", "--no-gpg-sign", "-h", "--help")
               for a in self.args):
            return False
        asked = any(re.match(r"(-S|--gpg-sign)", a) for a in self.args)
        if not asked and self.ask("config", "--type=bool", "--get", "commit.gpgsign") != "true":
            return False
        if self.ask("config", "--get", "gpg.format") != "ssh":
            return False
        key = self.ask("config", "--type=path", "--get", "user.signingkey")
        if key.startswith(("key::", "ssh-", "sk-", "ecdsa-")):
            return True
        # A .pub whose private half lies beside it is signed from disk.
        return key.endswith(".pub") and not os.path.exists(key[:-4])

    def push_host(self):
        """ssh's arguments for the host a push goes to, or None for no plain ssh."""
        if self.verb != "push" or self.env.get("GIT_SSH_COMMAND") or self.env.get("GIT_SSH") \
                or self.ask("config", "--get", "core.sshCommand"):
            return None
        words = [a for a in self.args if not a.startswith("-")]
        remote = words[0] if words else "origin"
        url = self.ask("remote", "get-url", "--push", remote) or remote
        m = re.match(r"ssh://((?:[^@/]+@)?[^/:]+)(?::(\d+))?", url)
        if m:
            return (["-p", m.group(2)] if m.group(2) else []) + [m.group(1)]
        m = re.match(r"((?:[^@/:]+@)?[^/:]+):(?!//)", url)
        return [m.group(1)] if m else None


class Login:
    """How ssh would sign in to a host, from its own view of the config.

    Nothing here connects: -G prints the config and -O check asks the local
    control socket. Without an answer from ssh nothing is claimed.
    """

    def __init__(self, host, env):
        config = output(["ssh", "-G", *host], env)
        self.name = host[-1].rpartition("@")[2]
        self.agent_only = self.needs_tap = False
        self.env = env
        listed = [os.path.expanduser(k) for k in re.findall(r"^identityfile (.+)$", config, re.M)]
        if not listed or self.connected(host):
            return
        # A listed .pub names a key in the agent, unless its private half lies beside it.
        self.agent_only = not any(os.path.exists(k[:-4] if k.endswith(".pub") else k) for k in listed)
        first = next((k for k in listed if os.path.exists(k)), None)
        if first:
            self.needs_tap = self.is_security_key(first if first.endswith(".pub") else first + ".pub")
        agent = re.search(r"^identityagent ([/~].*)$", config, re.M)
        if agent:
            self.env = {**env, "SSH_AUTH_SOCK": os.path.expanduser(agent.group(1))}

    def connected(self, host):
        try:
            return subprocess.run(["ssh", "-O", "check", *host], env=self.env, stdin=subprocess.DEVNULL,
                                  stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                                  timeout=2, check=False).returncode == 0
        except (OSError, subprocess.TimeoutExpired):
            return False

    @staticmethod
    def is_security_key(public):
        try:
            with open(public, encoding="utf-8", errors="replace") as f:
                return f.readline().startswith("sk-")
        except OSError:
            return False


def agent_state(env):
    """What is wrong with the SSH agent, in words, or None."""
    try:
        status = subprocess.run(["ssh-add", "-l"], env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                stderr=subprocess.DEVNULL, timeout=AGENT_LIMIT, check=False).returncode
    except subprocess.TimeoutExpired:
        return "does not answer"
    except OSError:
        return None
    return {0: None, 1: "holds no key (it is locked or empty)"}.get(status, "cannot be reached")


def git_problems(calls, text, cwd):
    """Yields ("deny", reason) and ("ask", question) for the git calls."""
    folder, checked = cwd, False
    # A command that sets signing or the agent up itself is not judged by the
    # state from before it ran.
    prepared = re.search(r"gpgsign\s+(false|no|0)|GIT_CONFIG_|SSH_AUTH_SOCK=", text)
    for call in calls:
        if call.name == "cd" and not call.command.piped:
            target = call.args[0] if call.args else "~"
            target = re.sub(r"^(\$HOME|\$\{HOME\})(?=/|$)", "~", target)
            folder = os.path.normpath(os.path.join(folder, os.path.expanduser(target)))
        if call.name != "git":
            continue
        git = Git(call, folder if os.path.isdir(folder) else cwd)
        if git.verb == "push" and not call.limited and not any(a in ("-h", "--help") for a in git.args):
            yield "deny", PUSH
        if checked or prepared:
            continue
        host = git.push_host()
        login = Login(host, git.env) if host else None
        if git.signs_with_agent() or login and login.agent_only:
            checked = True
            state = agent_state(login.env if login else git.env)
            if state:
                yield "deny", AGENT.format(state, git.verb)
        if login and login.needs_tap:
            yield "ask", TAP.format(login.name)


def judge(text, background, cwd):
    """The reasons to refuse it, the questions for the user, and the notes."""
    calls, scripts = [], [(text, ())]
    while scripts:
        script, frames = scripts.pop()
        for command in Parser(script, frames).commands:
            call = Call(command)
            calls.append(call)
            if call.name in ("bash", "sh", "zsh", "dash"):
                at = [n for n, a in enumerate(call.args) if re.fullmatch(r"-[a-z]*c", a)]
                if at and len(call.args) > at[0] + 1:
                    shell = Frame("shell", fed=command.fed)
                    shell.background = command.background
                    scripts.append((call.args[at[0] + 1], command.frames + (shell,)))

    refuse = list(loop_problems(calls, background))
    notes = []
    stdin_given = False
    for call in calls:
        command = call.command
        foreground = not (background or command.background)
        if call.name == "" and any(w.text == "exec" for w in command.words):
            stdin_given = stdin_given or any(op.startswith("<") for op, _ in command.redirects)
        if "<<" in text and not command.fed and not stdin_given:
            files = read_files(call)
            if files is not None and all(w.may_vanish for w in files):
                shown = "cat > /dev/null" if call.name == "cat" and (">", "/dev/null") in command.redirects else call.name
                refuse.append(OPEN_STDIN.format(shown))
        if foreground and (slept(call) or 0) > MAX_SLEEP:
            refuse.append(LONG_SLEEP)
        refuse += [p for p in (network_problem(call), firewall_problem(call)) if p]
        if is_slow(call):
            # A pipeline id belongs to one script, so the frames tell two apart.
            if any(c.name == "tail" and c.command.piped and c.command.pipeline == command.pipeline
                   and c.command.frames == command.frames for c in calls):
                notes.append(HIDDEN)
            if foreground and (is_nix_build(call) or is_flutter(call)):
                notes.append(SLOW)
    ask = []
    for verdict, reason in git_problems(calls, text, cwd):
        (refuse if verdict == "deny" else ask).append(reason)
    return tuple(list(dict.fromkeys(reasons)) for reasons in (refuse, ask, notes))


def main():
    call = json.load(sys.stdin)
    given = call["tool_input"]
    if call["tool_name"] not in ("Bash", "terminal") or not isinstance(given["command"], str):
        return
    background = bool(given.get("run_in_background") or given.get("background"))
    refuse, ask, notes = judge(given["command"], background, call.get("cwd") or os.getcwd())
    if refuse:
        answer = {"permissionDecision": "deny", "permissionDecisionReason": "cmd-guard: " + "\n".join(refuse)}
    elif ask:
        answer = {"permissionDecision": "ask", "permissionDecisionReason": "cmd-guard: " + "\n".join(ask)}
    elif notes:
        answer = {"additionalContext": "cmd-guard: " + "\n".join(notes)}
    else:
        return
    print(json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse", **answer}}))


if __name__ == "__main__":
    try:
        main()
    except Exception:  # pylint: disable=broad-except
        pass
