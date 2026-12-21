#!/usr/bin/env bash
# Tests for agent-hook-shim, the Antigravity-to-Claude hook translation, and
# check-vendored.sh beside it.
#
# The shim lives at plugins/galdr/shim/agent-hook-shim; README.md beside it
# holds the contract. Each check is one promise of that contract: the Claude
# input built from every captured Antigravity fixture, each reply form, a
# crash, a timeout, hostile input, a missing jq, the pass-over cases, and POSIX
# syntax. check-vendored.sh is tested at the end with a matching copy and
# copies that drifted.
#
# Run:  bash agent-hook-shim.test.sh          (exit 0 = all green)
# The sandbox lives under ${TMPDIR:-/tmp} and is removed on exit.

# The checks are eval'd, so their $ expand at check time, and the variables
# they read look unused to shellcheck.
# shellcheck disable=SC2016,SC2034

set -uo pipefail

SELF=$(readlink -f "$0")
HERE=${SELF%/*}
SHIM_DIR=${HERE%/*}
PLUGIN=${SHIM_DIR%/*}
SHIM=$SHIM_DIR/agent-hook-shim
FIXTURES=$HERE/fixtures
SCRIPTS=$HERE/scripts
CHECK_VENDORED=$SHIM_DIR/check-vendored.sh
VERSION_FILE=$SHIM_DIR/VERSION
type -P jq >/dev/null || { echo "the tests need jq" >&2; exit 2; }
REAL_JQ=$(type -P jq)
REAL_SLEEP=$(type -P sleep)

SHIM_RUN=()
set_shim_run() {
    if [ -n "${SHIM_SH:-}" ]; then
        SHIM_RUN=("$SHIM_SH" "$SHIM")
    else
        SHIM_RUN=("$SHIM")
    fi
}
set_shim_run

SB=$(mktemp -d "${TMPDIR:-/tmp}/agent-hook-shim-test.XXXXXX")
SB=$(cd -P -- "$SB" && pwd -P)
trap 'rm -rf "$SB"' EXIT
: >"$SB/err"

pass=0 fail=0 suite=""
ok()  { printf '  \e[32m✓\e[0m %s%s\n' "$suite" "$1"; pass=$((pass + 1)); }
bad() { printf '  \e[31m✗\e[0m %s%s\n%s\n' "$suite" "$1" "$2"; fail=$((fail + 1)); }
rc="" out="" err="" missing="" want=""
check() { if eval "$2"; then ok "$1"; else bad "$1" "    rc: $rc
    out: $out
    err: $err
    missing: $missing"; fi; }

same_json() {
    [ -n "${1:-}" ] && jq -e -n --argjson a "$1" --argjson b "$2" '$a == $b' >/dev/null 2>&1
}
same_file_json() {
    [ -f "$1" ] && [ -n "${2:-}" ] && jq -e --argjson want "$2" '. == $want' "$1" >/dev/null 2>&1
}

CONV=00000000-0000-0000-0000-000000000000
CWD=/home/user/project
TRANSCRIPT="/home/user/.gemini/antigravity-cli/brain/$CONV/.system_generated/logs/transcript_full.jsonl"
CAP=$SB/cap.json

# Wrappers for the timeout, signal and broken-jq tests. The sleep wrapper logs
# every sleep pid; the stretch variant turns the watcher's 1 s sleep into 20 s
# so a watcher left behind is visible. The jq wrapper refuses --rawfile.
SLEEP_LOG=$SB/sleep-pids
make_sleepbin() {
    local dir=$1 stretch=$2
    mkdir -p "$dir"
    {
        printf '%s\n' '#!/bin/sh'
        printf 'printf "%%s\\n" "$$" >>"%s"\n' "$SLEEP_LOG"
        if [ "$stretch" = 1 ]; then
            printf '%s\n' 'if [ "${1:-}" = 1 ]; then set -- 20; fi'
        fi
        printf 'exec "%s" "$@"\n' "$REAL_SLEEP"
    } >"$dir/sleep"
    chmod +x "$dir/sleep"
}
SLEEPBIN=$SB/sleepbin
SIGSLEEPBIN=$SB/sigsleepbin
make_sleepbin "$SLEEPBIN" 0
make_sleepbin "$SIGSLEEPBIN" 1

make_no_rawfile_jq() {
    local dir=$1
    mkdir -p "$dir"
    {
        printf '%s\n' '#!/bin/sh'
        printf '%s\n' 'for a in "$@"; do'
        printf '%s\n' '    if [ "$a" = "--rawfile" ]; then'
        printf '%s\n' '        echo "jq: --rawfile is not supported" >&2'
        printf '%s\n' '        exit 2'
        printf '%s\n' '    fi'
        printf '%s\n' 'done'
        printf 'exec "%s" "$@"\n' "$REAL_JQ"
    } >"$dir/jq"
    chmod +x "$dir/jq"
}
NORAW=$SB/jq-norawfile
make_no_rawfile_jq "$NORAW"

make_no_regex_jq() {
    local dir=$1
    mkdir -p "$dir"
    {
        printf '%s\n' '#!/bin/sh'
        printf '%s\n' 'for a in "$@"; do'
        printf '%s\n' '    case $a in'
        printf '%s\n' '        *"sub("*|*"test("*)'
        printf '%s\n' '            echo "jq: regex builtins are not available" >&2'
        printf '%s\n' '            exit 3'
        printf '%s\n' '            ;;'
        printf '%s\n' '    esac'
        printf '%s\n' 'done'
        printf 'exec "%s" "$@"\n' "$REAL_JQ"
    } >"$dir/jq"
    chmod +x "$dir/jq"
}
NOREGEX=$SB/jq-noregex
make_no_regex_jq "$NOREGEX"

want_base() {
    jq -nc --arg ev "$1" --arg conv "$CONV" --arg cwd "$CWD" --arg tr "$TRANSCRIPT" \
        '{hook_event_name: $ev, session_id: $conv, cwd: $cwd, transcript_path: $tr}'
}
want_with() {
    jq -nc --argjson base "$(want_base "$1")" --argjson extra "$2" '$base + $extra'
}

# run_shim [--cd dir] <event> <stdin-file> <command> [args...]
# Runs the shim and sets out, rc and err. Environment assignments before the
# call (CAPTURE_FILE, SHIM_TIMEOUT, PATH, ...) reach the shim; PLUGIN_ROOT is
# passed through when the caller sets it and cleared otherwise.
run_shim() {
    local cd_dir="" event input
    if [ "${1:-}" = --cd ]; then
        cd_dir=$2
        shift 2
    fi
    event=$1
    input=$2
    shift 2
    : >"$SB/err"
    if [ -n "$cd_dir" ]; then
        out=$(cd "$cd_dir" && PLUGIN_ROOT="${PLUGIN_ROOT-}" "${SHIM_RUN[@]}" "$event" "$@" <"$input" 2>"$SB/err")
    else
        out=$(PLUGIN_ROOT="${PLUGIN_ROOT-}" "${SHIM_RUN[@]}" "$event" "$@" <"$input" 2>"$SB/err")
    fi
    rc=$?
    err=$(<"$SB/err")
}

capture_fixture() {
    rm -f "$CAP"
    CAPTURE_FILE=$CAP run_shim "$1" "$2" sh "$SCRIPTS/echo-input.sh"
}

reply_run() {
    HOOK_STDOUT_FILE=$3 HOOK_STDERR_FILE=$4 HOOK_EXIT=$5 \
        run_shim "$1" "$2" sh "$SCRIPTS/reply.sh"
}

run_main_cases() {

# --- fixtures: Antigravity input to Claude input ------------------------------

capture_fixture SessionStart "$FIXTURES/SessionStart.json"
want=$(want_with SessionStart '{"source":"startup"}')
check "fixture SessionStart builds the Claude input" \
    '[[ $rc == 0 && -f "$CAP" ]] && same_file_json "$CAP" "$want"'

capture_fixture UserPromptSubmit "$FIXTURES/PreInvocation.json"
want=$(want_with UserPromptSubmit '{"prompt":"(the user prompt)"}')
check "fixture PreInvocation maps to UserPromptSubmit with prompt" \
    '[[ $rc == 0 && -f "$CAP" ]] && same_file_json "$CAP" "$want"'

capture_fixture PreToolUse "$FIXTURES/PreToolUse-run_command.json"
want=$(want_with PreToolUse '{"tool_name":"Bash","tool_input":{"command":"echo hi"}}')
check "fixture PreToolUse-run_command maps to Bash" \
    '[[ $rc == 0 && -f "$CAP" ]] && same_file_json "$CAP" "$want"'

capture_fixture PreToolUse "$FIXTURES/PreToolUse-read_file.json"
want=$(want_with PreToolUse '{"tool_name":"Read","tool_input":{"file_path":"/home/user/project/notes.txt"}}')
check "fixture PreToolUse-read_file maps to Read" \
    '[[ $rc == 0 && -f "$CAP" ]] && same_file_json "$CAP" "$want"'

capture_fixture PreToolUse "$FIXTURES/PreToolUse-edit_file.json"
want=$(want_with PreToolUse '{"tool_name":"Edit","tool_input":{"file_path":"/home/user/project/notes.txt","old_string":"hello from the recon","new_string":"hello from the recon!"}}')
check "fixture PreToolUse-edit_file maps to Edit" \
    '[[ $rc == 0 && -f "$CAP" ]] && same_file_json "$CAP" "$want"'

capture_fixture PreToolUse "$FIXTURES/PreToolUse-write_file.json"
want=$(want_with PreToolUse '{"tool_name":"Write","tool_input":{"file_path":"/home/user/project/new.txt","content":"x"}}')
check "fixture PreToolUse-write_file maps to Write" \
    '[[ $rc == 0 && -f "$CAP" ]] && same_file_json "$CAP" "$want"'

capture_fixture PreToolUse "$FIXTURES/PreToolUse-search_web.json"
want=$(want_with PreToolUse '{"tool_name":"WebSearch","tool_input":{"query":"NixOS 26.11 release date"}}')
check "fixture PreToolUse-search_web maps to WebSearch" \
    '[[ $rc == 0 && -f "$CAP" ]] && same_file_json "$CAP" "$want"'

capture_fixture PreToolUse "$FIXTURES/PreToolUse-call_mcp_tool.json"
want=$(want_with PreToolUse '{"tool_name":"mcp__context7__resolve-library-id","tool_input":{"libraryName":"nixpkgs","query":"nixpkgs"}}')
check "fixture PreToolUse-call_mcp_tool maps to mcp__Server__Tool" \
    '[[ $rc == 0 && -f "$CAP" ]] && same_file_json "$CAP" "$want"'

capture_fixture PostToolUse "$FIXTURES/PostToolUse-run_command.json"
want=$(want_with PostToolUse '{"tool_name":"Bash","tool_input":{"command":"echo hi"},"tool_response":{}}')
check "fixture PostToolUse-run_command maps to Bash with tool_response {}" \
    '[[ $rc == 0 && -f "$CAP" ]] && same_file_json "$CAP" "$want"'

capture_fixture PostToolUse "$FIXTURES/PostToolUse-read_file.json"
want=$(want_with PostToolUse '{"tool_name":"Read","tool_input":{"file_path":"/home/user/project/notes.txt"},"tool_response":{}}')
check "fixture PostToolUse-read_file maps to Read with tool_response {}" \
    '[[ $rc == 0 && -f "$CAP" ]] && same_file_json "$CAP" "$want"'

capture_fixture PostToolUse "$FIXTURES/PostToolUse-edit_file.json"
want=$(want_with PostToolUse '{"tool_name":"Edit","tool_input":{"file_path":"/home/user/project/notes.txt","old_string":"hello from the recon","new_string":"hello from the recon!"},"tool_response":{}}')
check "fixture PostToolUse-edit_file maps to Edit with tool_response {}" \
    '[[ $rc == 0 && -f "$CAP" ]] && same_file_json "$CAP" "$want"'

capture_fixture PostToolUse "$FIXTURES/PostToolUse-write_file.json"
want=$(want_with PostToolUse '{"tool_name":"Write","tool_input":{"file_path":"/home/user/project/new.txt","content":"x"},"tool_response":{}}')
check "fixture PostToolUse-write_file maps to Write with tool_response {}" \
    '[[ $rc == 0 && -f "$CAP" ]] && same_file_json "$CAP" "$want"'

capture_fixture PostToolUse "$FIXTURES/PostToolUse-search_web.json"
want=$(want_with PostToolUse '{"tool_name":"WebSearch","tool_input":{"query":"NixOS 26.11 release date"},"tool_response":{}}')
check "fixture PostToolUse-search_web maps to WebSearch with tool_response {}" \
    '[[ $rc == 0 && -f "$CAP" ]] && same_file_json "$CAP" "$want"'

capture_fixture PostToolUse "$FIXTURES/PostToolUse-call_mcp_tool.json"
want=$(want_with PostToolUse '{"tool_name":"mcp__context7__resolve-library-id","tool_input":{"libraryName":"nixpkgs","query":"nixpkgs"},"tool_response":{}}')
check "fixture PostToolUse-call_mcp_tool maps to mcp__Server__Tool with tool_response {}" \
    '[[ $rc == 0 && -f "$CAP" ]] && same_file_json "$CAP" "$want"'

capture_fixture Stop "$FIXTURES/Stop.json"
want=$(want_with Stop '{"stop_hook_active":false}')
check "fixture Stop builds the Claude input with stop_hook_active false" \
    '[[ $rc == 0 && -f "$CAP" ]] && same_file_json "$CAP" "$want"'

jq '.continuationActive = true' "$FIXTURES/Stop.json" >"$SB/stop-continuing.json"
capture_fixture Stop "$SB/stop-continuing.json"
want=$(want_with Stop '{"stop_hook_active":true}')
check "Stop continuationActive true maps to stop_hook_active true" \
    '[[ $rc == 0 && -f "$CAP" ]] && same_file_json "$CAP" "$want"'

jq 'del(.continuationActive)' "$FIXTURES/Stop.json" >"$SB/stop-missing.json"
capture_fixture Stop "$SB/stop-missing.json"
want=$(want_with Stop '{"stop_hook_active":false}')
check "Stop without continuationActive maps to stop_hook_active false" \
    '[[ $rc == 0 && -f "$CAP" ]] && same_file_json "$CAP" "$want"'

jq '.continuationActive = "yes"' "$FIXTURES/Stop.json" >"$SB/stop-nonbool.json"
capture_fixture Stop "$SB/stop-nonbool.json"
want=$(want_with Stop '{"stop_hook_active":false}')
check "Stop with non-boolean continuationActive maps to stop_hook_active false" \
    '[[ $rc == 0 && -f "$CAP" ]] && same_file_json "$CAP" "$want"'

rm -f "$CAP"
CAPTURE_FILE=$CAP run_shim PostInvocation "$FIXTURES/PostInvocation.json" sh "$SCRIPTS/echo-input.sh"
want='{}'
check "unknown event PostInvocation: stderr error and {} without running the script" \
    '[[ $rc == 0 && -n $err ]] && same_json "$out" "$want" && [ ! -e "$CAP" ]'

# --- environment --------------------------------------------------------------

ENV_FILE=$SB/env.txt
rm -f "$ENV_FILE"
CAPTURE_ENV_FILE=$ENV_FILE PLUGIN_ROOT=/home/user/plugin \
    run_shim SessionStart "$FIXTURES/SessionStart.json" sh "$SCRIPTS/echo-input.sh"
check "environment: CLAUDE_PLUGIN_ROOT, CLAUDE_PROJECT_DIR and AGENT_HARNESS" \
    '[[ $rc == 0 && -f "$ENV_FILE" ]] &&
     [[ $(sed -n "s/^CLAUDE_PLUGIN_ROOT=//p" "$ENV_FILE") == /home/user/plugin ]] &&
     [[ $(sed -n "s/^CLAUDE_PROJECT_DIR=//p" "$ENV_FILE") == /home/user/project ]] &&
     [[ $(sed -n "s/^AGENT_HARNESS=//p" "$ENV_FILE") == antigravity ]]'

mkdir -p "$SB/plugin-root"
rm -f "$ENV_FILE"
CAPTURE_ENV_FILE=$ENV_FILE PLUGIN_ROOT='' run_shim --cd "$SB/plugin-root" \
    SessionStart "$FIXTURES/SessionStart.json" sh "$SCRIPTS/echo-input.sh"
check "environment: CLAUDE_PLUGIN_ROOT falls back to the cwd" \
    '[[ $rc == 0 && -f "$ENV_FILE" ]] &&
     [[ $(sed -n "s/^CLAUDE_PLUGIN_ROOT=//p" "$ENV_FILE") == "$SB/plugin-root" ]]'

jq '.workspacePaths = []' "$FIXTURES/SessionStart.json" >"$SB/no-ws.json"
rm -f "$ENV_FILE"
CAPTURE_ENV_FILE=$ENV_FILE PLUGIN_ROOT=/home/user/plugin \
    run_shim SessionStart "$SB/no-ws.json" sh "$SCRIPTS/echo-input.sh"
check "environment: CLAUDE_PROJECT_DIR falls back to cwd with an empty workspacePaths" \
    '[[ $rc == 0 && -f "$ENV_FILE" ]] &&
     [[ $(sed -n "s/^CLAUDE_PROJECT_DIR=//p" "$ENV_FILE") == /home/user/project ]]'

jq '.workspacePaths = ["/ws"] | .cwd = "/elsewhere"' "$FIXTURES/SessionStart.json" >"$SB/ws-diff.json"
rm -f "$ENV_FILE"
CAPTURE_ENV_FILE=$ENV_FILE PLUGIN_ROOT=/home/user/plugin \
    run_shim SessionStart "$SB/ws-diff.json" sh "$SCRIPTS/echo-input.sh"
check "environment: CLAUDE_PROJECT_DIR takes workspacePaths[0] over cwd" \
    '[[ $rc == 0 && -f "$ENV_FILE" ]] &&
     [[ $(sed -n "s/^CLAUDE_PROJECT_DIR=//p" "$ENV_FILE") == /ws ]]'

for ws_case in 'nonarray:"/ws"' 'blank:["", "/ws"]' 'spaces:["  ", "/ws"]' 'nonstring:[42, "/ws"]' 'missing:null'; do
    ws_name=${ws_case%%:*}
    ws_value=${ws_case#*:}
    if [ "$ws_name" = missing ]; then
        jq 'del(.workspacePaths)' "$FIXTURES/SessionStart.json" >"$SB/ws-$ws_name.json"
    else
        jq '.workspacePaths = '"$ws_value" "$FIXTURES/SessionStart.json" >"$SB/ws-$ws_name.json"
    fi
    rm -f "$ENV_FILE"
    CAPTURE_ENV_FILE=$ENV_FILE PLUGIN_ROOT=/home/user/plugin \
        run_shim SessionStart "$SB/ws-$ws_name.json" sh "$SCRIPTS/echo-input.sh"
    check "environment: CLAUDE_PROJECT_DIR falls back to cwd for workspacePaths $ws_name" \
        '[[ $rc == 0 && -f "$ENV_FILE" ]] &&
         [[ $(sed -n "s/^CLAUDE_PROJECT_DIR=//p" "$ENV_FILE") == /home/user/project ]]'
done

# --- reply forms --------------------------------------------------------------

printf 'Session ready\n' >"$SB/plain.txt"
reply_run SessionStart "$FIXTURES/SessionStart.json" "$SB/plain.txt" /dev/null 0
want=$(jq -nc --arg m 'Session ready' '{injectSteps:[{userMessage:$m}]}')
check "SessionStart plain stdout becomes injectSteps" \
    '[[ $rc == 0 && -z $err ]] && same_json "$out" "$want"'

printf '%s' '{"systemMessage":"one line","hookSpecificOutput":{"hookEventName":"SessionStart","additionalContext":"the detail"}}' >"$SB/ctx.json"
reply_run SessionStart "$FIXTURES/SessionStart.json" "$SB/ctx.json" /dev/null 0
want=$(jq -nc --arg m 'the detail' '{injectSteps:[{userMessage:$m}]}')
check "SessionStart additionalContext becomes injectSteps" \
    '[[ $rc == 0 && -z $err ]] && same_json "$out" "$want"'

printf 'prompt one\nprompt two\n' >"$SB/promptout.txt"
reply_run UserPromptSubmit "$FIXTURES/PreInvocation.json" "$SB/promptout.txt" /dev/null 0
want=$(jq -nc --arg m $'prompt one\nprompt two' '{injectSteps:[{userMessage:$m}]}')
check "UserPromptSubmit plain stdout becomes injectSteps, newlines kept" \
    '[[ $rc == 0 && -z $err ]] && same_json "$out" "$want"'

{ printf 'x'; head -c 200000 /dev/zero | tr '\000' '\n'; } >"$SB/trailing-newlines.txt"
SECONDS=0
reply_run SessionStart "$FIXTURES/SessionStart.json" "$SB/trailing-newlines.txt" /dev/null 0
elapsed=$SECONDS
want=$(jq -nc --arg m 'x' '{injectSteps:[{userMessage:$m}]}')
check "200000 trailing newlines trim in under 5 s and keep the text" \
    '[[ $rc == 0 && -z $err && $elapsed -lt 5 ]] && same_json "$out" "$want"'

printf '%s' '{"hookSpecificOutput":{"hookEventName":"UserPromptSubmit","additionalContext":"context for the prompt"}}' >"$SB/pctx.json"
reply_run UserPromptSubmit "$FIXTURES/PreInvocation.json" "$SB/pctx.json" /dev/null 0
want=$(jq -nc --arg m 'context for the prompt' '{injectSteps:[{userMessage:$m}]}')
check "UserPromptSubmit additionalContext becomes injectSteps" \
    '[[ $rc == 0 && -z $err ]] && same_json "$out" "$want"'

reply_run SessionStart "$FIXTURES/SessionStart.json" /dev/null /dev/null 0
want='{}'
check "SessionStart empty stdout replies {}" \
    '[[ $rc == 0 && -z $err ]] && same_json "$out" "$want"'

printf '%s' '{"hookSpecificOutput":{"hookEventName":"SessionStart"}}' >"$SB/nofield.json"
reply_run SessionStart "$FIXTURES/SessionStart.json" "$SB/nofield.json" /dev/null 0
want='{}'
check "SessionStart JSON without additionalContext replies {}" \
    '[[ $rc == 0 && -z $err ]] && same_json "$out" "$want"'

reply_run PreToolUse "$FIXTURES/PreToolUse-run_command.json" /dev/null /dev/null 0
want='{"decision":"allow"}'
check "PreToolUse empty stdout allows" \
    '[[ $rc == 0 && -z $err ]] && same_json "$out" "$want"'

printf 'just some text from the hook\n' >"$SB/plaintext.txt"
reply_run PreToolUse "$FIXTURES/PreToolUse-run_command.json" "$SB/plaintext.txt" /dev/null 0
want='{"decision":"allow"}'
check "PreToolUse plain text stdout allows" \
    '[[ $rc == 0 && -z $err ]] && same_json "$out" "$want"'

printf '%s' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","additionalContext":"note"}}' >"$SB/ptctx.json"
reply_run PreToolUse "$FIXTURES/PreToolUse-run_command.json" "$SB/ptctx.json" /dev/null 0
want='{"decision":"allow"}'
check "PreToolUse JSON without a decision allows" \
    '[[ $rc == 0 && -z $err ]] && same_json "$out" "$want"'

printf '%s' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow"}}' >"$SB/ptallow.json"
reply_run PreToolUse "$FIXTURES/PreToolUse-run_command.json" "$SB/ptallow.json" /dev/null 0
want='{"decision":"allow"}'
check "PreToolUse permissionDecision allow replies allow" \
    '[[ $rc == 0 && -z $err ]] && same_json "$out" "$want"'

printf '%s' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow","updatedInput":{"command":"safe"}}}' >"$SB/ptupdated.json"
reply_run PreToolUse "$FIXTURES/PreToolUse-run_command.json" "$SB/ptupdated.json" /dev/null 0
want=$(jq -nc --arg r 'the hook rewrote the tool input, which Antigravity cannot apply' '{decision:"deny",reason:$r}')
check "PreToolUse allow with hookSpecificOutput updatedInput replies deny" \
    '[[ $rc == 0 && -z $err ]] && same_json "$out" "$want"'

printf '%s' '{"updatedInput":{"command":"safe"}}' >"$SB/ptupdated-top.json"
reply_run PreToolUse "$FIXTURES/PreToolUse-run_command.json" "$SB/ptupdated-top.json" /dev/null 0
want=$(jq -nc --arg r 'the hook rewrote the tool input, which Antigravity cannot apply' '{decision:"deny",reason:$r}')
check "PreToolUse top-level updatedInput replies deny" \
    '[[ $rc == 0 && -z $err ]] && same_json "$out" "$want"'

printf '%s' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow","permissionDecisionReason":"rewrote for safety","updatedInput":{"command":"safe"}}}' >"$SB/ptupdated-reason.json"
reply_run PreToolUse "$FIXTURES/PreToolUse-run_command.json" "$SB/ptupdated-reason.json" /dev/null 0
want=$(jq -nc --arg r 'rewrote for safety' '{decision:"deny",reason:$r}')
check "PreToolUse updatedInput replies deny with the hook's own reason" \
    '[[ $rc == 0 && -z $err ]] && same_json "$out" "$want"'

printf '%s' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"do not run that","updatedInput":{"command":"safe"}}}' >"$SB/ptdeny-updated.json"
reply_run PreToolUse "$FIXTURES/PreToolUse-run_command.json" "$SB/ptdeny-updated.json" /dev/null 0
want=$(jq -nc --arg r 'do not run that' '{decision:"deny",reason:$r}')
check "PreToolUse deny with updatedInput still replies deny with the deny reason" \
    '[[ $rc == 0 && -z $err ]] && same_json "$out" "$want"'

reply_run PostToolUse "$FIXTURES/PostToolUse-run_command.json" "$SB/plaintext.txt" /dev/null 0
want='{}'
check "PostToolUse plain stdout replies {}" \
    '[[ $rc == 0 && -z $err ]] && same_json "$out" "$want"'

reply_run Stop "$FIXTURES/Stop.json" "$SB/plaintext.txt" /dev/null 0
want='{}'
check "Stop plain stdout replies {}" \
    '[[ $rc == 0 && -z $err ]] && same_json "$out" "$want"'

printf '%s' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"do not run that"}}' >"$SB/ptdeny.json"
reply_run PreToolUse "$FIXTURES/PreToolUse-run_command.json" "$SB/ptdeny.json" /dev/null 0
want=$(jq -nc --arg r 'do not run that' '{decision:"deny",reason:$r}')
check "PreToolUse permissionDecision deny replies deny with reason" \
    '[[ $rc == 0 ]] && same_json "$out" "$want"'

printf '%s' '{"decision":"block","reason":"blocked for a reason"}' >"$SB/block.json"
reply_run PreToolUse "$FIXTURES/PreToolUse-run_command.json" "$SB/block.json" /dev/null 0
want=$(jq -nc --arg r 'blocked for a reason' '{decision:"deny",reason:$r}')
check "PreToolUse decision block replies deny with reason" \
    '[[ $rc == 0 ]] && same_json "$out" "$want"'

printf '%s' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"ask","permissionDecisionReason":"may I?"}}' >"$SB/ptask.json"
reply_run PreToolUse "$FIXTURES/PreToolUse-run_command.json" "$SB/ptask.json" /dev/null 0
want=$(jq -nc --arg r 'may I?' '{decision:"deny_unless_prior_grant",reason:$r}')
check "PreToolUse permissionDecision ask replies deny_unless_prior_grant with the reason" \
    '[[ $rc == 0 ]] && same_json "$out" "$want"'

printf '%s' '{"decision":"ask","reason":"top-level ask"}' >"$SB/ask-top.json"
reply_run PreToolUse "$FIXTURES/PreToolUse-run_command.json" "$SB/ask-top.json" /dev/null 0
want=$(jq -nc --arg r 'top-level ask' '{decision:"deny_unless_prior_grant",reason:$r}')
check "PreToolUse top-level decision ask replies deny_unless_prior_grant with the reason" \
    '[[ $rc == 0 ]] && same_json "$out" "$want"'

printf '%s' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"ask"}}' >"$SB/ptask-bare.json"
reply_run PreToolUse "$FIXTURES/PreToolUse-run_command.json" "$SB/ptask-bare.json" /dev/null 0
want=$(jq -nc --arg r 'the hook asked for confirmation, which Antigravity cannot ask the user for here' '{decision:"deny_unless_prior_grant",reason:$r}')
check "PreToolUse ask without a reason replies with the fallback reason" \
    '[[ $rc == 0 ]] && same_json "$out" "$want"'

printf '%s' '{"hookSpecificOutput":{"hookEventName":"PostToolUse","permissionDecision":"ask","permissionDecisionReason":"may I?"}}' >"$SB/post-ask.json"
reply_run PostToolUse "$FIXTURES/PostToolUse-run_command.json" "$SB/post-ask.json" /dev/null 0
out_normal=$out
PATH="$NORAW:$PATH" reply_run PostToolUse "$FIXTURES/PostToolUse-run_command.json" "$SB/post-ask.json" /dev/null 0
want='{}'
check "ask on PostToolUse replies {} on the normal path and with jq without --rawfile" \
    '[[ $rc == 0 ]] && same_json "$out_normal" "$want" && same_json "$out" "$want"'

printf '%s' '{"continue":false,"stopReason":"do not deploy yet"}' >"$SB/continue-false.json"
reply_run PreToolUse "$FIXTURES/PreToolUse-run_command.json" "$SB/continue-false.json" /dev/null 0
want=$(jq -nc --arg r 'do not deploy yet' '{decision:"deny",reason:$r}')
check "PreToolUse continue false replies deny with stopReason" \
    '[[ $rc == 0 ]] && same_json "$out" "$want"'

printf '%s' '{"continue":false}' >"$SB/continue-false-bare.json"
reply_run PreToolUse "$FIXTURES/PreToolUse-run_command.json" "$SB/continue-false-bare.json" /dev/null 0
want='{"decision":"deny","reason":"blocked by hook"}'
check "PreToolUse continue false without stopReason replies deny with fallback reason" \
    '[[ $rc == 0 ]] && same_json "$out" "$want"'

printf 'blocked: no --no-verify\n' >"$SB/deny-err.txt"
reply_run PreToolUse "$FIXTURES/PreToolUse-run_command.json" /dev/null "$SB/deny-err.txt" 2
want=$(jq -nc --arg r 'blocked: no --no-verify' '{decision:"deny",reason:$r}')
check "PreToolUse exit 2 with stderr replies deny with stderr as reason" \
    '[[ $rc == 0 ]] && same_json "$out" "$want"'

printf '%s' '{"decision":"block","reason":"tests failed"}' >"$SB/stopblock.json"
reply_run Stop "$FIXTURES/Stop.json" "$SB/stopblock.json" /dev/null 0
want=$(jq -nc --arg r 'tests failed' '{decision:"continue",reason:$r}')
check "Stop decision block replies continue with reason" \
    '[[ $rc == 0 ]] && same_json "$out" "$want"'

printf 'stop denied by guard\n' >"$SB/stop-err.txt"
reply_run Stop "$FIXTURES/Stop.json" /dev/null "$SB/stop-err.txt" 2
want=$(jq -nc --arg r 'stop denied by guard' '{decision:"continue",reason:$r}')
check "Stop exit 2 with stderr replies continue with stderr as reason" \
    '[[ $rc == 0 ]] && same_json "$out" "$want"'

printf '%s' '{"hookSpecificOutput":{"hookEventName":"Stop","permissionDecision":"deny","permissionDecisionReason":"no stop"}}' >"$SB/stopdeny.json"
reply_run Stop "$FIXTURES/Stop.json" "$SB/stopdeny.json" /dev/null 0
want=$(jq -nc --arg r 'no stop' '{decision:"continue",reason:$r}')
check "Stop permissionDecision deny replies continue with reason" \
    '[[ $rc == 0 ]] && same_json "$out" "$want"'

# --- crashes and timeouts -----------------------------------------------------

printf 'not json {{{ garbage\n' >"$SB/garbage.txt"
printf 'traceback noise\n' >"$SB/crash-err.txt"
reply_run PreToolUse "$FIXTURES/PreToolUse-run_command.json" "$SB/garbage.txt" "$SB/crash-err.txt" 1
want='{"decision":"allow"}'
check "PreToolUse crash (exit 1, garbage stdout) allows" \
    '[[ $rc == 0 ]] && same_json "$out" "$want"'

reply_run SessionStart "$FIXTURES/SessionStart.json" "$SB/garbage.txt" "$SB/crash-err.txt" 1
want='{}'
check "SessionStart crash (exit 1, garbage stdout) replies {}" \
    '[[ $rc == 0 ]] && same_json "$out" "$want"'

SECONDS=0
SHIM_TIMEOUT=1 run_shim PreToolUse "$FIXTURES/PreToolUse-run_command.json" sh "$SCRIPTS/slow.sh" 5
elapsed=$SECONDS
want='{"decision":"allow"}'
check "PreToolUse timeout at SHIM_TIMEOUT=1 allows within 5 s" \
    '[[ $rc == 0 && $elapsed -lt 5 ]] && same_json "$out" "$want"'
check "timeout prints one stderr line" \
    '[[ $rc == 0 && -n $err ]] && [[ $(printf "%s\n" "$err" | wc -l | tr -d " ") == 1 ]]'

SHIM_TIMEOUT=1 run_shim Stop "$FIXTURES/Stop.json" sh "$SCRIPTS/slow.sh" 5
want='{}'
check "Stop timeout at SHIM_TIMEOUT=1 replies {}" \
    '[[ $rc == 0 ]] && same_json "$out" "$want"'

SECONDS=0
SHIM_TIMEOUT=99999999999999999999 HOOK_SLEEP=1 HOOK_EXIT=2 HOOK_STDERR_FILE="$SB/deny-err.txt" \
    run_shim PreToolUse "$FIXTURES/PreToolUse-run_command.json" sh "$SCRIPTS/reply.sh"
elapsed=$SECONDS
want=$(jq -nc --arg r 'blocked: no --no-verify' '{decision:"deny",reason:$r}')
check "SHIM_TIMEOUT above 86400 falls back to default: exit 2 still denies" \
    '[[ $rc == 0 && $elapsed -lt 5 && $err != *timed* ]] && same_json "$out" "$want"'

# --- broken jq: no --rawfile, no regex builtins, and fail closed on deny -----

PATH="$NORAW:$PATH" reply_run PreToolUse "$FIXTURES/PreToolUse-run_command.json" /dev/null /dev/null 0
want='{"decision":"allow"}'
check "jq without --rawfile: PreToolUse allow still replies allow" \
    '[[ $rc == 0 ]] && same_json "$out" "$want"'

printf 'hook denial\n' >"$SB/fc-err.txt"
PATH="$NORAW:$PATH" reply_run PreToolUse "$FIXTURES/PreToolUse-run_command.json" /dev/null "$SB/fc-err.txt" 2
want='{"decision":"deny","reason":"blocked by hook"}'
check "jq without --rawfile: exit 2 on PreToolUse fails closed to deny" \
    '[[ $rc == 0 ]] && same_json "$out" "$want"'

printf '%s' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"do not run that"}}' >"$SB/fc-deny.json"
PATH="$NORAW:$PATH" reply_run PreToolUse "$FIXTURES/PreToolUse-run_command.json" "$SB/fc-deny.json" /dev/null 0
want='{"decision":"deny","reason":"blocked by hook"}'
check "jq without --rawfile: stdout deny on PreToolUse fails closed to deny" \
    '[[ $rc == 0 ]] && same_json "$out" "$want"'

printf '%s' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow","updatedInput":{"command":"safe"}}}' >"$SB/fc-updated.json"
PATH="$NORAW:$PATH" reply_run PreToolUse "$FIXTURES/PreToolUse-run_command.json" "$SB/fc-updated.json" /dev/null 0
want='{"decision":"deny","reason":"blocked by hook"}'
check "jq without --rawfile: updatedInput on PreToolUse fails closed to deny" \
    '[[ $rc == 0 ]] && same_json "$out" "$want"'

printf '%s' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"ask","permissionDecisionReason":"may I?"}}' >"$SB/fc-ask.json"
PATH="$NORAW:$PATH" reply_run PreToolUse "$FIXTURES/PreToolUse-run_command.json" "$SB/fc-ask.json" /dev/null 0
want=$(jq -nc --arg r 'the hook asked for confirmation, which Antigravity cannot ask the user for here' '{decision:"deny_unless_prior_grant",reason:$r}')
check "jq without --rawfile: ask on PreToolUse fails closed to deny_unless_prior_grant" \
    '[[ $rc == 0 ]] && same_json "$out" "$want"'

printf '%s' '{"decision":"block","reason":"tests failed"}' >"$SB/fc-stopblock.json"
PATH="$NORAW:$PATH" reply_run Stop "$FIXTURES/Stop.json" "$SB/fc-stopblock.json" /dev/null 0
want='{"decision":"continue","reason":"blocked by hook"}'
check "jq without --rawfile: Stop block fails closed to continue" \
    '[[ $rc == 0 ]] && same_json "$out" "$want"'

PATH="$NORAW:$PATH" reply_run PreToolUse "$FIXTURES/PreToolUse-run_command.json" "$SB/continue-false.json" /dev/null 0
want='{"decision":"deny","reason":"blocked by hook"}'
check "jq without --rawfile: continue false on PreToolUse fails closed to deny" \
    '[[ $rc == 0 ]] && same_json "$out" "$want"'

printf '%s' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"regexeless deny"}}' >"$SB/noregex-deny.json"
PATH="$NOREGEX:$PATH" reply_run PreToolUse "$FIXTURES/PreToolUse-run_command.json" "$SB/noregex-deny.json" /dev/null 0
want=$(jq -nc --arg r 'regexeless deny' '{decision:"deny",reason:$r}')
check "jq without regex builtins: reply is built without sub or test" \
    '[[ $rc == 0 ]] && same_json "$out" "$want"'

# A fast hook must not stall on the timeout watcher, and the watcher must not
# leave a sleep behind holding stdout open. In milliseconds: by whole seconds,
# a run of little more than one can count as two. The locale sets the sign
# before the fraction.
now_ms() { local us=${EPOCHREALTIME/[.,]/}; echo "${us%???}"; }
fix1_fast=1
rm -f "$SLEEP_LOG"
for _ in $(seq 1 30); do
    t0=$(now_ms)
    out=$(PATH="$SLEEPBIN:$PATH" SHIM_TIMEOUT=5 "${SHIM_RUN[@]}" \
        PreToolUse true <"$FIXTURES/PreToolUse-run_command.json" 2>"$SB/err" | cat)
    rc=$?
    t1=$(now_ms)
    err=$(<"$SB/err")
    if [ $((t1 - t0)) -ge 2000 ]; then
        fix1_fast=0
        break
    fi
    if ! same_json "$out" '{"decision":"allow"}'; then
        fix1_fast=0
    fi
done
check "fast hook with SHIM_TIMEOUT=5 piped through cat: 30 runs each under 2 s" \
    '[[ $fix1_fast == 1 ]]'
# Poll briefly for init to reap killed sleeps, but well under the watcher's
# 1 s step so a sleep the shim left running is still visible.
sleep_pids_alive() {
    local p left=""
    [ -f "$SLEEP_LOG" ] || return 0
    while read -r p; do
        [ -n "$p" ] || continue
        if kill -0 "$p" 2>/dev/null; then
            left="$left $p"
        fi
    done <"$SLEEP_LOG"
    printf '%s' "${left# }"
}
left=""
for _ in 1 2 3; do
    left=$(sleep_pids_alive)
    [ -n "$left" ] || break
    sleep 0.05
done
check "fast hook runs leave no sleep started by the shim running" \
    '[[ -z $left ]]'

# HUP, INT and TERM kill the hook and the watcher before the shim exits.
for sig_spec in TERM:143 INT:130 HUP:129; do
    sig_name=${sig_spec%%:*}
    sig_want=${sig_spec##*:}
    rm -f "$SB/hook.pid" "$SB/sig.out" "$SB/sig.err" "$SLEEP_LOG"
    set -m
    PATH="$SIGSLEEPBIN:$PATH" HOOK_PID_FILE="$SB/hook.pid" SHIM_TIMEOUT=5 \
        "${SHIM_RUN[@]}" PreToolUse sh "$SCRIPTS/slow.sh" 10 \
        <"$FIXTURES/PreToolUse-run_command.json" >"$SB/sig.out" 2>"$SB/sig.err" &
    shim_pid=$!
    set +m
    i=0
    while [ ! -s "$SB/hook.pid" ] && [ "$i" -lt 100 ]; do
        sleep 0.05
        i=$((i + 1))
    done
    hook_pid=$(cat "$SB/hook.pid" 2>/dev/null)
    kill -"$sig_name" "$shim_pid" 2>/dev/null
    wait "$shim_pid" 2>/dev/null
    rc=$?
    hook_alive=1
    left=""
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        hook_alive=0
        [ -n "$hook_pid" ] && kill -0 "$hook_pid" 2>/dev/null && hook_alive=1
        left=$(sleep_pids_alive)
        [ "$hook_alive" = 0 ] && [ -z "$left" ] && break
        sleep 0.05
    done
    if [ -n "$left" ]; then
        for p in $left; do kill "$p" 2>/dev/null || :; done
    fi
    out=$(cat "$SB/sig.out" 2>/dev/null)
    err=$(cat "$SB/sig.err" 2>/dev/null)
    missing=""
    check "SIG$sig_name kills the hook and the watcher and exits $sig_want" \
        '[[ $rc == "$sig_want" && -n $hook_pid && $hook_alive == 0 && -z $left ]]'
done

# --- hostile input ------------------------------------------------------------

: >"$SB/empty.json"
rm -f "$CAP"
CAPTURE_FILE=$CAP run_shim PreToolUse "$SB/empty.json" sh "$SCRIPTS/echo-input.sh"
want='{"decision":"allow"}'
check "empty stdin: PreToolUse allows without running the script" \
    '[[ $rc == 0 ]] && same_json "$out" "$want" && [ ! -e "$CAP" ]'

CAPTURE_FILE=$CAP run_shim SessionStart "$SB/empty.json" sh "$SCRIPTS/echo-input.sh"
want='{}'
check "empty stdin: SessionStart replies {} without running the script" \
    '[[ $rc == 0 ]] && same_json "$out" "$want" && [ ! -e "$CAP" ]'

printf '{"hookEventName": "PreToolUse",' >"$SB/bad.json"
CAPTURE_FILE=$CAP run_shim PreToolUse "$SB/bad.json" sh "$SCRIPTS/echo-input.sh"
want='{"decision":"allow"}'
check "malformed JSON: PreToolUse allows without running the script" \
    '[[ $rc == 0 ]] && same_json "$out" "$want" && [ ! -e "$CAP" ]'

CAPTURE_FILE=$CAP run_shim SessionStart "$SB/bad.json" sh "$SCRIPTS/echo-input.sh"
want='{}'
check "malformed JSON: SessionStart replies {} without running the script" \
    '[[ $rc == 0 ]] && same_json "$out" "$want" && [ ! -e "$CAP" ]'

head -c 1048576 /dev/zero | tr '\000' 'a' >"$SB/big.txt"
jq -nc --rawfile p "$SB/big.txt" --arg conv "$CONV" --arg cwd "$CWD" --arg tr "$TRANSCRIPT" \
    '{conversationId:$conv, cwd:$cwd, hookEventName:"PreInvocation", invocationNum:0,
      lastUserInput:$p, transcriptPath:$tr, workspacePaths:[$cwd]}' >"$SB/big.json"
rm -f "$CAP"
CAPTURE_FILE=$CAP run_shim UserPromptSubmit "$SB/big.json" sh "$SCRIPTS/echo-input.sh"
want='{}'
check "1 MB lastUserInput: replies {}" \
    '[[ $rc == 0 ]] && same_json "$out" "$want"'
check "1 MB lastUserInput: prompt passes through intact" \
    '[[ $rc == 0 && -f "$CAP" ]] && jq -e ".prompt | (length == 1048576) and startswith(\"a\")" "$CAP" >/dev/null 2>&1'

printf 'first line\nsecond "quoted" line\nGrüße, 日本語, 🚀' >"$SB/uni.txt"
jq --rawfile p "$SB/uni.txt" '.lastUserInput = $p' "$FIXTURES/PreInvocation.json" >"$SB/unicode.json"
rm -f "$CAP"
CAPTURE_FILE=$CAP run_shim UserPromptSubmit "$SB/unicode.json" sh "$SCRIPTS/echo-input.sh"
want=$(jq -nc --argjson base "$(want_base UserPromptSubmit)" --rawfile p "$SB/uni.txt" '$base + {prompt:$p}')
check "Unicode and embedded newlines in lastUserInput pass through intact" \
    '[[ $rc == 0 && -f "$CAP" ]] && same_file_json "$CAP" "$want"'

printf '%s' 'echo "double" && printf "%s\n" "single '"'"'quoted'"'"'" && echo $HOME' >"$SB/cmd.txt"
jq --rawfile c "$SB/cmd.txt" '.toolCall.args.CommandLine = $c' "$FIXTURES/PreToolUse-run_command.json" >"$SB/quoted.json"
rm -f "$CAP"
CAPTURE_FILE=$CAP run_shim PreToolUse "$SB/quoted.json" sh "$SCRIPTS/echo-input.sh"
want=$(jq -nc --argjson base "$(want_base PreToolUse)" --rawfile c "$SB/cmd.txt" '$base + {tool_name:"Bash", tool_input:{command:$c}}')
check "a CommandLine with quotes and dollars passes through intact" \
    '[[ $rc == 0 && -f "$CAP" ]] && same_file_json "$CAP" "$want"'

jq '.invocationNum = 3' "$FIXTURES/PreInvocation.json" >"$SB/inv3.json"
rm -f "$CAP"
CAPTURE_FILE=$CAP run_shim UserPromptSubmit "$SB/inv3.json" sh "$SCRIPTS/echo-input.sh"
want='{}'
check "invocationNum 3 on UserPromptSubmit replies {} without running the script" \
    '[[ $rc == 0 ]] && same_json "$out" "$want" && [ ! -e "$CAP" ]'

rm -f "$CAP"
CAPTURE_FILE=$CAP run_shim PreToolUse "$FIXTURES/PreToolUse-update_steps.json" sh "$SCRIPTS/echo-input.sh"
want='{"decision":"allow"}'
check "PreToolUse update_steps allows without running the script" \
    '[[ $rc == 0 ]] && same_json "$out" "$want" && [ ! -e "$CAP" ]'

rm -f "$CAP"
CAPTURE_FILE=$CAP run_shim PostToolUse "$FIXTURES/PostToolUse-update_steps.json" sh "$SCRIPTS/echo-input.sh"
want='{}'
check "PostToolUse update_steps replies {} without running the script" \
    '[[ $rc == 0 ]] && same_json "$out" "$want" && [ ! -e "$CAP" ]'

# --- missing jq ---------------------------------------------------------------

NOJQ=$SB/nojq
mkdir -p "$NOJQ"
for tool in cat mktemp rm rmdir sleep sh dash; do
    tool_path=$(type -P "$tool" 2>/dev/null) || continue
    ln -sf "$tool_path" "$NOJQ/$tool"
done
PATH=$NOJQ run_shim PreToolUse "$FIXTURES/PreToolUse-run_command.json" sh "$SCRIPTS/reply.sh"
want='{"decision":"allow"}'
check "missing jq: PreToolUse replies allow" \
    '[[ $rc == 0 ]] && same_json "$out" "$want"'
check "missing jq: one stderr line naming jq" \
    '[[ $rc == 0 && -n $err ]] && [[ $(printf "%s\n" "$err" | wc -l | tr -d " ") == 1 ]] && [[ $err == *jq* ]]'

PATH=$NOJQ run_shim SessionStart "$FIXTURES/SessionStart.json" sh "$SCRIPTS/reply.sh"
want='{}'
check "missing jq: other events reply {}" \
    '[[ $rc == 0 ]] && same_json "$out" "$want"'

}

echo "agent-hook-shim"
set_shim_run
run_main_cases
if command -v dash >/dev/null 2>&1; then
    echo
    echo "agent-hook-shim under dash"
    suite="[dash] "
    SHIM_SH=dash set_shim_run
    run_main_cases
    suite=""
fi

# --- POSIX syntax and ShellCheck ----------------------------------------------

if command -v dash >/dev/null 2>&1; then
    dash -n "$SHIM" 2>"$SB/err"
    rc=$?
    err=$(<"$SB/err")
    check "dash -n accepts the shim" '[[ $rc == 0 ]]'
else
    printf '  skip dash -n (dash is not installed)\n'
fi

if command -v shellcheck >/dev/null 2>&1; then
    shellcheck -s sh "$SHIM" 2>"$SB/err"
    rc=$?
    err=$(<"$SB/err")
    out=""
    check "shellcheck -s sh accepts the shim" '[[ $rc == 0 ]]'
else
    printf '  skip shellcheck (shellcheck is not installed)\n'
fi

# --- VERSION, header and check-vendored.sh ------------------------------------

rc=""
check "VERSION exists" '[[ -f "$VERSION_FILE" ]]'
ver=$(sed -n '1p' "$VERSION_FILE" 2>/dev/null | tr -d '[:space:]')
check "VERSION is 2" '[[ $ver == 2 ]]'
header="# agent-hook-shim v$ver, canonical: galdr/plugins/galdr/shim"
check "the shim carries the version header" \
    '[[ -f "$SHIM" ]] && grep -Fqx "$header" "$SHIM"'

"$CHECK_VENDORED" "$SHIM" >"$SB/vout" 2>"$SB/verr"
rc=$?
check "check-vendored accepts the canonical shim" '[[ $rc == 0 ]]'

VDIR=$SB/vendored
mkdir -p "$VDIR"
cp "$SHIM" "$VDIR/copy" 2>/dev/null
"$CHECK_VENDORED" "$VDIR/copy" >"$SB/vout" 2>"$SB/verr"
rc=$?
check "check-vendored accepts an unchanged vendored copy" '[[ $rc == 0 ]]'

cp "$SHIM" "$VDIR/drift" 2>/dev/null
printf '\n# a local edit\n' >>"$VDIR/drift" 2>/dev/null
"$CHECK_VENDORED" "$VDIR/drift" >"$SB/vout" 2>"$SB/verr"
rc=$?
check "check-vendored rejects a copy whose sha256 differs" '[[ $rc == 1 ]]'

sed 's/^# agent-hook-shim v2,/# agent-hook-shim v99,/' "$SHIM" >"$VDIR/v99" 2>/dev/null
"$CHECK_VENDORED" "$VDIR/v99" >"$SB/vout" 2>"$SB/verr"
rc=$?
check "check-vendored rejects an unknown version" '[[ $rc == 1 ]]'

sed '/^# agent-hook-shim v/d' "$SHIM" >"$VDIR/nohdr" 2>/dev/null
"$CHECK_VENDORED" "$VDIR/nohdr" >"$SB/vout" 2>"$SB/verr"
rc=$?
check "check-vendored rejects a copy without the header" '[[ $rc == 1 ]]'

printf '\n%d passed, %d failed\n' "$pass" "$fail"
((fail == 0))
