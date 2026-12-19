# galdr: hooks and status line

The `galdr` plugin holds ten Claude Code hooks and a status line. Install it
from the galdr marketplace:

```text
/plugin marketplace add nemesis398/galdr
/plugin install galdr@galdr
```

The scripts came from ravnix's `claude/hooks` and `claude/statusline` at
commit `6ab7115`, with the config and state paths moved to galdr's.

## The hooks

`hooks/hooks.json` wires each script as
`bash "${CLAUDE_PLUGIN_ROOT}/hooks/<name>.sh"`, quoted, so a plugin root with
a space in its path works.

| Event | Hook | Timeout | Does |
| --- | --- | --- | --- |
| SessionStart | `prune-claude-tmp` | 30 s | deletes the `/tmp/claude-<uid>` folders of sessions that have ended |
| SessionStart | `session-preflight` | 10 s | warns of Nextcloud conflicted copies and a NetBird mesh that is or goes down |
| SessionStart | `ssh-sockets` | 10 s | caches the control socket path of each SSH host in `statusline.sshHosts`, for the status line |
| SessionStart | `statusline-link` | 5 s | keeps a link at a fixed path to the running version's status line |
| PreToolUse, matcher `WebSearch` | `web-route` | 5 s | sends WebSearch to `searx` while SearXNG answers |
| PreToolUse, matcher `Bash` | `cmd-guard` | 10 s | refuses a command whose shape is known to hang, and says what to run instead |
| PostToolUse, matcher `Bash\|Edit\|Write` | `plan-track` | 5 s | records the plan file a session changes, for the status line |
| PostToolUseFailure, matcher `Bash` | `plan-track` | 5 s | the same for a command that changed a plan and then failed |
| WorktreeCreate | `worktree-create` | 600 s | creates and provisions the worktree: ignored files, dependencies, the repository's setup |
| WorktreeRemove | `worktree-remove` | 60 s | runs the repository's teardown, removes the worktree, and its branch when that is safe |
| SubagentStop | `worktree-subagent-stop` | 30 s | sweeps idle subagent worktrees, which Claude Code never removes |

Each script's header says why it exists and what it does in each case.
`jq`, `curl`, `git`, `netbird`, `ssh`, `python3`, `pnpm`, `npm` and `uv` come from
your PATH.
The hooks run on Linux and on macOS, where they need Homebrew's bash 4.4 or
newer first in PATH; Homebrew's `coreutils` is optional. Under macOS's own
bash 3.2 each hook exits at once without a word, except `statusline-link` and
`cmd-guard`, which run there too, and `worktree-create` and `worktree-remove`, which
fail naming the bash they need. `prune-claude-tmp` prunes only
where `/proc` is, so on macOS it does nothing.
`searx` is an optional command-line client for a SearXNG instance (ravnix ships
one as packages/searx). A hook whose tool is missing stays silent, except
`worktree-create`: a lockfile whose tool is missing makes the worktree fail.
No hook fails a session: each one exits 0 whatever happens, except the two
worktree hooks, `worktree-create` and `worktree-remove`, whose failure is the
worktree's.

If the same hooks are also wired in your own settings, remove those entries
when you install the plugin, or each hook runs twice.

### What cmd-guard refuses

The rules come from agent commands that hung for minutes to hours. The guard
parses the command, so a word that is only quoted, in a message or a heredoc,
does not count.

| Shape | Why, or what to run instead |
| --- | --- |
| a loop in the foreground that sleeps and looks at a file or a process | start the job with `run_in_background` and wait for its notice. A counted loop of at most 60 s passes |
| `pgrep -f` in a loop | it matches the loop's own shell, so the loop never ends |
| `cat`, `grep` or `rg` without a file, in a command that holds a heredoc | stdin is then a socket that never closes |
| a foreground `sleep` over 60 s | `run_in_background` |
| `curl` without `--max-time`; `ssh` or `scp` without `BatchMode=yes` and `ConnectTimeout` | a network call needs a time limit and must not prompt |
| `git push` without `timeout` | it can wait for a person or a hook |
| a commit signed through the SSH agent, or a push whose key is only in the agent, while `ssh-add -l` fails or does not answer in 5 s | the user has to unlock the agent, so Claude says so and stops |
| `firewall-cmd` or a firewalld D-Bus call without `sudo` | it raises a password dialog on the user's screen |

