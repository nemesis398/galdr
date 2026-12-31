# Changelog

## 0.11.7 - 2026-12-31

- The marketplace moves `journal` to `v0.7.0`: `log_note.py add` takes an optional `--time HH:MM`, for a log line about something that happened earlier.
- `galdr` 0.11.7: the version moves with the marketplace; the hooks and the status line are unchanged.

## 0.11.6 - 2026-12-28

- The marketplace moves `handoff` to `v0.3.3`: a handoff comment opens with a marker that Plane keeps, so resuming finds the newest handoff and not a later comment.
- `galdr` 0.11.6: the version moves with the marketplace; the hooks and the status line are unchanged.

## 0.11.5 - 2026-12-21

- The marketplace moves `ai-memory` to `v0.4.0`: its lint looks for addresses and token-like runs in memory notes only, and a superseded note in the archive has no size cap.
- `galdr` 0.11.5: the version moves with the marketplace; the hooks and the status line are unchanged.

## 0.11.4 - 2026-12-21

- The marketplace moves `journal` to `v0.6.1` and `handoff` to `v0.3.2`: their hooks no longer take a mention of a command for a run of it, the advisor sees a `vault-commit` whose message has a body, and long commands are read in no time.
- `galdr` 0.11.4: the version moves with the marketplace; the hooks and the status line are unchanged. A test of the shim measures in milliseconds.

## 0.11.3 - 2026-12-21

- The marketplace moves `journal` to `v0.6.0`: with the key `journal.log`, a vault keeps a log with one line per change instead of session notes. Without the key nothing changes.
- The marketplace moves `ai-memory` to `v0.3.1`, whose lint takes session notes in the archive folder, and `handoff` to `v0.3.1`, whose advisor counts a log line as a journal entry and sees the skills' scripts when their path is quoted.
- `galdr` 0.11.3: the version moves with the marketplace; the hooks and the status line are unchanged.

## 0.11.2 - 2026-12-19

- The marketplace moves `mimir` to `v0.2.0`: a kind can live in a system folder at the vault root, `new.py` files it there without `--area`, and `check.py` reports a note of that kind anywhere else. A kind's `folder` of several parts is now matched as a whole path.
- `galdr` 0.11.2: the version moves with the marketplace; the hooks and the status line are unchanged.

## 0.11.1 - 2026-12-19

- `lead` 0.1.3: a reviewer's finding is measured before it goes to the user as a decision, a worker's progress is read from its transcript and not from a plain `stat`, and Workflow `args` may arrive as a JSON string.
- The marketplace moves `conventional-commits` to `v0.1.1`, which says how to commit only what is yours in a checkout that several sessions share.
- `galdr` 0.11.1: the version moves with the marketplace; the hooks and the status line are unchanged.

## 0.11.0 - 2026-12-19

- `galdr`: the new PreToolUse hook `cmd-guard` refuses Bash commands whose shape is known to hang: loops that wait for an own job, `pgrep -f` in a loop, a reader on the open stdin that a heredoc leaves, long foreground sleeps, network calls without a time limit, a signed commit while the SSH agent is locked, and firewalld calls that raise a password dialog. A push that needs a tap on a security key opens Claude Code's permission prompt first. It notes slow commands that hide their progress. It needs `python3` and does nothing without it.
- `galdr`: `plan-track` also records a plan that a Bash call changes (`sed`, a heredoc, a script), when the command names the plan or its folder and the file changed while the command ran. A command that changes the plan and then fails counts too. In Antigravity it still tracks edits and writes only.

## 0.10.0 - 2026-12-17

