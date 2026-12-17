#!/bin/sh
# Stand-in hook for the shim tests: waits HOOK_SLEEP seconds when set, prints
# HOOK_STDOUT_FILE to stdout and HOOK_STDERR_FILE to stderr, then exits with
# HOOK_EXIT (default 0).

if [ -n "${HOOK_SLEEP:-}" ]; then
    sleep "$HOOK_SLEEP"
fi
if [ -n "${HOOK_STDOUT_FILE:-}" ]; then
    cat "$HOOK_STDOUT_FILE"
fi
if [ -n "${HOOK_STDERR_FILE:-}" ]; then
    cat "$HOOK_STDERR_FILE" >&2
fi
exit "${HOOK_EXIT:-0}"
