# Antigravity tools

Antigravity (`agy`) uses its own tool names and argument fields. The shim in
[`plugins/galdr/shim/README.md`](../../../shim/README.md) maps them to Claude
Code's:

| Claude tool | Antigravity tool | `tool_input` |
| --- | --- | --- |
| `Bash` | `run_command` | `command` from `CommandLine` |
| `Read` | `read_file` | `file_path` from `Path` |
| `Edit` | `edit_file` | `file_path` from `Path`, `old_string` from `Target`, `new_string` from `Replacement` |
| `Write` | `write_file` | `file_path` from `Path`, `content` from `Content` |
| `WebSearch` | `search_web` | `query` from `query` |
| `mcp__<ServerName>__<ToolName>` | `call_mcp_tool` | `Arguments` as the object |

`update_steps` is an internal Antigravity tool and is passed over without
running the hook. Any other tool passes through with its own name and its
`args` object as `tool_input`. Antigravity also has `replace_file_content`
and `write_to_file`; hooks written for Claude Code that match `Edit|Write`
must also match those two names.