- Antigravity support for the `galdr` plugin: a native manifest (`.antigravity-plugin/plugin.json`) and a root `hooks.json` run web-route, plan-track, session-preflight and ssh-sockets under `agy` through the shim.
- Shim v2: a hook's `ask` on PreToolUse becomes `deny_unless_prior_grant`, because `agy` runs an `ask` silently under `always-proceed`, and it stays a refusal when the reply's jq fails. An `ask` on any other event gets that event's non-blocking reply.
- `docs/antigravity-adapters.md` gains the live hook shapes, `agy plugin validate --strict`, the skill path rule and the subagent rule; the README says how every plugin of the marketplace installs into Antigravity.
- The marketplace moves `ai-memory` to `v0.3.0`, `journal` to `v0.5.0` and `handoff` to `v0.3.0`, each with Antigravity adapters.

## 0.9.3 - 2026-12-14

- The marketplace moves `handoff` to `v0.2.2`: its hooks also see Plane through a claude.ai connector, whose tools carry another name than those of a local MCP server.
- `galdr` 0.9.3: the version moves with the marketplace; the hooks and the status line are unchanged.

## 0.9.2 - 2026-12-11

- The marketplace moves `saga` to `v0.3.0`, which adds the `map` skill: a chat on claude.ai reads one note through the vault connector and builds a click-through topic map of it as an artifact. The explainer page is now filed in the vault only and never published as an artifact.
- The marketplace moves `brokkr` to `v0.4.2`: a shared builder for design packages, document and sheet PDFs checked against the fonts their templates actually use, and `design-system --sample`.
- `galdr` 0.9.2: the version moves with the marketplace; the hooks and the status line are unchanged.

## 0.9.1 - 2026-12-10

- The marketplace moves `brokkr` to `v0.3.0`: the builder's PDF embeds a package's fonts without the evaluation stamp, `deck.yaml` takes `chart:` and `picture:`, `deck artifact` and `design-system` write self-contained pages for claude.ai, and the personal design packages ship with a slide kit of 107 compositions.
- `galdr` 0.9.1: the version moves with the marketplace; the hooks and the status line are unchanged.

## 0.9.0 - 2026-12-10

- The marketplace lists `brokkr` `v0.1.0`: a design package drives a pptx deck, a docx and an xlsx built from YAML on its own templates, and the presentation skill plans a deck and lints its story.
- `galdr` 0.9.0: the version moves with the marketplace; the hooks and the status line are unchanged.

## 0.8.1 - 2026-12-10

- The marketplace moves `saga` to `v0.2.0`, which writes an explainer page on request: one self-contained HTML file built from the finished note, figure first, checked at 390 px and 1280 px.
- `galdr` 0.8.1: the version moves with the marketplace; the hooks and the status line are unchanged.

## 0.8.0 - 2026-12-10

- The marketplace lists `ariadne` at `v0.1.0`, which works through a problem with the user in an Obsidian vault, keeps a dated log from the first step, checks every screenshot for names, mail addresses and host names before it is filed, and distills the ideal path from the log for the user's review.
- `galdr` 0.8.0: the version moves with the marketplace; the hooks and the status line are unchanged.

## 0.7.0 - 2026-12-09

- The marketplace lists two new plugins: `diagram` at `v0.1.0`, which draws one idea per diagram as an Excalidraw file for Obsidian and renders and checks it before it reports it done, and `saga` at `v0.1.0`, which researches a topic in an Obsidian vault, checks every claim against two sources and writes the note with a diagram.
- `galdr` 0.7.0: the version moves with the marketplace; the hooks and the status line are unchanged.

## 0.6.1 - 2026-12-06

- `galdr` 0.6.1: the status line runs under macOS's stock `/bin/bash` 3.2: it reads the parent's environment without `mapfile` and takes its clock from the `jq` call it already makes. Without `jq` it has no clock, so it runs `df` on every refresh and leaves the `/tmp` cache alone. Its tests run on macOS too, in CI once under Homebrew bash and once with the status line on `/bin/bash`, and on NixOS, where they no longer need `mkdir` on the default PATH. `setup.sh` builds a leaf's `<NAME>_CONFIG` from its name.

