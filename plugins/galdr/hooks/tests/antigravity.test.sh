#!/usr/bin/env bash
# Tests for the Antigravity route of the galdr plugin: the root hooks.json,
# the native manifest and the hooks that Antigravity runs through the shim.
#
# Why these cases: Antigravity (agy) with `.antigravity-plugin/plugin.json`
# runs only the root `hooks.json`, so that file must name exactly the hooks
# Antigravity can use, each through `sh ./shim/agent-hook-shim`, and it must
# stay free of the Claude-only hooks. The web-route and plan-track cases drive
# the real commands from hooks.json with the captured Antigravity fixtures and
# a sandboxed PATH: a stand-in curl answers the SearXNG probe, and plan-track's
# state must equal what Claude's input records. Where agy is installed, its
# plugin validator checks the manifest and hook shapes, both as agy reads them
# and under --strict without Claude's hooks/hooks.json (agy always warns about
# that file in a dual-harness plugin).
#
# Run:  bash antigravity.test.sh          (exit 0 = all green)
# The sandbox lives under ${TMPDIR:-/tmp} and is removed on exit.

# The checks are eval'd, so their $ expand at check time, and the variables
# they read look unused to shellcheck.
# shellcheck disable=SC2016,SC2034

set -uo pipefail

case $0 in */*) here=${0%/*} ;; *) here=. ;; esac
HERE=$(cd -P -- "$here" && pwd -P) || { echo "cannot resolve $0" >&2; exit 2; }
PLUGIN=${HERE%/*/*}
ROOT_HOOKS=$PLUGIN/hooks.json
FIXTURES=$PLUGIN/shim/tests/fixtures
[ -d "$FIXTURES" ] || { echo "missing $FIXTURES" >&2; exit 2; }
type -P jq >/dev/null || { echo "the tests need jq" >&2; exit 2; }

SB=$(mktemp -d "${TMPDIR:-/tmp}/antigravity-test.XXXXXX")
SB=$(cd -P -- "$SB" && pwd -P)
trap 'rm -rf -- "$SB"' EXIT

