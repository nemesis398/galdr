#!/usr/bin/env bash
# Tests for cmd-guard, one directory up: the PreToolUse hook that refuses a
# Bash command whose shape is known to hang.
#
# Why these cases: the shapes are those of agent commands that really hung,
# some for hours, with the names and paths replaced. Each rule has at least one
# command that is refused and one near miss that must run, because a guard
# that refuses good commands gets switched off.
#
# The hook runs with a sandboxed HOME and a PATH of links, with stand-ins for
# ssh-add (its exit status is AGENT_RC, or it hangs) and ssh (-G prints
# SSH_G, -O check exits with MASTER_RC). git is the real one and reads only the sandbox's config. Nothing
# touches the user's agent, keys or the network.
#
# Run:  bash cmd-guard.test.sh          (exit 0 = all green)
# CMD_GUARD_UNDER_TEST=<file> tests another copy, for mutation runs.
# The sandbox lives under ${TMPDIR:-/tmp} and is removed on exit.

# The cases are shell code in single quotes, meant to stay unexpanded, and the
# checks are eval'd.
# shellcheck disable=SC2016,SC2034

set -uo pipefail

SELF=$(readlink -f "$0")
HERE=${SELF%/*}
PLUGIN=${HERE%/*/*}
HOOK=${CMD_GUARD_UNDER_TEST:-$PLUGIN/hooks/cmd-guard.sh}
[ -f "$HOOK" ] || { echo "missing $HOOK" >&2; exit 2; }

SB=$(mktemp -d "${TMPDIR:-/tmp}/cmd-guard-test.XXXXXX")
# Resolved, as macOS keeps /tmp and /var/folders under /private.
SB=$(readlink -f "$SB")
trap 'rm -rf -- "$SB"' EXIT

pass=0 fail=0
ok()  { printf '  \e[32m✓\e[0m %s\n' "$1"; pass=$((pass + 1)); }
bad() { printf '  \e[31m✗\e[0m %s\n%s\n' "$1" "$2"; fail=$((fail + 1)); }

# --- the sandbox -----------------------------------------------------------

SYS=$SB/sys STUBS=$SB/stubs
mkdir -p "$SYS" "$STUBS" "$SB/home/.ssh" "$SB/repo" "$SB/plain"
for t in bash env python3 git sleep; do
    p=$(type -P "$t") || { echo "the tests need $t, which is not installed" >&2; exit 2; }
    ln -s "$p" "$SYS/$t"
done
type -P jq >/dev/null || { echo "the tests need jq" >&2; exit 2; }
{ printf '#!%s\n' "$BASH"; cat <<'EOF'
echo "$*${SSH_AUTH_SOCK:+ $SSH_AUTH_SOCK}" >>"$CALLS"
[[ ${AGENT_RC:-0} == hang ]] && exec sleep 30
exit "${AGENT_RC:-0}"
EOF
} >"$STUBS/ssh-add"
{ printf '#!%s\n' "$BASH"; cat <<'EOF'
[[ "$1 $2" == "-O check" ]] && exit "${MASTER_RC:-255}"
[[ $1 == -G ]] || exit 99
[[ -n ${SSH_G:-} ]] || exit 255
printf '%s\n' "$SSH_G"
EOF
} >"$STUBS/ssh"
chmod +x "$STUBS/ssh-add" "$STUBS/ssh"

G() { env -i HOME="$SB/home" PATH="$SYS" git "$@"; }
G config --global init.defaultBranch main
G init -q "$SB/repo"
G -C "$SB/repo" config commit.gpgsign true
G -C "$SB/repo" config gpg.format ssh
G -C "$SB/repo" config user.signingkey 'key::ssh-ed25519 AAAAexample'
G -C "$SB/repo" remote add origin git@git.example.org:alice/demo.git
G init -q "$SB/plain"
G -C "$SB/plain" remote add origin https://git.example.org/alice/demo.git

CWD=$SB/plain BG=false TOOL=Bash ENVS=()