## 0.6.0 - 2026-11-29

- `galdr` 0.6.0: `/galdr:setup`, a skill you run by hand, sets up the machine: the config files of galdr, handoff, journal and ai-memory, the status line and handoff's Plane MCP server. `setup/setup.sh` does the writes with `jq` alone, under macOS's `/bin/bash` 3.2, with a backup of every file it changes. A `SessionStart` hook keeps a version-free link to the status line, so an update no longer breaks it. `config.example.json` lists galdr's keys.
- The marketplace moves `handoff` to `v0.2.0` and `journal` to `v0.4.0`, which ship the `config.example.json` that `/galdr:setup` asks from.

## 0.5.0 - 2026-11-26

- `galdr` 0.5.0: the status line leads line 1 with the host tag, before the model, on every machine, and line 2 no longer carries it. The tag still prints when stdin is empty or garbage or jq is missing. The config key `statusline.quietHosts` is retired: the script does not read it, and a config that still has it is ignored.

## 0.4.0 - 2026-11-26

- `galdr` 0.4.0: `plan-track` knows split plans. Besides a `*.md` directly in `plans.dir`, it records a hub `<slug>/<slug>.md`, and an edit of a part `<slug>/<slug> – <section>.md`, also one folder deeper, records that part's hub, so the status line shows the hub and its progress. Symbolic links stay refused, the hub's included.
- `lead` 0.1.2: the builder, fixer and reviewer prompts for a split plan have the worker read the hub, then the part that holds its task (every part, for a branch review); the hub's Global Constraints and Review Focus stand for the plan's.
- The marketplace lists `mimir` at `v0.1.0`, a new plugin that checks an Obsidian vault's structure, counts plan progress and splits long notes into a hub and parts, and moves `journal` to `v0.3.0` and `ai-memory` to `v0.2.1`.

## 0.3.0 - 2026-11-23

- `galdr` 0.3.0: the status line prints two lines, the budget first and then place and work: the project with the directory below it, the branch (`wt` in a linked worktree), the plan the session edits with its progress, whether the SSH masters of the configured hosts still hold, and warnings for missing required variables, other sessions in the same checkout and a full `/tmp`. The session id shows only next to `bg`. Two new hooks feed it: `plan-track` (PostToolUse on Edit and Write in `plans.dir`) and `ssh-sockets` (SessionStart, `ssh -G` once per host). New config keys: `plans.dir`, `statusline.sshHosts`, `statusline.requiredEnv`, `statusline.requiredEnvHint` and `statusline.tmp`. Without `/proc`, as on macOS, the `bg` tag, the variable check and the session scan stay off.

## 0.2.0 - 2026-11-23

- `galdr` 0.2.0: the hooks run on GNU and BSD userlands alike, so on macOS without Homebrew's coreutils too. Each hook needs bash 4.4 or newer and, under an older bash, exits at once, `worktree-create` and `worktree-remove` naming the bash they need. `flock` is used only together with `setsid`, and where either is missing the subagent sweep takes a `mkdir` lock instead. The hook tests run each case under GNU, BSD and BSD with g-tools through `tests/lib/bsd-shims.sh`, and a `shell-macos` CI job runs them on an Intel Mac.
- `lead` 0.1.1: the build agent has the Skill tool, so it can load `simplify-changes`.

## 0.1.1 - 2026-11-22

- `galdr`: the session preflight and both worktree teardowns kill what is left of `timeout`'s process group themselves, because uutils `timeout` (Ubuntu 26.04) sends its SIGKILL to the child alone.
- `lead`: one `simplify-changes` pass per branch, after the last wave and before the whole-branch review, with a `simplify-once` eval.

## 0.1.0 - 2026-11-22

- The galdr repository: the marketplace, the license, the CI check and the agent rules.
- The `galdr` plugin: six session hooks and a status line.
- The `lead` plugin: the lead skill, its model ladder and four category agents.