A push whose key is a security key (an `sk-` key) is not refused: the guard opens
Claude Code's permission prompt, in auto mode too, and the push starts once you
approve and can tap. It skips the prompt while an SSH control connection to
the host is open, and for a push through `GIT_SSH_COMMAND` or `core.sshCommand`,
such as one with a deploy key. Where nobody can answer a prompt, as under
`claude -p`, the push is denied.

It only adds a note, and lets the command run, for a test or build piped into
`tail` and for a Nix or Flutter build in the foreground. It knows a job's shape
and not its length, so any other slow command in the foreground passes without
a word. Without `python3` the guard does nothing, and it lets through whatever it
cannot parse. It also reads a tool named `terminal`, so another agent that
takes Claude Code's hook format can run the same file.

## The status line

A plugin cannot set the `statusLine` setting, so you wire it yourself, or
`/galdr:setup` does it for you. The install directory,
`~/.claude/plugins/cache/galdr/galdr/<version>/`, carries the plugin's
version, so a command that names it goes blank without an error after an
update. The `statusline-link` hook keeps a symbolic link at a fixed path
instead: at every session start it points
`${XDG_STATE_HOME:-~/.local/state}/galdr/statusline.sh` at
`statusline/statusline.sh` of the running version, and renews the link when
it is missing, dangling or points elsewhere. Point the command at that link,
with the path written out, because Claude Code does not expand `~` there,
and make the script the whole command, so the shell execs it and the script
sees the `claude` process as its parent:

```json
"statusLine": {
  "type": "command",
  "command": "bash /home/alice/.local/state/galdr/statusline.sh",
  "padding": 0,
  "refreshInterval": 60
}
```

The link exists after the first session with the plugin installed, or after
`/galdr:setup`, which makes it at once.

The status line prints two lines, each part only when its data exists, and
a line with no part is not printed. Line 1 starts with the host tag on every
machine (the name without a domain, reverse video on the accent), then the
budget: model and effort, context, the 5h and weekly limits, the cache age,
credits. The tag prints even when stdin is empty or jq is missing. Line 2 is
place and work: `[bg <id8> · ]<project> [↳ <dir>] · <branch> [wt] · plan <name> <n>% · 🔑 <label> ✓|✗ ...`. The
project is `workspace.project_dir` with `$HOME` shown as `~`. `↳` follows
when the current directory is below it (its relative path) or outside it
(its own path). The branch is read from `.git/HEAD` (a short sha when
detached, `wt` in a linked worktree), and nothing prints outside a
repository. The session id (first 8 characters) shows only next to `bg`.

The plan is the `*.md` file directly in `plans.dir` that the session last
changed with Edit, Write or Bash, as the `plan-track` hook recorded it. A
Bash call counts when its command holds the plan's file name (with or without
`.md`), or the name of a split plan's folder, and the file changed while the
command ran. A name that a glob or a script fills in is not seen, nor is a
change that a background command makes later. A split
plan is a folder in `plans.dir`: its hub is `<slug>/<slug>.md`, its parts
are `<slug>/<slug> – <section>.md`, also one folder deeper for a part that
was split again, and a change of the hub or of any part records the hub,
whose `progress` counts hub and parts together. Its name
drops `.md` and a leading `YYYY-MM-DD-`, so `2026-11-22-galdr.md` prints as
`galdr`. The percentage is the frontmatter's `progress:`, and `status: done`
prints `✓` instead. A plan that was moved or deleted, or has no frontmatter,
prints no part, and so does a session without `plans.dir`.

