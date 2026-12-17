#!/bin/sh
# Stand-in hook for the shim tests: runs longer than SHIM_TIMEOUT so the
# shim's timeout path is exercised. exec replaces the shell, so killing the
# command's pid kills the sleep itself.

exec sleep "${1:-5}"
