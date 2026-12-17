#!/bin/sh
# Stand-in hook for the shim tests: echoes its stdin to stdout (so the shim
# parses the Claude JSON it built) and, when CAPTURE_FILE is set, saves it.
# When CAPTURE_ENV_FILE is set, records the environment the shim provides.

if [ -n "${CAPTURE_FILE:-}" ]; then
    tee "$CAPTURE_FILE"
else
    cat
fi
if [ -n "${CAPTURE_ENV_FILE:-}" ]; then
    {
        printf 'CLAUDE_PLUGIN_ROOT=%s\n' "${CLAUDE_PLUGIN_ROOT-}"
        printf 'CLAUDE_PROJECT_DIR=%s\n' "${CLAUDE_PROJECT_DIR-}"
        printf 'AGENT_HARNESS=%s\n' "${AGENT_HARNESS-}"
    } >"$CAPTURE_ENV_FILE"
fi