The key shows whether the SSH masters in `statusline.sshHosts` still hold:
`🔑 forgejo ✓ github ✗` prints `✓` for a label whose control socket exists
and a yellow `✗` for one whose socket is gone. The `ssh-sockets` hook asks
`ssh -G` for each host's `ControlPath` at the start of a session; `ssh -G`
reads the SSH config and connects nowhere. A host without a `ControlPath`
is left out. A label prints only when it is both in the config and in that
cache, so a cache from an old config shows nothing. Before the hook has run
once, there is no part.

Three warnings follow, each only when it applies. `⚠ <hint>` shows when a
name in `statusline.requiredEnv` is missing from the environment of the
`claude` process (the hint is `statusline.requiredEnvHint`, else `env`).
`⚠ <n> sessions here` counts the other `claude` processes whose working
directory is the project. `⚠ /tmp <n>%` shows from 70% (red from 90%) of
the filesystem under `statusline.tmp.path`, or of `statusline.tmp.shareBytes`
when that is set. The first two read `/proc` and are off without it, as on
macOS. The disk figure comes from `df -Pk`, run at most every 300 s and
cached in `${XDG_STATE_HOME:-~/.local/state}/galdr/tmp-usage`, which is the
one process the status line starts besides `jq`. The cache needs the galdr
state directory, which the hooks make: while it is missing, `df` runs on
every refresh.

## The config file

The hooks and the status line read their values from one JSON file:
`GALDR_CONFIG` names it, else `${XDG_CONFIG_HOME:-~/.config}/galdr/config.json`.
It holds values only, never a secret.

A file that is missing, empty or not JSON sets nothing. A key that is
missing, or not of its type, counts as not set. Each script then turns its
part off and fails in no other way.

| Key | Type | Read by | Without it |
| --- | --- | --- | --- |
| `web.searxngUrl` | string, a URL | `web-route.sh` | WebSearch is never routed. `SEARXNG_URL` wins over the key |
| `nextcloud.root` | string, an absolute path | `session-preflight.sh` | no scan for conflicted copies. `PREFLIGHT_NEXTCLOUD_ROOT` wins over the key |
| `vault.root` | string, an absolute path inside `nextcloud.root` | `session-preflight.sh` | the vault's copies are counted under their folder, without the vault's rule |
| `vault.rule` | string, a sentence or two | `session-preflight.sh` | the vault's rule is to change nothing in it without the user's go-ahead |
| `netbird.managementUrl` | string, a URL | `session-preflight.sh` | no server counts as the wrong one, and a NeedsLogin names none |
| `netbird.whenDown` | string, one sentence | `session-preflight.sh` | the NetBird warnings do not say what fails while the mesh is down |
| `statusline.quietHosts` | retired | none | ignored: every host shows its tag at the front of line 1, and a config that still has the key is harmless |
| `plans.dir` | string, an absolute path | `plan-track.sh` | no plan is recorded, and the status line shows none |
| `statusline.sshHosts` | object, a label to an SSH host as `ssh` takes it | `ssh-sockets.sh`, `statusline.sh` | no SSH master is watched. A label or host that is empty or holds a control character, and a host that starts with `-`, is left out |
| `statusline.requiredEnv` | list of variable names | `statusline.sh` | no environment check. Needs `/proc` |
| `statusline.requiredEnvHint` | string, a few words | `statusline.sh` | the warning says `env` |
| `statusline.tmp.path` | string, an absolute path | `statusline.sh` | `/tmp` |
| `statusline.tmp.shareBytes` | number of bytes | `statusline.sh` | the size of the filesystem |

`config.example.json` beside this README shows the shape, with every key
of the table but the retired one set to a stand-in value, and `/galdr:setup`
reads it for its questions. Copy it and change the values, or let
`/galdr:setup` write the file.

## State

