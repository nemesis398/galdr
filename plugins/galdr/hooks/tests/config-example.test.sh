#!/usr/bin/env bash
# Tests for config.example.json at the plugin root: the shape of the galdr
# config that the README documents and that /galdr:setup reads for its
# questions.
#
# Three promises. Every key path of the example has a row in the README's key
# table: a row starting | `K` | whose K is the path or a prefix K. of it
# (objects are descended, lists and scalars are leaves). The retired
# statusline.quietHosts is not in it. And each script that reads the config
# takes the example as it is and exits 0: web-route.sh with SEARXNG_URL
# unset (its probe goes to a curl stub, so nothing leaves the machine),
# session-preflight.sh, and statusline.sh fed the sample payload beside its
# own test.
#
# Run:  bash config-example.test.sh          (exit 0 = all green)
# The sandbox lives under ${TMPDIR:-/tmp} and is removed on exit.

# The checks are eval'd, so their $ expand at check time, and the variables
# they read look unused to shellcheck.
# shellcheck disable=SC2016,SC2034

set -uo pipefail

SELF=$(readlink -f "$0")
PLUGIN=${SELF%/*/*/*}
EXAMPLE=$PLUGIN/config.example.json
README=$PLUGIN/README.md
type -P jq >/dev/null || { echo "the tests need jq" >&2; exit 2; }

SB=$(mktemp -d "${TMPDIR:-/tmp}/config-example-test.XXXXXX")
SB=$(cd -P -- "$SB" && pwd -P)
trap 'rm -rf "$SB"' EXIT

pass=0 fail=0
ok()  { printf '  \e[32m✓\e[0m %s\n' "$1"; pass=$((pass + 1)); }
bad() { printf '  \e[31m✗\e[0m %s\n%s\n' "$1" "$2"; fail=$((fail + 1)); }
rc="" out="" err="" missing=""
check() { if eval "$2"; then ok "$1"; else bad "$1" "    rc: $rc
    out: $out
    err: $err
    missing: $missing"; fi; }

echo "config-example"

check "the example exists and is a JSON object" '[[ -f $EXAMPLE ]] && jq -e "type == \"object\"" "$EXAMPLE" >/dev/null 2>&1'

# --- every key path has a README row ------------------------------------------

paths=$(jq -r '
    def walk_paths($p): if type == "object" and length > 0
        then to_entries[] | .key as $k | .value | walk_paths($p + [$k])
        else $p | join(".") end;
    walk_paths([])' "$EXAMPLE" 2>/dev/null)
rows=$(sed -n 's/^| `\([^`]*\)` |.*/\1/p' "$README")
missing=""
while IFS= read -r p; do
    [[ -n $p ]] || continue
    found=""
    while IFS= read -r k; do
        [[ -n $k ]] || continue
        if [[ $p == "$k" || $p == "$k".* ]]; then found=1; break; fi
    done <<<"$rows"
    [[ -n $found ]] || missing+="$p "
done <<<"$paths"
check "the example has key paths at all" '[[ -n $paths ]]'
check "every key path of the example has a row in the README's key table" '[[ -z $missing ]]'
missing=""
check "the example has no statusline.quietHosts" \
    '[[ $(jq -r "(.statusline // {}) | has(\"quietHosts\")" "$EXAMPLE" 2>/dev/null) == false ]]'

# --- each reader takes the example -----------------------------------------------

SYS=$SB/sys
mkdir -p "$SYS" "$SB/home" "$SB/state"
for t in bash env jq mkdir mv rm find date df cat sed sort wc head tr; do
    p=$(type -P "$t") && ln -s "$p" "$SYS/$t"
done
{ printf '#!%s\n' "$BASH"; cat <<'EOF'
printf '%s\n' "$*" >>"$CURL_LOG"
printf '000'
exit 7
EOF
} >"$SYS/curl"
printf '#!%s\nexit 0\n' "$BASH" >"$SYS/searx"
chmod +x "$SYS/curl" "$SYS/searx"
url=$(jq -r '.web.searxngUrl // empty' "$EXAMPLE" 2>/dev/null)

# reader <script> [stdin file]: the script with the example as its config.
reader() {
    out=$(env -i HOME="$SB/home" PATH="$SYS" XDG_STATE_HOME="$SB/state" TZ=UTC \
        GALDR_CONFIG="$EXAMPLE" CURL_LOG="$SB/curl.log" bash "$1" <"${2:-/dev/null}" 2>"$SB/err")
    rc=$?
    err=$(<"$SB/err")
}

: >"$SB/curl.log"
search='{"hook_event_name":"PreToolUse","tool_name":"WebSearch","tool_input":{"query":"q"}}'
printf '%s' "$search" >"$SB/search.json"
reader "$PLUGIN/hooks/web-route.sh" "$SB/search.json"
check "web-route.sh with SEARXNG_URL unset takes the example: exit 0" '[[ $rc == 0 && -z $err && -z $out ]]'
check "web-route.sh probed the example's web.searxngUrl" '[[ -n $url && $(<"$SB/curl.log") == *"$url/healthz"* ]]'

reader "$PLUGIN/hooks/session-preflight.sh"
check "session-preflight.sh takes the example: exit 0" \
    '[[ $rc == 0 && -z $err ]] && { [[ -z $out ]] || jq -e . >/dev/null <<<"$out"; }'

reader "$PLUGIN/statusline/statusline.sh" "$PLUGIN/statusline/tests/payload-2.1.330.json"
check "statusline.sh fed a sample takes the example: exit 0 and a line" '[[ $rc == 0 && -z $err && -n $out ]]'

printf '\n%d passed, %d failed\n' "$pass" "$fail"
((fail == 0))
