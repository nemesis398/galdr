# Antigravity adapters for Python hooks

Some plugins keep their hooks as thin per-harness Python adapters over shared
modules: `skills/<name>/adapters/claude/*.py` for Claude Code. Under
Antigravity (`agy`) the native form is a sibling
`skills/<name>/adapters/antigravity/*.py` that imports the same shared
modules and speaks Antigravity's hook protocol: Antigravity's JSON on stdin,
one Antigravity JSON object on stdout. No shim and no `jq` sit in between.

Bash hooks take the other route, the POSIX shim in
[`plugins/galdr/shim/`](../plugins/galdr/shim/README.md). Both routes keep the
hook logic in one place and translate only input and output.

## Layout and wiring

An adapter tree sits beside the Claude one:

```text
skills/<name>/adapters/
  claude/
    _common.py
    stop.py
  antigravity/
    _common.py
    sessionstart.py
    preinvocation.py
    stop.py
```

The shared modules stay where they are, and both adapter trees import them.
Nothing else is copied from the Claude adapters.

Antigravity runs a plugin hook with the plugin root as its working directory.
A root `hooks.json` in Antigravity's form is keyed by plugin name, then event,
and names commands relative to that root:

```json
{
  "<plugin-name>": {
    "PreInvocation": [
      {
        "type": "command",
        "command": "python3 -B ./skills/<name>/adapters/antigravity/preinvocation.py",
        "timeout": 30
      }
    ]
  }
}
```

`-B` stops Python from writing `__pycache__` into the plugin tree. The plugin
also needs `.antigravity-plugin/plugin.json` beside `.claude-plugin/`: with
that native manifest `agy` keeps the root `hooks.json` as written and runs
only it. Without the manifest, the install overwrites the root `hooks.json`
with its translation of `hooks/hooks.json`: the root entries are lost,
including an entry for `PreInvocation`, which the import drops, and only the
translation runs, once.

## Hook file shapes

The live shapes (`agy` 1.5.32) are the same in a plugin's root `hooks.json`
as in a workspace or user hooks file. `SessionStart`, `PreInvocation` and
`Stop` take a flat list:

```json
{
  "<plugin-name>": {
    "SessionStart": [
      {
        "type": "command",
        "command": "sh ./shim/agent-hook-shim SessionStart bash hooks/example.sh",
        "timeout": 60
      }
    ]
  }
}
```

`PreToolUse` and `PostToolUse` take a grouped list, each group with a matcher
and its hooks:

```json
{
  "<plugin-name>": {
    "PreToolUse": [
      {
        "matcher": "run_command",
        "hooks": [
          {
            "type": "command",
            "command": "sh ./shim/agent-hook-shim PreToolUse bash hooks/example.sh",
            "timeout": 60
          }
        ]
      }
    ]
  }
}
```

The top-level keys name the hook groups (a plugin uses its plugin name), and
group names must not repeat across the user, workspace and plugin files: two
groups of one name count as one named hook. A grouped `Stop` entry is an error
and makes `agy` refuse the whole file, while a flat `PreToolUse` entry is a
warning and never runs. `agy plugin validate --strict` fails either one, so it
is the shape test. A native manifest also leaves Claude's `hooks/hooks.json`
unloaded, and `agy plugin validate --strict` warns about it
(`hooks/hooks.json: never loaded: plugin hooks are read only from hooks.json
at the plugin root`); that warning is expected in a dual-harness plugin, and
strict validation passes once that file is not in the validated copy.

Antigravity sets `PLUGIN_ROOT` and `PLUGIN_DATA` and does not set
`CLAUDE_PLUGIN_ROOT`. The adapter resolves the plugin root from
`PLUGIN_ROOT`, or from the working directory when it is unset, and the
project directory from `workspacePaths[0]`, or from `cwd` when that list is
empty or its first entry is blank. If a shared module reads
`CLAUDE_PLUGIN_ROOT`, `CLAUDE_PROJECT_DIR` or `AGENT_HARNESS`, set them for
the adapter body to the same values the shim gives a hook: the plugin root,
the project directory and `antigravity`.

## Input fields