The logs go under `${XDG_STATE_HOME:-~/.local/state}/galdr/`:
`prune-claude-tmp.log` and `worktree-hooks.log`. `plan-track` writes one
file per session to `galdr/plan/<session id>`, holding the plan's path, and
deletes the ones older than 30 days. `ssh-sockets` writes
`galdr/ssh-sockets`, one `<label>\t<socket path>` line per watched host.
`statusline-link` keeps the link `galdr/statusline.sh` there. One
file stays outside it:
`web-route` caches whether SearXNG answers in
`${XDG_STATE_HOME:-~/.local/state}/web-route/reachable`, because `searx`
writes the same file when a search fails, and that is how a failed search
lets WebSearch through for the next minute.

## Setup

`/galdr:setup` is a skill you run by hand after installing, and again after an
update that adds keys. It surveys the machine, then asks which parts to set up:
the config files of galdr, handoff, journal and ai-memory (the questions come
from each installed leaf's `config.example.json`), the status line in
`settings.json`, and the Plane MCP server for handoff. It writes through
`setup/setup.sh`, which needs only `jq` and runs under macOS's `/bin/bash` 3.2.
Every file it changes is copied first to
`${XDG_STATE_HOME:-~/.local/state}/galdr/setup-backup-<UTC timestamp>/`. It never
asks for a secret: the Plane token stays the variable `PLANE_API_TOKEN`. A file
that links into the Nix store is left alone. Restart Claude Code afterwards.

## Antigravity

Antigravity (`agy`) installs the plugin from this repository's `plugins/galdr`
folder:

```text
agy plugin install https://github.com/nemesis398/galdr/tree/main/plugins/galdr
```

The plugin ships `.antigravity-plugin/plugin.json` beside `.claude-plugin/`
and a root `hooks.json` in Antigravity's form, keyed by `galdr`. Antigravity
runs only that root file:

| Event | Hook | Runs in Antigravity |
| --- | --- | --- |
| SessionStart | `session-preflight` | yes, through `shim/agent-hook-shim` |
| SessionStart | `ssh-sockets` | yes, through `shim/agent-hook-shim` |
| PreToolUse, matcher `search_web` | `web-route` | yes, through `shim/agent-hook-shim` |
| PostToolUse, matcher `edit_file\|write_file` | `plan-track` | yes, through `shim/agent-hook-shim` |
| PreToolUse, matcher `Bash` | `cmd-guard` | no, Claude Code only |
| SessionStart | `prune-claude-tmp` | no, Claude Code only |
| SessionStart | `statusline-link` | no, Claude Code only |
| WorktreeCreate | `worktree-create` | no, Antigravity has no such event |
| WorktreeRemove | `worktree-remove` | no, Antigravity has no such event |
| SubagentStop | `worktree-subagent-stop` | no, Antigravity has no such event |

On `agy` 1.5.32 the CLI creates files with `write_file` (`Path`, `Content`)
and edits with `edit_file` (`Path`, `Target`, `Replacement`), seen live.
There, `plan-track` tracks those two tools only. It does not track commands,
or `replace_file_content` and `write_to_file`, which `agy`'s importer also
maps and which are probably the Antigravity App's.

The shim translates Antigravity's hook input and replies to Claude Code's
form; its [`README.md`](shim/README.md) holds the tool map and the reply
shapes. The status line itself is a Claude Code setting and is not configured
in Antigravity. The `/galdr:setup` skill's
[`references/antigravity-tools.md`](skills/setup/references/antigravity-tools.md)
lists Antigravity's tool names.

## Tests

Each script has a test beside it, run with bash and no arguments:

```sh
for t in plugins/galdr/*/tests/*.test.sh; do bash "$t" || echo "FAIL $t"; done
```

The hook tests run each case three times: with the GNU tools, as macOS
without `coreutils` (BSD `stat` and `date`, no `timeout`, `setsid` or
`flock`), and as macOS with it; `tests/lib/bsd-shims.sh` plays the two Macs.
Two run each case once: `cmd-guard.test.sh`, whose hook uses none of those
tools, and `prune-claude-tmp.test.sh`, on Linux only, plus one case under the
BSD shims. The latter needs unprivileged user namespaces there, and skips
elsewhere;
`web-route.test.sh` needs `python3` for its fake server.
