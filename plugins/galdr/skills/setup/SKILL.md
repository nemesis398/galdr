---
name: setup
description: >-
  Set up galdr and its leaf plugins on this machine: the config files of galdr,
  handoff, journal and ai-memory, the status line in settings.json and the Plane
  MCP server. Run it by hand with /galdr:setup after installing, and again after
  an update that adds keys.
disable-model-invocation: true
allowed-tools:
  - 'Bash(bash "${CLAUDE_SKILL_DIR}/../../setup/setup.sh":*)'
  - Read
  - Write
---

# galdr setup

You guide one run, asking every question in the question dialog (AskUserQuestion),
one at a time, with the current value or the default first. The script `${CLAUDE_SKILL_DIR}/../../setup/setup.sh` does every
write to a config file, `settings.json` or the MCP list; you hold the dialog.
Call it as `bash "${CLAUDE_SKILL_DIR}/../../setup/setup.sh" <command> ...`. Under Antigravity
`${CLAUDE_SKILL_DIR}` is empty: put the absolute path of this skill's directory in its
place. Its output is JSON
on stdout, messages are on stderr. Never edit a config file or `settings.json`
yourself, and never ask for, print or write a secret. Run the script alone: no pipe,
redirect or `&&`, or the call needs a permission prompt.
Antigravity's tool names map to Claude Code's as listed in `references/antigravity-tools.md`.

## 1. Survey

Run `survey`. If it exits 1 with a line about `jq`, tell the user to install `jq`
and stop. Otherwise read the JSON: `plugins` (installed `<name>@galdr`),
`configs` (per leaf: `path`, `state` of `missing`, `ok`, `unparseable` or `nix`,
and the `example` file), `prose`, `statusLine` (`owner` of `none`, `galdr` or
`foreign`, and `state` of `settings.json` itself: `ok`, `missing`, `unparseable`
or `nix`), `plane` and `claudeOnPath`.

## 2. Plan

Show what you found and what you propose, one line per part: each installed leaf
with its config state, the status line, the Plane server (only when handoff is
installed), prose. Ask which parts to run. Say which leaves are not installed and
skip them. A `nix` part is managed elsewhere: say so and leave it. An
`unparseable` config is moved to the backup and rebuilt from the answers alone:
say so, and ask every key of its example, as nothing of the old file is kept. A
`statusLine.state` of `unparseable` means `settings.json` does not parse: tell
the user to fix the file by hand and skip the status line. A `statusLine.state`
of `nix` means `settings.json` is managed elsewhere: say so and skip the status
line. For `prose`, ask nothing: if `exists` is false, point at `/prose:setup`.

Then run `begin` once and keep its `backup` directory. Every write command takes
`--backup <dir>`.

## 3. Questions, per chosen leaf

Read the leaf's `example` file with Read: its keys, in order, are the questions.
For the help text of a key, read its row in the README key table next to the
example. Start from the value in the existing config (read `path`), else the
example's.

- A scalar: ask it as a value, the current one or the documented default first.
  A path is asked as a path; `~/` is expanded by the script.
- An object, a list or a Markdown value: show it whole and offer keep, edit or skip.
- An optional key may be skipped; a skipped key is left out of the answers.
- To clear a key, answer `null`. Answers merge into the file, so an object edited
  whole keeps the entries you leave out: send `null` for each entry the user
  removed. Never ask for a token: the Plane token is only
  ever the variable `PLANE_API_TOKEN` in the user's environment.
- When the Plane step will run, do not ask handoff's `plane.mcpUrl`: the `plane`
  command sets it.
- Keep the example's neutral values (`example.org`, `/path/to/vault`) out of the
  answers unless the user picks them.

## 4. Writes

Write the answers as a JSON file of only the keys to set, nested as in the example,
to `<backup>/answers-<leaf>.json` with Write (never on the command line). Then:

- `config <leaf> <answers.json> --backup <dir>` for each leaf. Exit 2 means a key the
  example does not have: fix the answers and retry.
- `statusline --backup <dir>`. Exit 3 means a status line that is not galdr's is
  set: show its `command` from the survey and ask for a yes. Only with a yes rerun
  with `--replace`; the backup keeps the old one.
- `plane <url> <workspace-slug> --backup <dir>`, when handoff is installed and the
  user wants the server, after asking for the gateway URL and the workspace slug.
  Exit 3 means a server named `plane` exists: ask, and rerun with `--replace` only
  on a yes.

Handle every exit code the same way:

| Exit | Meaning | You do |
| --- | --- | --- |
| 0 | done | read `changed` and note it, and keep any stderr line for the summary |
| 1 | error, message on stderr | quote the message, change nothing else for that part, go on |
| 2 | usage or unknown key | fix your call or answers |
| 3 | needs the user's yes | ask, rerun with `--replace` on a yes |
| 4 | `claude` not on the PATH | print every line of stdout, in order, for the user to run |
| 5 | Nix-managed, skipped | say the part is managed by Nix, go on |

A failed part does not stop the others.

## 5. Summary

Say what changed and what did not (`changed` per part), the backup folder, and
quote every line setup.sh wrote to stderr on any exit, 0 included. Say what is
still off and which key turns it on, and that Claude Code must be restarted for
hooks, the status line and the MCP server to pick the changes up. If the Plane
server was added, remind the user to export `PLANE_API_TOKEN` in the shell that
starts Claude Code.