pass=0 fail=0
ok()  { printf '  \e[32m✓\e[0m %s\n' "$1"; pass=$((pass + 1)); }
bad() { printf '  \e[31m✗\e[0m %s\n%s\n' "$1" "$2"; fail=$((fail + 1)); }
rc="" out="" err=""
check() { if eval "$2"; then ok "$1"; else bad "$1" "    rc: $rc
    out: $out
    err: $err"; fi; }

# --- the sandbox -----------------------------------------------------------

SYS=$SB/sys STUBS=$SB/stubs
mkdir -p "$SYS" "$STUBS" "$SB/home" "$SB/state" "$SB/tmp" "$SB/data"
for t in bash sh jq find mkdir mv rm rmdir cat mktemp sleep; do
    p=$(type -P "$t") || { echo "the tests need $t, which is not installed" >&2; exit 2; }
    ln -s "$p" "$SYS/$t"
done

{ printf '#!%s\n' "$BASH"; cat <<'EOF'
if [ -n "${SEARX_STUB_LOG:-}" ]; then
    printf '%s\n' "$*" >>"$SEARX_STUB_LOG"
fi
printf '%s' "${STUB_HTTP_CODE:-200}"
EOF
} >"$STUBS/curl"
chmod +x "$STUBS/curl"
{ printf '#!%s\n' "$BASH"; cat <<'EOF'
exit 0
EOF
} >"$STUBS/searx"
chmod +x "$STUBS/searx"

reset_state() {
    rm -rf "$SB/state" "$SB/data"
    mkdir -p "$SB/state" "$SB/data" "$SB/tmp"
    rm -f "$SB/curl.log"
}

# run_cmd <command> <json> [ENV=VAL ...]: run a root-hooks command from the
# plugin root, as agy does, with Claude's fixture as Antigravity input. Sets
# $out, $rc and $err.
run_cmd() {
    local cmd=$1 json=$2
    shift 2
    : >"$SB/err"
    out=$(cd "$PLUGIN" && printf '%s' "$json" | env -i \
        HOME="$SB/home" PATH="$STUBS:$SYS" XDG_STATE_HOME="$SB/state" \
        TMPDIR="$SB/tmp" PLUGIN_ROOT="$PLUGIN" PLUGIN_DATA="$SB/data" \
        SEARXNG_URL="http://searx.example.org" SEARX_STUB_LOG="$SB/curl.log" \
        "$@" sh -c "$cmd" 2>"$SB/err")
    rc=$?
    err=$(<"$SB/err")
}

# --- the root hooks.json ---------------------------------------------------

echo "antigravity hooks.json"

cmd_pretool=$(jq -r '.galdr.PreToolUse[0].hooks[0].command // empty' "$ROOT_HOOKS" 2>/dev/null)
cmd_posttool=$(jq -r '.galdr.PostToolUse[0].hooks[0].command // empty' "$ROOT_HOOKS" 2>/dev/null)

check "the root hooks.json exists and is keyed by the plugin name galdr" \
    '[[ -f $ROOT_HOOKS ]] && [[ $(jq -r "keys_unsorted | sort | join(\",\")" "$ROOT_HOOKS" 2>/dev/null) == galdr ]]'
check "the root hooks.json names exactly PreToolUse, PostToolUse and SessionStart" \
    '[[ $(jq -r ".galdr | keys_unsorted | sort | join(\",\")" "$ROOT_HOOKS" 2>/dev/null) == PostToolUse,PreToolUse,SessionStart ]]'
check "SessionStart uses the flat shape with session-preflight and ssh-sockets" \
    'jq -e ".galdr.SessionStart | (type == \"array\") and (length == 2) and all(.[]; (type == \"object\") and (.type == \"command\") and (has(\"command\")) and (has(\"hooks\") | not) and (has(\"matcher\") | not))" "$ROOT_HOOKS" >/dev/null 2>&1'
check "PreToolUse groups search_web and runs web-route through the shim" \
    'jq -e ".galdr.PreToolUse | (length == 1) and (.[0].matcher == \"search_web\") and (.[0].hooks | length == 1) and (.[0].hooks[0].type == \"command\") and (.[0].hooks[0].command == \"sh ./shim/agent-hook-shim PreToolUse bash hooks/web-route.sh\") and (.[0].hooks[0].timeout | (type == \"number\") and (. > 55))" "$ROOT_HOOKS" >/dev/null 2>&1'
check "PostToolUse groups the edit and write tools and runs plan-track through the shim" \
    'jq -e ".galdr.PostToolUse | (length == 1) and ((.[0].matcher | split(\"|\") | sort | join(\"|\")) == \"edit_file|write_file\") and (.[0].hooks | length == 1) and (.[0].hooks[0].type == \"command\") and (.[0].hooks[0].command == \"sh ./shim/agent-hook-shim PostToolUse bash hooks/plan-track.sh\") and (.[0].hooks[0].timeout | (type == \"number\") and (. > 55))" "$ROOT_HOOKS" >/dev/null 2>&1'
check "the root hooks.json names exactly the four hooks through the shim" \
    'jq -e "[.galdr | .. | objects | select(.type? == \"command\") | .command] | sort == [\"sh ./shim/agent-hook-shim PostToolUse bash hooks/plan-track.sh\", \"sh ./shim/agent-hook-shim PreToolUse bash hooks/web-route.sh\", \"sh ./shim/agent-hook-shim SessionStart bash hooks/session-preflight.sh\", \"sh ./shim/agent-hook-shim SessionStart bash hooks/ssh-sockets.sh\"]" "$ROOT_HOOKS" >/dev/null 2>&1'
check "every root hook has a timeout above the shim's default 55 s" \
    'jq -e "[.galdr | .. | objects | select(.type? == \"command\") | .timeout] | (length == 4) and all(.[]; (type == \"number\") and (. > 55))" "$ROOT_HOOKS" >/dev/null 2>&1'
check "the Claude-only hooks and events stay out of the root hooks.json" \
    'jq -e "[.galdr | .. | objects | select(.type? == \"command\") | .command] | any(.[]; test(\"prune-claude-tmp|statusline-link|worktree-create|worktree-remove|worktree-subagent-stop\")) | not" "$ROOT_HOOKS" >/dev/null 2>&1'

# --- the native manifest ---------------------------------------------------

echo "antigravity manifest"

CLAUDE_MANIFEST=$PLUGIN/.claude-plugin/plugin.json
AGY_MANIFEST=$PLUGIN/.antigravity-plugin/plugin.json
check "the native manifest exists with the same name, version and description" \
    '[[ -f $AGY_MANIFEST ]] && jq -ne --slurpfile c "$CLAUDE_MANIFEST" --slurpfile a "$AGY_MANIFEST" "\$c[0].name == \$a[0].name and \$c[0].version == \$a[0].version and \$c[0].description == \$a[0].description" >/dev/null 2>&1'

# --- web-route through the shim --------------------------------------------

echo "antigravity web-route"

reset_state
run_cmd "$cmd_pretool" "$(<"$FIXTURES/PreToolUse-search_web.json")" STUB_HTTP_CODE=200
check "SearXNG up: the search_web fixture is denied with a reason naming searx" \
    '[[ $rc == 0 && -z $err ]] && jq -e ".decision == \"deny\" and (.reason | contains(\"searx\"))" >/dev/null <<<"$out"'
check "the reason carries the query from the Antigravity fixture" \
    'jq -e ".reason | contains(\"NixOS 26.11 release date\")" >/dev/null <<<"$out"'
check "the deny is one JSON object and nothing else" \
    '(( $(wc -l <<<"$out") == 1 )) && jq -e "type == \"object\"" >/dev/null <<<"$out"'
check "the probe went to the stand-in SearXNG" \
    '[[ -s $SB/curl.log ]] && grep -q "http://searx.example.org/healthz" "$SB/curl.log"'

reset_state
run_cmd "$cmd_pretool" "$(<"$FIXTURES/PreToolUse-search_web.json")" STUB_HTTP_CODE=000
check "SearXNG down: the search_web fixture is allowed" \
    '[[ $rc == 0 && -z $err ]] && jq -e ". == {decision:\"allow\"}" >/dev/null <<<"$out"'

# --- plan-track through the shim -------------------------------------------

echo "antigravity plan-track"

PLANS=$SB/plans
mkdir -p "$PLANS"
PLAN=$PLANS/2026-12-17-demo.md
printf -- '---\nprogress: 0\n---\n' >"$PLAN"
printf '{"plans":{"dir":"%s"}}\n' "$PLANS" >"$SB/config.json"
CONV=00000000-0000-0000-0000-000000000000

jq --arg p "$PLAN" '.toolCall.args.Path = $p' "$FIXTURES/PostToolUse-edit_file.json" >"$SB/edit.json"
reset_state
run_cmd "$cmd_posttool" "$(<"$SB/edit.json")" GALDR_CONFIG="$SB/config.json"
STATE=$SB/state/galdr/plan/$CONV
check "the edit_file fixture records the plan, as Claude's input does" \
    '[[ $rc == 0 && -z $err ]] && jq -e ". == {}" >/dev/null <<<"$out" && [ -f "$STATE" ] && [ "$(<"$STATE")" = "$PLAN" ]'

CLAUDE_STATE=$SB/claude-state
mkdir -p "$CLAUDE_STATE"
jq -nc --arg s "$CONV" --arg p "$PLAN" \
    '{session_id: $s, hook_event_name: "PostToolUse", tool_name: "Edit", tool_input: {file_path: $p}}' |
    env -i HOME="$SB/home" PATH="$SYS" XDG_STATE_HOME="$CLAUDE_STATE" \
        GALDR_CONFIG="$SB/config.json" bash "$PLUGIN/hooks/plan-track.sh" \
        >"$SB/claude.out" 2>"$SB/claude.err"
check "plan-track records the same state file for Claude's input and Antigravity's" \
    '[ -f "$CLAUDE_STATE/galdr/plan/$CONV" ] && [ -f "$STATE" ] && [ "$(<"$STATE")" = "$(<"$CLAUDE_STATE/galdr/plan/$CONV")" ]'

jq --arg p "$PLAN" '.toolCall.args.Path = $p' "$FIXTURES/PostToolUse-write_file.json" >"$SB/write.json"
reset_state
run_cmd "$cmd_posttool" "$(<"$SB/write.json")" GALDR_CONFIG="$SB/config.json"
check "the write_file fixture records the plan too" \
    '[[ $rc == 0 && -z $err ]] && jq -e ". == {}" >/dev/null <<<"$out" && [ -f "$STATE" ] && [ "$(<"$STATE")" = "$PLAN" ]'

# --- agy plugin validate ---------------------------------------------------

echo "antigravity agy validation"

if command -v agy >/dev/null 2>&1; then
    agy plugin validate --json "$PLUGIN" >"$SB/validate.json" 2>"$SB/validate.err"
    v_rc=$?
    rc=$v_rc out="" err=$(<"$SB/validate.err")
    check "agy validates the plugin without errors" \
        '[[ $v_rc == 0 ]] && jq -e "[.findings[] | select(.severity == \"error\")] | length == 0" >/dev/null <"$SB/validate.json"'
    check "the only agy warning is Claude's hooks/hooks.json, which agy never loads" \
        '[[ $(jq -r "[.findings[] | select(.severity == \"warning\")] | length" <"$SB/validate.json") == 1 ]] && jq -e "[.findings[] | select(.severity == \"warning\") | .file == \"hooks/hooks.json\" and (.message | startswith(\"never loaded\"))] | all" >/dev/null <"$SB/validate.json"'

    mkdir -p "$SB/strict"
    cp -R "$PLUGIN" "$SB/strict/plugin"
    rm -f "$SB/strict/plugin/hooks/hooks.json"
    agy plugin validate --strict "$SB/strict/plugin" >"$SB/strict.out" 2>"$SB/strict.err"
    v_rc=$?
    rc=$v_rc out=$(<"$SB/strict.out") err=$(<"$SB/strict.err")
    check "agy plugin validate --strict passes the Antigravity files" \
        '[[ $v_rc == 0 ]]'
else
    printf '  skip agy plugin validate (agy is not on PATH)\n'
fi

printf '\n%d passed, %d failed\n' "$pass" "$fail"
((fail == 0))
