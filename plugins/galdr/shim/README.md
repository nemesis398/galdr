# agent-hook-shim

Runs a hook written for Claude Code under Antigravity (`agy`). Antigravity
hands a hook its own JSON input and expects its own JSON reply. The shim sits
between the two: it builds Claude's input, runs the hook command, and
translates the hook's reply back.

It is one POSIX `sh` file plus `jq`. No `bash` features, no `timeout`,
`setsid`, `flock` or GNU-only flags.

## Usage

```text
./shim/agent-hook-shim <ClaudeEvent> <command> [args...]
```

Antigravity runs a plugin hook with the plugin root as the working directory,
so `./shim/agent-hook-shim` resolves inside the plugin. `<ClaudeEvent>` is
one of `SessionStart`, `UserPromptSubmit`, `PreToolUse`, `PostToolUse`,
`Stop`. The shim reads Antigravity's JSON on stdin, runs `<command> [args...]`
with Claude's JSON on its stdin, and writes one JSON object to stdout.

A hook entry in an Antigravity `hooks.json` looks like this:

```json
{
  "galdr": {
    "PreToolUse": [
      {
        "matcher": "search_web",
        "hooks": [
          {
            "type": "command",
            "command": "sh ./shim/agent-hook-shim PreToolUse bash hooks/web-route.sh",
            "timeout": 60
          }
        ]
      }
    ]
  }
}
```

The tool events `PreToolUse` and `PostToolUse` take that grouped shape;
`SessionStart`, `PreInvocation` and `Stop` take flat entries with `type`,
`command` and `timeout`. `docs/antigravity-adapters.md` has the live shapes and
what `agy plugin validate --strict` checks.

The shim always exits 0 with one JSON object on stdout, except that a hook's
deny or block is passed through as a deny or continue reply. `SHIM_TIMEOUT`
sets the script timeout in seconds (default 55); a timed-out script gets the
non-blocking reply and one stderr line. A hook's `timeout` in `hooks.json`
must be larger than `SHIM_TIMEOUT`: otherwise `agy` kills the shim first, and
an empty `PreToolUse` reply denies. On a timeout only the hook's own process
is killed, not processes it started.

## Input built for the script

Antigravity's captured input (fixtures in `tests/fixtures/`, `agy` 1.5.21) is
mapped to Claude's hook input:

| Claude field | From Antigravity input |
| --- | --- |
| `hook_event_name` | the `<ClaudeEvent>` argument |
| `session_id` | `conversationId` |
| `cwd` | `cwd` |
| `transcript_path` | `transcriptPath` |
| `prompt` | `lastUserInput`, for `UserPromptSubmit` only |
| `tool_name`, `tool_input` | `toolCall` through the tool map, for `PreToolUse` and `PostToolUse` |
| `tool_response` | `{}`, for `PostToolUse` (`agy` sends only `error`) |
| `source` | `"startup"`, for `SessionStart` |
| `stop_hook_active` | `continuationActive` (boolean; missing or non-boolean becomes `false`), for `Stop` (unproven in `agy`, see below) |

The environment for the script:

| Variable | Value |
| --- | --- |
| `CLAUDE_PLUGIN_ROOT` | `$PLUGIN_ROOT`, or the working directory when it is unset |
| `CLAUDE_PROJECT_DIR` | `workspacePaths[0]`, or `cwd` when the list is empty, not a list, or its first entry is blank or not a string |
| `AGENT_HARNESS` | `antigravity` |

## Tool map

Antigravity's tool names and argument fields map to Claude's:

| Claude tool | Antigravity tool | `tool_input` |
| --- | --- | --- |
| `Bash` | `run_command` | `command` from `CommandLine` |
| `Read` | `read_file` | `file_path` from `Path` |
| `Edit` | `edit_file` | `file_path` from `Path`, `old_string` from `Target`, `new_string` from `Replacement` |
| `Write` | `write_file` | `file_path` from `Path`, `content` from `Content` |
| `WebSearch` | `search_web` | `query` from `query` |
| `mcp__<ServerName>__<ToolName>` | `call_mcp_tool` | `Arguments` as the object |

`update_steps` is an internal Antigravity tool and is passed over: on
`PreToolUse` it replies `{"decision":"allow"}`, on other events `{}`, without
running the script. Any other tool passes through with its own name and its
`args` object as `tool_input`.

On `agy` 1.5.32 the CLI creates files with `write_file` (`Path`, `Content`)
and edits with `edit_file` (`Path`, `Target`, `Replacement`), seen live. The
names `replace_file_content` and `write_to_file`, which `agy`'s importer also
maps, are probably the Antigravity App's. The shim maps neither of them, and
`plan-track` tracks `edit_file` and `write_file` only, not
`replace_file_content` or `write_to_file`.

## Reply translation

The shim reads the script's exit status, stdout and stderr:

| Script result | Antigravity reply |
| --- | --- |
| plain stdout, or `hookSpecificOutput.additionalContext`, on `SessionStart` or `UserPromptSubmit` | `{"injectSteps":[{"userMessage": ...}]}` |
| empty stdout or a JSON object without `additionalContext` on those events | `{}` |
| `PreToolUse` without a deny or ask | `{"decision":"allow"}` |
| `PreToolUse` reply with `updatedInput` (`hookSpecificOutput` or top level) | `{"decision":"deny","reason": ...}` with the hook's reason or `"the hook rewrote the tool input, which Antigravity cannot apply"` |
| `ask` (`permissionDecision` or `decision`) on `PreToolUse` | `{"decision":"deny_unless_prior_grant","reason": ...}` |
| exit 2 with stderr, `permissionDecision: deny`, or `decision: block` on `PreToolUse` | `{"decision":"deny","reason": ...}` |
| exit 2 with stderr, `permissionDecision: deny`, or `decision: block` on `Stop` | `{"decision":"continue","reason": ...}` |
| `{"continue":false}` on `PreToolUse` | `{"decision":"deny","reason": ...}` with `stopReason` or `"blocked by hook"` |
| exit 2, deny or block on the other events | `{}` |
| other events without a deny or block | `{}` |
| crash (exit status other than 0 or 2), timeout, unreadable input, missing `jq` | `{"decision":"allow"}` on `PreToolUse`, `{}` otherwise |

