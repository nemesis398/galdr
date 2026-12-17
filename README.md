# galdr

My plugins for [Claude Code](https://claude.com/claude-code) in one marketplace: the hooks, the status line, the lead workflow, and my other skills, each pinned to a release.

![The status line: the machine, the model, how full the context is, the limits with their reset, the branch, the plan and its progress, and the open GitHub connection](docs/statusline.webp)

## Why I built it

My Claude Code setup grew inside [ravnix](https://github.com/nemesis398/ravnix), my NixOS configuration. To use one skill from it, you would have had to build my whole system. So most skills moved into repositories of their own, and galdr puts them back together: you add one marketplace, pick what you need, and `/galdr:setup` asks for the values that the hooks, the status line and the note and handoff skills need.

## The lead

A big model is good at planning and wasted on renaming a file. With `lead`, Claude keeps the plan and the review, and gives each task to the smallest model that can do it. A task that fails goes one step up, to a fresh worker.

![The ladder of the lead skill: Haiku, Sonnet, Opus, Fable. A task starts with a small model and climbs only when it fails](docs/ladder.webp)

## Plugins

| Plugin | What it holds |
| --- | --- |
| `galdr` | Hooks: web search routing, temporary-file pruning, session preflight, worktree guards; a status line |
| `lead` | The lead skill, the model ladder, the task categories and four category agents |
| `prose` | Prose in German and English, with a checker |
| `conventional-commits` | Commit messages in Conventional Commits 1.0.0 |
| `handoff` | Session handoffs on a work board |
| `journal` | Session notes |
| `ai-memory` | Memory notes |
| `simplify-changes` | Behavior-preserving simplification |
| `conscience` | A sparring conscience for design decisions |
| `mimir` | An Obsidian vault kept in shape from one config file |
| `diagram` | Excalidraw diagrams for Obsidian, rendered and checked |
| `saga` | Topic research in an Obsidian vault, with sources and a diagram |
| `ariadne` | Guided problem-solving in an Obsidian vault, with a live log and the ideal path |
| `brokkr` | Presentations, documents and spreadsheets from text files, in any design |
| `obsidian` | Obsidian skills, from the upstream marketplace |

## Install

```text
/plugin marketplace add nemesis398/galdr
/plugin install galdr@galdr
/galdr:setup
```

Install any other plugin from the table the same way, with its name before the `@`. `/galdr:setup` comes with the `galdr` plugin.

`/galdr:setup` asks for the config of the installed plugins, wires the status line and, for handoff, adds the Plane server. It needs `jq`.

## Antigravity

Antigravity (`agy`) installs a plugin from its repository or from a subfolder
of one. Install the `galdr` plugin with:

```text
agy plugin install https://github.com/nemesis398/galdr/tree/main/plugins/galdr
```

In Antigravity the plugin runs `web-route` on `search_web` (PreToolUse),
`plan-track` on `edit_file` and `write_file` (PostToolUse), and
`session-preflight` and `ssh-sockets` (SessionStart), all through
`shim/agent-hook-shim`. On `agy` 1.5.32 the CLI creates files with `write_file`
and edits with `edit_file`, and `plan-track` tracks those two tools only. It
does not track `replace_file_content` or `write_to_file`, which `agy`'s
importer also maps and which are probably the Antigravity App's.
Antigravity has no `WorktreeCreate`, `WorktreeRemove` or `SubagentStop` event,
so the worktree and subagent hooks do not run there. The plugin's root
`hooks.json` leaves out the Claude-only `prune-claude-tmp` and
`statusline-link` hooks, and the status line is a Claude Code setting.

The other plugins install the same way, from their own repositories:
`agy plugin install https://github.com/nemesis398/<name>` for `prose`,
`conventional-commits`, `handoff`, `journal`, `ai-memory`, `mimir`,
`simplify-changes`, `conscience`, `diagram`, `saga`, `ariadne` and `brokkr`.
`lead` is in this repository:
`agy plugin install https://github.com/nemesis398/galdr/tree/main/plugins/lead`.
`obsidian` comes from its upstream repository:
`agy plugin install https://github.com/obsidianmd/obsidian-skills/tree/b110b2f8e9eb1f287892f937050dfd40af862cbb/plugins/obsidian`.
`lead`, `prose`, `conventional-commits`, `mimir`, `simplify-changes`,
`conscience`, `diagram`, `saga`, `ariadne`, `brokkr` and `obsidian` have no
hooks, so their skills work as they are and nothing else differs. `handoff`,
`journal` and `ai-memory` ship Antigravity adapters for their hooks; their own
READMEs say what Antigravity runs.

## Configuration

Config is read from `GALDR_CONFIG`, else `${XDG_CONFIG_HOME:-~/.config}/galdr/config.json`.
A missing key turns its part off; a missing or malformed file stops only the skill or
step that needs the key. The keys are documented with each plugin.

## Where it comes from

The hooks and the status line are the tested versions from [ravnix](https://github.com/nemesis398/ravnix) (`claude/` at `6ab7115`). Each skill lives in its own repository and is listed here at a release.

## License

MIT. See [LICENSE](LICENSE).