# run COMMAND: the hook on one call; sets $out, $err, $rc, $ms and $verdict
# (deny, ask, warn, pass or broken) with $why, the text the model reads.
run() {
    local t0=${EPOCHREALTIME//[.,]/}
    : >"$SB/calls"
    out=$(jq -nc --arg c "$1" --arg d "$CWD" --arg t "$TOOL" --argjson b "$BG" \
        '{hook_event_name: "PreToolUse", tool_name: $t, cwd: $d, tool_input: {command: $c, run_in_background: $b}}' |
        env -i HOME="$SB/home" PATH="$STUBS:$SYS" CALLS="$SB/calls" \
            "${ENVS[@]}" bash "$HOOK" 2>"$SB/err")
    rc=$?
    ms=$(((${EPOCHREALTIME//[.,]/} - t0) / 1000))
    err=$(<"$SB/err")
    verdict=broken why=""
    if [[ $rc == 0 && -z $err ]]; then
        if [[ -z $out ]]; then
            verdict=pass
        elif jq -e '.hookSpecificOutput | .hookEventName == "PreToolUse" and .permissionDecision == "deny"' >/dev/null 2>&1 <<<"$out"; then
            verdict=deny why=$(jq -r '.hookSpecificOutput.permissionDecisionReason' <<<"$out")
        elif jq -e '.hookSpecificOutput | .hookEventName == "PreToolUse" and .permissionDecision == "ask"' >/dev/null 2>&1 <<<"$out"; then
            verdict=ask why=$(jq -r '.hookSpecificOutput.permissionDecisionReason' <<<"$out")
        elif jq -e '.hookSpecificOutput | .hookEventName == "PreToolUse" and (has("permissionDecision") | not) and (.additionalContext | length > 0)' >/dev/null 2>&1 <<<"$out"; then
            verdict=warn why=$(jq -r '.hookSpecificOutput.additionalContext' <<<"$out")
        fi
    fi
}
# expect VERDICT NAME COMMAND [WORDS]: the verdict, and WORDS in its text.
expect() {
    run "$3"
    if [[ $verdict == "$1" && $why == *"${4:-}"* ]]; then ok "$1: $2"; else
        bad "$1: $2" "    command: $3
    verdict: $verdict (rc $rc, $ms ms), wanted: $1 ${4:+with \"$4\"}
    out: $out
    err: $err"; fi
}
deny() { expect deny "$@"; }
runs() { expect pass "$@"; }
warn() { expect warn "$@"; }
asks() { expect ask "$@"; }
check() { if eval "$2"; then ok "$1"; else bad "$1" "    verdict: $verdict rc: $rc ms: $ms
    out: $out
    err: $err"; fi; }

echo "cmd-guard: loops that wait for an own job"

LOOP="run_in_background"
deny "a counted loop that greps a log" \
    'for i in $(seq 1 46); do grep -q "^EXIT" diag.log && break; sleep 5; done; tail -5 diag.log' "$LOOP"
deny "an until loop on a log" 'until grep -q "^EXIT" run.log; do sleep 5; done' "$LOOP"
deny "a loop over several lines" $'nix build .#x > b.log 2>&1 &\nwhile ! grep -q done b.log\ndo\n  sleep 3\ndone' "$LOOP"
deny "a loop that tails the log into grep" 'while true; do tail -1 out.log | grep -q EXIT && break; sleep 10; done' "$LOOP"
deny "a loop on a file that has to appear" 'while [ ! -f done.flag ]; do sleep 2; done' "$LOOP"
deny "a loop on a file, with [[" 'until [[ -s out.json ]]; do sleep 2; done' "$LOOP"
deny "a loop on a process id" 'while kill -0 4242 2>/dev/null; do sleep 5; done' "$LOOP"
deny "a loop inside bash -c" "timeout 600 bash -c 'until grep -q ok run.log; do sleep 5; done'" "$LOOP"
deny "the grep sits in a substitution" 'while [ "$(grep -c ok run.log)" -lt 3 ]; do sleep 5; done' "$LOOP"
deny "read -t on /dev/zero instead of sleep" 'until grep -q ok run.log; do read -t 10 </dev/zero; done' "$LOOP"
runs "a short counted loop, 10 s at most" 'for i in {1..10}; do grep -q ready srv.log && break; sleep 1; done'
runs "a loop that paces calls over files" 'for f in a.md b.md *.txt; do cat "$f" | wc -l; sleep 5; done'
runs "a loop on a remote service" 'until curl -m 2 -fsS http://127.0.0.1:8080/health; do sleep 1; done'
runs "a loop without sleep" 'for f in *.log; do grep -q EXIT "$f" && echo "$f"; done'
runs "a loop that is only quoted" "rg -n 'until grep -q x log; do sleep 5; done' notes.md"
runs "a loop in a heredoc body" $'cat > wait.sh <<\'E\'\nuntil grep -q ok run.log; do sleep 5; done\nE'
BG=true
runs "the same loop in the background" 'until grep -q "^EXIT" run.log; do sleep 5; done'

echo "cmd-guard: pgrep -f in a loop"

deny "until ! pgrep -f, in the background too" "until ! pgrep -f 'unittest -v test_modes'; do sleep 2; done" "its own shell"
BG=false
deny "while pgrep -f" "while pgrep -f 'unittest -v test_modes' >/dev/null; do sleep 2; done" "its own shell"
deny "combined flags" 'while pgrep -af smoke.mjs; do sleep 2; done' "its own shell"
runs "pgrep -f outside a loop" 'pgrep -af "node smoke.mjs"'
BG=true
runs "a bracket keeps the pattern from matching itself" "while pgrep -f '[u]nittest -v'; do sleep 2; done"
BG=false

echo "cmd-guard: a stdin that never closes"

H=$'\nE'
deny "cat > /dev/null before a heredoc" $'cat > /dev/null; podman exec -i web sh <<"E"\nid'"$H" "/dev/null"
deny "a bare cat beside a heredoc" $'cat; python3 - <<E\nprint(1)'"$H" "stdin"
deny "cat -" $'python3 - <<E\nprint(1)\nE\ncat - > out.txt' "stdin"
deny "rg without a path after a heredoc" $'python3 - <<\'E\'\nprint(1)\nE\nrg -n \'pattern\' --glob \'*.go\' -l' "stdin"
deny "grep without a file" $'cat > a.txt <<E\nx\nE\ngrep -n x' "stdin"
deny "grep -e without a file" $'cat > a.txt <<E\nx\nE\ngrep -n -e x' "stdin"
deny "grep whose only file is a substitution that may be empty" \
    $'cat > a.nix <<E\nx\nE\ngrep -n "_iNote" $(nix eval --raw .#x 2>/dev/null)' "stdin"
deny "a heredoc marker in quotes opens the stdin too" 'echo "<<E"; cat' "stdin"
BG=true
deny "in the background it hangs as well" $'cat; python3 - <<E\nprint(1)'"$H" "stdin"
BG=false
runs "a bare cat without a heredoc reads /dev/null" 'cat'
runs "cat fed by its heredoc" $'cat > a.txt <<E\nx'"$H"
runs "cat in a pipe" $'python3 - <<E | cat\nprint(1)'"$H"
runs "cat in a group that is piped into" $'python3 - <<E | { read -r a; cat; }\nprint(1)'"$H"
runs "cat in a loop that reads a file" $'cat > a <<E\nx\nE\nwhile read -r l; do cat; done < a'
runs "cat with </dev/null" $'cat </dev/null; python3 - <<E\nprint(1)'"$H"
runs "cat of a file" $'cat a.txt; python3 - <<E\nprint(1)'"$H"
runs "rg with a path" $'python3 - <<E\nprint(1)\nE\nrg -n pattern --glob "*.go" -l .'
runs "rg --files" $'python3 - <<E\nprint(1)\nE\nrg --files'
runs "grep -r searches the folder" $'python3 - <<E\nprint(1)\nE\ngrep -rn pattern'
runs "grep with flags that take a value" $'python3 - <<E\nprint(1)\nE\ngrep -n -A 3 -e x a.txt'
runs "grep on a substitution beside a file" $'python3 - <<E\nprint(1)\nE\ngrep -n x /dev/null $(ls)'
runs "a function body" $'show() { cat; }\nshow <<E\nx'"$H"

echo "cmd-guard: long sleeps"

deny "sleep 200" './serve & sleep 200; cat out.log' "60 s"
deny "sleep 5m" 'sleep 5m' "60 s"
deny "sleep infinity" 'sleep infinity' "60 s"
runs "sleep 60" 'sleep 60; cat out.log'
runs "a sleep that is itself in the background" 'sleep 300 &'
runs "a sleep of unknown length" 'sleep "$n"'
BG=true
runs "a long sleep in the background" 'sleep 900'
BG=false

echo "cmd-guard: network calls without a limit"

deny "curl without a limit" 'curl -s https://api.example.org/v1 | jq .' "--max-time"
deny "--connect-timeout alone" 'curl --connect-timeout 5 https://example.org' "--max-time"
deny "an m that belongs to another flag's value" 'curl -om https://example.org' "--max-time"
deny "curl in a substitution" 'x=$(curl -s https://example.org)' "--max-time"
runs "curl -m 10" 'curl -m 10 -s https://example.org'
runs "curl -sSm10" 'curl -sSm10 https://example.org'
runs "curl --max-time=10" 'curl --max-time=10 https://example.org'
runs "curl under timeout" 'timeout 20 curl -s https://example.org'
runs "curl with options from an array" 'curl "${opts[@]}" https://example.org'
runs "curl --version" 'curl --version'
runs "the word curl in a message" 'echo "curl without a limit"'
deny "a plain ssh" 'ssh web.example.org uptime' "BatchMode"
deny "ssh with BatchMode only" 'ssh -o BatchMode=yes web.example.org uptime' "ConnectTimeout"
deny "ssh that names them in the remote command" 'ssh web.example.org echo -o BatchMode=yes -o ConnectTimeout=5' "BatchMode"
deny "scp" 'scp a.txt web.example.org:' "BatchMode"
runs "ssh with both" 'ssh -o BatchMode=yes -o ConnectTimeout=10 web.example.org uptime'
runs "ssh with both, joined" 'ssh -oBatchMode=yes -oConnectTimeout=10 -p 2222 web.example.org uptime'
runs "ssh -O check asks the local socket" 'ssh -O check -p 2222 git@git.example.org'
runs "ssh -G connects nowhere" 'ssh -G git.example.org'
runs "ssh-keygen is not ssh" 'ssh-keygen -lf key.pub'

echo "cmd-guard: the signing agent"

CWD=$SB/repo
for s in 1 2; do
    ENVS=("AGENT_RC=$s")
    deny "git commit while ssh-add -l exits $s" 'git add -A && git commit -m "feat: x"' "This needs the user"
done
check "the reason says to unlock and forbids the unsigned way out" '[[ $why == *unlock* && $why == *--no-gpg-sign* ]]'
check "the agent was asked once, with -l" '[[ $(<"$SB/calls") == -l ]]'
ENVS=(AGENT_RC=hang)
deny "git commit while the agent does not answer" 'git commit -m x' "does not answer"
check "the check gave up after about 5 s" '((ms >= 4500 && ms < 9000))'
ENVS=(AGENT_RC=2)
deny "a commit reached by git -C" "cd / && git -C $SB/repo commit -m x" "This needs the user"
CWD=$SB/plain
deny "a commit after cd" "cd $SB/repo && git commit -m x" "This needs the user"
deny "git commit -S where signing is off" "git -C $SB/repo -c commit.gpgsign=false commit -S -m x" "This needs the user"
runs "a commit in a repository that does not sign" 'git commit -m x'
CWD=$SB/repo
deny "a rebase signs too" 'git rebase main' "This needs the user"
runs "git commit with signing off" 'git -c commit.gpgsign=false commit -m x'
runs "git rebase --abort" 'git rebase --abort'
runs "git log" 'git log --oneline -3'
ENVS=(AGENT_RC=2 GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=commit.gpgsign GIT_CONFIG_VALUE_0=false)
runs "signing switched off by the environment" 'git commit -m x'
: >"$SB/home/.ssh/sign"; : >"$SB/home/.ssh/sign.pub"
G -C "$SB/repo" config user.signingkey "$SB/home/.ssh/sign.pub"
ENVS=(AGENT_RC=2)
runs "a signing key on disk needs no agent" 'git commit -m x'
G -C "$SB/repo" config user.signingkey 'key::ssh-ed25519 AAAAexample'
ENVS=(AGENT_RC=0)
runs "git commit while the agent answers" 'git commit -m x'

echo "cmd-guard: git push"

deny "git push without a time limit" 'git push -u origin feat/x' "timeout"
runs "git push under timeout" 'timeout 300 git push -u origin feat/x'
runs "git stash push is no push" 'git stash push -m x'
ENVS=(AGENT_RC=2 "SSH_G=identityfile ~/.ssh/missing")
deny "a push whose key is only in the locked agent" 'timeout 300 git push' "This needs the user"
ENVS=(AGENT_RC=0 "SSH_G=identityfile ~/.ssh/missing")
runs "the same push while the agent answers" 'timeout 300 git push'
: >"$SB/home/.ssh/deploy"
ENVS=(AGENT_RC=2 "SSH_G=identityfile ~/.ssh/deploy")
runs "a push with its key on disk needs no agent" 'timeout 300 git push'
ENVS=(AGENT_RC=2 GIT_SSH_COMMAND=deploy-ssh "SSH_G=identityfile ~/.ssh/missing")
runs "a push through GIT_SSH_COMMAND needs no agent" 'timeout 300 git push'
ENVS=(AGENT_RC=2)
runs "an ssh config that cannot be read decides nothing" 'timeout 300 git push'

echo "cmd-guard: a push that needs a tap on the security key"

: >"$SB/home/.ssh/stick"
echo 'sk-ssh-ed25519@openssh.com AAAAexample' >"$SB/home/.ssh/stick.pub"
echo 'sk-ssh-ed25519@openssh.com AAAAexample' >"$SB/home/.ssh/agent-stick.pub"
ON_DISK=$'identityfile ~/.ssh/missing\nidentityfile ~/.ssh/stick'
IN_AGENT=$'identityagent /run/keys/agent.sock\nidentityfile ~/.ssh/agent-stick.pub'
ENVS=(AGENT_RC=2 "SSH_G=$ON_DISK")
asks "a push with a security key" 'timeout 300 git push' "Is the key in"
check "the prompt names the host" '[[ $why == *git.example.org* ]]'
asks "a push to a remote given as an address" 'timeout 300 git push ssh://git@git.example.org:2222/alice/demo.git main' "Is the key in"
deny "without a time limit it is refused before anyone is asked" 'git push' "timeout"
runs "git status with a security key" 'git status'
ENVS=(AGENT_RC=2 MASTER_RC=0 "SSH_G=$ON_DISK")
runs "an open connection needs no tap" 'timeout 300 git push'
ENVS=(AGENT_RC=2 GIT_SSH_COMMAND=deploy-ssh "SSH_G=$ON_DISK")
runs "a deploy key needs no tap" 'timeout 300 git push'
ENVS=(AGENT_RC=2 "SSH_G=identityfile ~/.ssh/deploy"$'\n'"$ON_DISK")
runs "a plain key that comes first needs no tap" 'timeout 300 git push'
ENVS=(AGENT_RC=0 SSH_AUTH_SOCK=/run/keys/other.sock "SSH_G=$IN_AGENT")
asks "a security key behind an agent" 'timeout 300 git push' "Is the key in"
check "the agent asked is the one the SSH config names for the host" '[[ $(<"$SB/calls") == "-l /run/keys/agent.sock" ]]'
ENVS=(AGENT_RC=2 "SSH_G=$IN_AGENT")
deny "the same while that agent is away" 'timeout 300 git push' "This needs the user"
ENVS=(AGENT_RC=2 MASTER_RC=0 "SSH_G=$IN_AGENT")
runs "an open connection needs no agent either" 'timeout 300 git push'
CWD=$SB/plain ENVS=(AGENT_RC=2 "SSH_G=$ON_DISK")
runs "a push over https needs no agent" 'timeout 300 git push'
ENVS=()

echo "cmd-guard: firewalld"

deny "firewall-cmd" 'firewall-cmd --list-all' "dialog"
deny "a D-Bus query" 'busctl call org.fedoraproject.FirewallD1 /org/fedoraproject/FirewallD1 org.fedoraproject.FirewallD1 getDefaultZone' "dialog"
runs "sudo -n firewall-cmd" 'sudo -n firewall-cmd --list-all'
runs "firewall-cmd --version" 'firewall-cmd --version'
runs "another busctl call" 'busctl list'

echo "cmd-guard: slow commands, warned about and not refused"

warn "a smoke test piped into tail" 'node smoke.mjs 2>&1 | tail -20' "log file"
warn "go test piped into tail" 'go test ./... | tail -5' "log file"
warn "pytest inside nix shell" 'nix shell nixpkgs#python3 -c python3 -m pytest -q 2>&1 | grep -v ok | tail -n 5' "log file"
warn "a Flutter run in nix develop" 'nix develop -c flutter analyze; nix develop -c flutter test' "run_in_background"
warn "nix build in the foreground" 'nix build .#checks.x86_64-linux.all' "run_in_background"
runs "tail of a log" 'tail -5 test.log'
runs "git log into tail" 'git log --oneline | tail -5'
runs "a quick script named check into tail" 'node check.js map.html | tail -5'
runs "a one-liner whose text names a test folder" "sh -c 'dart format lib/test/a.dart' | tail -3"
runs "a test that writes its log" 'go test ./... > test.log 2>&1'
BG=true
runs "nix build in the background" 'nix build .#x'
BG=false

echo "cmd-guard: the hook's contract"

run 'curl https://example.org; ssh web.example.org uptime; sleep 300'
check "every problem is named at once" '[[ $verdict == deny && $why == *--max-time* && $why == *BatchMode* && $why == *"60 s"* ]]'
check "the output is one JSON line" '(( $(wc -l <<<"$out") == 1 ))'
check "it answers in well under a second" '((ms < 1000))'
runs "an unclosed quote is left to the shell" 'echo "abc; sleep 300'
runs "a case statement" $'case $x in a) echo 1 ;; *) echo 2 ;; esac; echo "$(( 1 + 2 ))"; (( x > 1 )) && echo y'
deny "a sleep after a case statement" $'case $x in\n  a|b) echo 1 ;;\n  *) echo 2 ;;\nesac\nsleep 300' "60 s"
deny "a sleep after a heredoc with an apostrophe in a substitution" $'x="$(cat <<\'E\'\nit\'s\nE\n)"; sleep 300' "60 s"
deny "the same with an unquoted marker" $'x="$(cat <<E\nit\'s (a\nE\n)"; sleep 300' "60 s"
runs "a comment" $'# curl https://example.org\necho hi'
TOOL=terminal
deny "the tool name terminal, as another agent calls it" 'sleep 300' "60 s"
TOOL=Read
runs "another tool" 'sleep 300'
TOOL=Bash
for j in '' 'not json' '[]' '{"tool_name":"Bash"}' '{"tool_name":"Bash","tool_input":{"command":7}}'; do
    out=$(printf '%s' "$j" | env -i HOME="$SB/home" PATH="$STUBS:$SYS" bash "$HOOK" 2>&1); rc=$?
    check "input '$j' is let through in silence" '[[ $rc == 0 && -z $out ]]'
done
mkdir "$SB/nopy"; ln -s "$(type -P bash)" "$SB/nopy/bash"
out=$(printf '{"tool_name":"Bash","tool_input":{"command":"sleep 300"}}' | env -i PATH="$SB/nopy" bash "$HOOK" 2>&1); rc=$?
check "without python3 it lets everything through in silence" '[[ $rc == 0 && -z $out ]]'
check "hooks.json wires it to Bash with a limit above the agent check's 5 s" \
    'jq -e "[.hooks.PreToolUse[] | select(.matcher == \"Bash\") | .hooks[]] | length == 1 and (.[0].command | contains(\"/hooks/cmd-guard.sh\")) and .[0].timeout == 10" "$PLUGIN/hooks/hooks.json" >/dev/null'

echo
echo "$pass passed, $fail failed"
((fail == 0))
