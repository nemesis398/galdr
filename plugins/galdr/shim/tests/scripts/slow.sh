#!/bin/sh
# Stand-in hook for the shim tests: runs longer than SHIM_TIMEOUT so the
# shim's timeout path is exercised. When HOOK_PID_FILE is set it records its
# pid first. exec replaces the shell, so killing the command's pid kills the
# sleep itself.

if [ -n "${HOOK_PID_FILE:-}" ]; then
    printf '%s\n' "$$" >"$HOOK_PID_FILE"
fi
exec sleep "${1:-5}"
