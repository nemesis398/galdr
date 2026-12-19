#!/usr/bin/env bash
# cmd-guard.sh: PreToolUse hook for Bash (the plugin's README; hooks.json
# wires it with the matcher "Bash"). It starts cmd-guard.py, which holds the
# rules and the reasons, and passes the hook input on stdin through to it.
#
# This file exists for one case: without python3 the hook says nothing and
# the command runs. Bash 3.2 is enough for it.
#
# Tests: tests/cmd-guard.test.sh, run with bash and no arguments.

command -v python3 >/dev/null 2>&1 || exit 0
# -I keeps the project's folder and the user's site-packages out of the import
# path, so a json.py in the working directory cannot replace the real one.
python3 -I "${BASH_SOURCE[0]%/*}/cmd-guard.py" 2>/dev/null
exit 0