Every hook gets one JSON object on stdin. The anonymized captures (`agy`
1.5.21) live in
[`plugins/galdr/shim/tests/fixtures/`](../plugins/galdr/shim/tests/fixtures/),
one or more per event. Quote these names in the adapters and tests.

Fields in every capture:

- `hookEventName`: the event name, one of `SessionStart`, `PreInvocation`,
  `PreToolUse`, `PostToolUse`, `PostInvocation`, `Stop`
- `conversationId`: the session id
- `cwd`: the working directory
- `transcriptPath`: path to the conversation transcript
- `workspacePaths`: list of workspace roots
- `lastUserInput`: the last user prompt
- `rootConversationId`: the root session id, equal to `conversationId` in a
  main session and different in a subagent's hook (live `agy` 1.5.32; the
  1.5.21 fixtures predate it)
- `artifactDirectoryPath`, `modelName`: present in every capture; the shim
  does not map them

Event-specific fields:

- `PreInvocation` and `PostInvocation`: `invocationNum`, `initialNumSteps`
- `PreToolUse` and `PostToolUse`: `stepIdx` and `toolCall` with `id`, `name`
  and `args`; `PostToolUse` adds `error`, which stays empty for a failed
  command because a failed command is not a tool error
- `Stop`: `continuationActive`, `error`, `executionNum`, `fullyIdle`,
  `terminationReason`
- `SessionStart`: no fields beyond the common ones

The values map to Claude's hook field names as the shim maps them:

| Claude field | Antigravity input | Used by |
| --- | --- | --- |
| `hook_event_name` | the event being handled | every event |
| `session_id` | `conversationId` | every event |
| `cwd` | `cwd` | every event |
| `transcript_path` | `transcriptPath` | every event |
| `prompt` | `lastUserInput` | `PreInvocation` (`UserPromptSubmit`) only |
| `tool_name`, `tool_input` | `toolCall.name`, `toolCall.args` | `PreToolUse`, `PostToolUse` through the tool map |
| `tool_response` | `{}` | `PostToolUse` (`agy` sends only `error`) |
| `source` | `"startup"` | `SessionStart` |
| `stop_hook_active` | `continuationActive` (boolean; missing or non-boolean becomes `false`) | `Stop` (unproven in `agy`, like the `continue` reply) |

