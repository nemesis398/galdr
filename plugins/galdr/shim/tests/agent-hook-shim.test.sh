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

SB=$(mktemp -d "${TMPDIR:-/tmp}/agent-hook-shim-test.XXXXXX")
SB=$(cd -P -- "$SB" && pwd -P)
trap 'rm -rf "$SB"' EXIT
: >"$SB/err"

pass=0 fail=0
ok()  { printf '  \e[32m✓\e[0m %s\n' "$1"; pass=$((pass + 1)); }
bad() { printf '  \e[31m✗\e[0m %s\n%s\n' "$1" "$2"; fail=$((fail + 1)); }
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
        out=$(cd "$cd_dir" && PLUGIN_ROOT="${PLUGIN_ROOT-}" "$SHIM" "$event" "$@" <"$input" 2>"$SB/err")
    else
        out=$(PLUGIN_ROOT="${PLUGIN_ROOT-}" "$SHIM" "$event" "$@" <"$input" 2>"$SB/err")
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

echo "agent-hook-shim"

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
want=$(want_base Stop)
check "fixture Stop builds the Claude input" \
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
check "environment: CLAUDE_PROJECT_DIR falls back to cwd without workspacePaths" \
    '[[ $rc == 0 && -f "$ENV_FILE" ]] &&
     [[ $(sed -n "s/^CLAUDE_PROJECT_DIR=//p" "$ENV_FILE") == /home/user/project ]]'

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
want='{"decision":"ask"}'
check "PreToolUse permissionDecision ask replies ask" \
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
PATH=$NOJQ run_shim PreToolUse "$FIXTURES/PreToolUse-run_command.json" sh "$SCRIPTS/reply.sh"
want='{"decision":"allow"}'
check "missing jq: PreToolUse replies allow" \
    '[[ $rc == 0 ]] && same_json "$out" "$want"'
check "missing jq: one stderr line" \
    '[[ $rc == 0 && -n $err ]] && [[ $(printf "%s\n" "$err" | wc -l | tr -d " ") == 1 ]]'

PATH=$NOJQ run_shim SessionStart "$FIXTURES/SessionStart.json" sh "$SCRIPTS/reply.sh"
want='{}'
check "missing jq: other events reply {}" \
    '[[ $rc == 0 ]] && same_json "$out" "$want"'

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
check "VERSION is 1" '[[ $ver == 1 ]]'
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

sed 's/^# agent-hook-shim v1,/# agent-hook-shim v2,/' "$SHIM" >"$VDIR/v2" 2>/dev/null
"$CHECK_VENDORED" "$VDIR/v2" >"$SB/vout" 2>"$SB/verr"
rc=$?
check "check-vendored rejects an unknown version" '[[ $rc == 1 ]]'

sed '/^# agent-hook-shim v/d' "$SHIM" >"$VDIR/nohdr" 2>/dev/null
"$CHECK_VENDORED" "$VDIR/nohdr" >"$SB/vout" 2>"$SB/verr"
rc=$?
check "check-vendored rejects a copy without the header" '[[ $rc == 1 ]]'

printf '\n%d passed, %d failed\n' "$pass" "$fail"
((fail == 0))