The `reason` for exit 2 is stderr, trimmed of trailing newlines, or stdout if
stderr is empty. For a JSON deny or block it is
`hookSpecificOutput.permissionDecisionReason` or `reason`, falling back to
stderr and then `"blocked by hook"`. An `ask` on `PreToolUse` becomes
Antigravity's `deny_unless_prior_grant`, with the hook's reason
(`hookSpecificOutput.permissionDecisionReason` or `reason`), falling back to
stderr and then `"the hook asked for confirmation, which Antigravity cannot
ask the user for here"`. On `PreToolUse`, `deny_unless_prior_grant`
has been seen in `agy` 1.5.32 under `toolPermission: always-proceed` to refuse
the call without a prompt, both headless and interactively. What counts as a
prior grant has not been probed. An `ask` on any other event replies `{}`.
Antigravity's own `ask` runs the command silently under `always-proceed`, so
the shim never sends it. Plain stdout has trailing newlines trimmed; internal
newlines and Unicode are kept.

On `UserPromptSubmit`, a hook that exits 2 still gets `{}`: `agy` has no reply
that blocks the prompt from `PreInvocation`, unlike Claude Code.

If the shim cannot build the reply (for example an old `jq` without
`--rawfile`) and the hook exited 2 or printed a deny, block, `updatedInput`
on `PreToolUse` or `"continue":false`, it fails closed: `{"decision":"deny","reason":"blocked by
hook"}` on `PreToolUse` and `{"decision":"continue","reason":"blocked by
hook"}` on `Stop`. An `ask` on `PreToolUse` fails closed to
`{"decision":"deny_unless_prior_grant","reason":"the hook asked for confirmation, which Antigravity cannot ask the user for here"}`.
Otherwise it prints the non-blocking reply, and an `ask` on any other event
gets `{}`.

A `PreToolUse` reply that carries `updatedInput` (in `hookSpecificOutput` or
at the top level) becomes a deny, because `agy` has no way to apply a
rewritten tool input and running the original would ignore the hook. An
explicit deny still wins as a deny.

The Stop `continue` reply and the `stop_hook_active` input have not been seen
working in `agy` yet: no capture proves either of them. Everything else in the
table is implemented from the captured protocol (`tests/fixtures/`) and, for
`deny_unless_prior_grant`, from the live probe of `agy` 1.5.32.
`PreToolUse` must answer `{"decision":"allow"}` to allow (an empty `{}` denies
every tool call in `agy`).

A crash or a timeout is non-blocking, as in Claude Code: the action is not
blocked by a broken hook. A guard that means to deny must exit 2 or print one
of the deny forms, and then the reply carries the deny through.

## Event mapping

| Claude event | Antigravity event |
| --- | --- |
| `SessionStart` | `SessionStart` |
| `UserPromptSubmit` | `PreInvocation` with `invocationNum == 0` |
| `PreToolUse` | `PreToolUse` |
| `PostToolUse` | `PostToolUse` |
| `Stop` | `Stop` |

Antigravity fires `PreInvocation` before every model step, with `invocationNum`
0 at the start of a turn. When `<ClaudeEvent>` is `UserPromptSubmit` and
`invocationNum > 0`, the shim replies `{}` without running the script, so a
memory or prompt hook does not inject its lines on every step again.

Any other `<ClaudeEvent>` is an error on stderr, with the non-blocking reply
(`{}`). `PostInvocation`, `PostToolUseFailure` and the events below have no
route through the shim.

## Events without a counterpart

These Claude Code events have no Antigravity event for the shim to map:

- `SessionEnd`
- `StopFailure`
- `PreCompact`
- `SubagentStop`
- `WorktreeCreate`
- `WorktreeRemove`

`PostToolUseFailure` has no counterpart in practice too: Antigravity sends
only `error` on `PostToolUse`, and a failed command is not a tool error
(`PostToolUse.error` stays empty). Hooks written for those events need a
separate Antigravity path.

## Vendoring

The canonical shim is `galdr/plugins/galdr/shim/agent-hook-shim`, with its
version in `VERSION` and the version in the second line of the shim:

```text
# agent-hook-shim v2, canonical: galdr/plugins/galdr/shim
```

Other repositories copy the file unchanged into their own tree. Beside the
copy, run `check-vendored.sh <copy>`: it reads the header's version, looks up
the canonical sha256 for that version in its table, and exits 1 when the copy
differs or the version is unknown. The `check-vendored.sh` in this directory
is the reference copy of the checker; a vendoring repository can copy it too.
Update the table when the shim changes and bump the version in both `VERSION`
and the header.

## Tests

Run the suite with:

```text
bash plugins/galdr/shim/tests/agent-hook-shim.test.sh
```

It covers every captured fixture, every reply form, crashes, a timeout,
hostile input (empty stdin, malformed JSON, a 1 MB prompt, Unicode and
newlines, quotes), a missing `jq`, a broken `jq`, the pass-over cases, signals,
`dash -n` when `dash` is installed, `shellcheck -s sh` when `shellcheck` is
installed, and `check-vendored.sh`. When `dash` is on `PATH` the main cases
also run with the shim under `dash`; `SHIM_SH` selects another shell for the
shim (default: run the file directly).