Apply the same tool map and `update_steps` pass-over as the shim, documented
in [Tool map](../plugins/galdr/shim/README.md#tool-map). Do not copy the tool
table into an adapter or its README: link this one. In particular,
`update_steps` is passed over without running the hook logic, answering
`{"decision":"allow"}` on `PreToolUse` and `{}` on other events, and any tool
outside the map passes through with its own name and its `args` object as
`tool_input`.

## Event mapping and `invocationNum`

| Claude event | Antigravity event | Adapter |
| --- | --- | --- |
| `SessionStart` | `SessionStart` | `sessionstart.py` |
| `UserPromptSubmit` | `PreInvocation` with `invocationNum == 0` | `preinvocation.py` |
| `PreToolUse` | `PreToolUse` | `pretooluse.py` |
| `PostToolUse` | `PostToolUse` | `posttooluse.py` |
| `Stop` | `Stop` | `stop.py` |

Antigravity fires `PreInvocation` before every model step. `invocationNum` is
`0` at the start of a turn and grows on later steps of the same turn. The
prompt adapter must reply `{}` without running any shared logic whenever
`invocationNum` is greater than `0`; if `invocationNum` is missing or not a
number, treat it as `0`, as the shim does. Without that check a memory or
prompt hook injects its lines again on every step.

`PostInvocation` has no Claude event counterpart and is not a
`UserPromptSubmit` substitute.

These Claude Code events have no Antigravity event to map:
`SessionEnd`, `StopFailure`, `PreCompact`, `SubagentStop`, `WorktreeCreate`,
`WorktreeRemove`, and `PostToolUseFailure` in practice. A plugin that needs
one of them has no route through an adapter today.

## Reply shapes

Every adapter writes exactly one JSON object to stdout and exits `0`.
Diagnostics go to stderr or the hook log, never to stdout. There is no exit-2
translation layer as in the shim: the Python adapter chooses Antigravity's
reply directly.

| Event and result | Stdout |
| --- | --- |
| `PreToolUse`, allow | `{"decision":"allow"}` |
| `PreToolUse`, deny | `{"decision":"deny","reason":"the reason"}` |
| `PreToolUse`, hook reply carries `updatedInput` | `{"decision":"deny","reason":"the reason"}` |
| `PreToolUse`, ask | `{"decision":"deny_unless_prior_grant","reason":"the reason"}` |
| `SessionStart` or `PreInvocation`, context to inject | `{"injectSteps":[{"userMessage":"the text"}]}` |
| `SessionStart` or `PreInvocation`, nothing to inject | `{}` |
| `Stop`, ask for continuation | `{"decision":"continue","reason":"the reason"}` |
| `Stop`, nothing to ask | `{}` |
| `PostToolUse` | `{}` |
| any other event, or a deny or block without a matching shape | `{}` |

`PreToolUse` must answer `{"decision":"allow"}` to allow: an empty `{}`
denies the tool call in `agy`. A `PreToolUse` hook reply that carries
`updatedInput` becomes a deny (the hook's own reason when it gave one),
because `agy` has no way to apply a rewritten tool input and running the
original would ignore the hook. An explicit deny still wins as a deny. An
`ask` on `PreToolUse` becomes Antigravity's `deny_unless_prior_grant`, with
the hook's reason, falling back to stderr and then a default sentence. On
`PreToolUse`, `deny_unless_prior_grant` has been seen in `agy` 1.5.32 under
`toolPermission: always-proceed` to refuse the call without a prompt, both
headless and interactively. What counts as a prior grant has not been probed.
An `ask` on any other event gets that event's non-blocking `{}`. Antigravity's
own `ask` and `force_ask` run the call silently under `always-proceed`, so an
adapter never sends `ask`.
The Stop `continue` reply and the `stop_hook_active` input have not been seen
working in `agy` yet; no capture proves either of them. Send them like the
shim does, but say in the plugin's README that they are unproven until a
capture or a live test shows them taking effect.

For injected text keep internal newlines and Unicode as they are; plain text
sent to `userMessage` has no exit-code wrapper to escape.

## Subagents

Every Antigravity hook input carries `rootConversationId` (live `agy`
1.5.32). In a main session it equals `conversationId`; in a subagent's hook
the two differ. An adapter can therefore tell a subagent's hook apart by
comparing them, and `agent_id` is `conversationId` when they differ. The shim
does not pass `agent_id` yet: that waits for a captured subagent input to
confirm the comparison. Do not guess from `conversationId` alone or from any
other field. When a capture proves it, record the capture and update this
contract, the shim and the adapters together.

## Fail-open rule

The Claude adapters run their body through `_common.run()`, which fails open:
an unreadable or malformed stdin, a non-object payload, a missing field, an
exception or a broken config file is caught, logged if the hook logs, answered
with a non-blocking reply, and the process exits `0`.

The Antigravity `_common.py` follows the same rule and never lets a traceback
reach stdout:

- on `PreToolUse`, the fallback reply is `{"decision":"allow"}`;
- on every other event, the fallback reply is `{}`.

This is the same fallback the shim gives a hook that crashes, times out or
cannot read its input, and it is why a broken hook never blocks a tool call.
On `PreToolUse` it is also the only safe default: an empty `{}` denies every
tool call in `agy`. A guard that means to deny must return
`{"decision":"deny","reason":"the reason"}` explicitly, or
`{"decision":"continue","reason":"the reason"}` on `Stop`.

## Tests

Test the adapters against the captured fixtures in
[`plugins/galdr/shim/tests/fixtures/`](../plugins/galdr/shim/tests/fixtures/):
one case per event and tool fixture, exact JSON output, `invocationNum` of
`2` on `PreInvocation` returning `{}` without side effects, `update_steps`
passing over, malformed and empty stdin taking the fail-open reply for that
event, and an exception raised inside the hook body never printing a
traceback. Keep the Claude adapter tests unchanged and green.
