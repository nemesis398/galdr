#!/usr/bin/env bash
# Tests for statusline-link.sh, one directory up: the SessionStart hook that
# keeps ${XDG_STATE_HOME:-~/.local/state}/galdr/statusline.sh a symbolic link
# to statusline/statusline.sh of the running plugin version.
#
# Why a link: the install directory carries the version, so a statusLine
# that names it goes blank after an update. The setting names the link, and
# the hook renews the link at every session start. Its contract is no output,
# exit 0 always, a link that is missing, dangling or pointing elsewhere
# replaced, and a correct link left alone (same inode, same mtime).
#
# Each case runs the hook with env -i, a HOME whose name has a space, and a
# PATH of links to the tools it may use and nothing else, once per userland
# of lib/bsd-shims.sh. The fake plugin roots are versioned directories with a
# statusline/statusline.sh in each, as the plugin cache lays them out.
#
# Run:  bash statusline-link.test.sh          (exit 0 = all green)
# STATUSLINE_LINK_UNDER_TEST=<file> tests another copy, for mutation runs.
# The sandbox lives under ${TMPDIR:-/tmp} and is removed on exit.

# The checks are eval'd, so their $ expand at check time, and the variables
# they read look unused to shellcheck.
# shellcheck disable=SC2016,SC2034

set -uo pipefail

SELF=$(readlink -f "$0")
HOOK=${STATUSLINE_LINK_UNDER_TEST:-${SELF%/*/*}/statusline-link.sh}
HOOK=$(readlink -f "$HOOK")
[ -f "$HOOK" ] || { echo "missing $HOOK" >&2; exit 2; }
# shellcheck source=/dev/null
. "${SELF%/*}/lib/bsd-shims.sh"
bsd_each_userland "$SELF" "$@"

SB=$(mktemp -d "${TMPDIR:-/tmp}/statusline-link-test.XXXXXX")
# Resolved, as macOS keeps /tmp and /var/folders under /private.
SB=$(cd -P -- "$SB" && pwd -P)
cleanup() { chmod -R u+w "$SB" 2>/dev/null; rm -rf "$SB"; }
trap cleanup EXIT

pass=0 fail=0
ok()  { printf '  \e[32m✓\e[0m %s\n' "$1"; pass=$((pass + 1)); }
bad() { printf '  \e[31m✗\e[0m %s\n%s\n' "$1" "$2"; fail=$((fail + 1)); }

# --- the sandbox -----------------------------------------------------------

SYS=$SB/sys
mkdir -p "$SYS"
for t in bash ln mv mkdir rm readlink; do
    p=$(type -P "$t") || { echo "the tests need $t, which is not installed" >&2; exit 2; }
    ln -s "$p" "$SYS/$t"
done
bsd_apply "$SYS" || exit 2

H="$SB/my home"
STATE=$SB/state
LINK=$STATE/galdr/statusline.sh
CACHE="$SB/cache/galdr/galdr"
# plugin <version>: a fake install directory of that version; prints its path.
plugin() {
    mkdir -p "$CACHE/$1/statusline"
    printf '#!/usr/bin/env bash\necho %s\n' "$1" >"$CACHE/$1/statusline/statusline.sh"
    printf '%s\n' "$CACHE/$1"
}
OLD=$(plugin 0.5.0)
NEW=$(plugin 0.6.0)

reset() { chmod -R u+w "$STATE" "$H" 2>/dev/null; rm -rf "$STATE" "$H"; mkdir -p "$H"; }

# run [ENV=VAL ...]: the hook with the usual sandbox, the plugin root $NEW,
# from the sandbox as working directory. Sets $out, $err and $rc.
run() {
    out=$(cd "$SB" && env -i HOME="$H" PATH="$SYS" XDG_STATE_HOME="$STATE" \
        CLAUDE_PLUGIN_ROOT="$NEW" "$@" bash "$HOOK" </dev/null 2>"$SB/err")
    rc=$?
    err=$(<"$SB/err")
}
check() { if eval "$2"; then ok "$1"; else bad "$1" "    rc: $rc
    out: $out
    err: $err
    link: $(readlink "$LINK" 2>/dev/null || echo none)"; fi; }
silent() { [[ $rc == 0 && -z $out && -z $err ]]; }
# points <link> <plugin root>: <link> is a link to that root's status line.
points() { [[ -L $1 && $(readlink "$1") == "$2/statusline/statusline.sh" ]]; }
# stamp <path>: the inode and mtime of <path> itself, not of its target.
stamp() { ls -ldi --time-style=+%s -- "$1" 2>/dev/null || ls -ldiT -- "$1"; }

echo "statusline-link"

# --- creates-link ------------------------------------------------------------

reset
run
check "creates-link: no state directory yet: silent, exit 0" 'silent'
check "creates-link: the link points at the running version's status line" 'points "$LINK" "$NEW"'
check "creates-link: the link runs that status line" '[[ $(bash "$LINK") == 0.6.0 ]]'

# --- renews-after-version-change ----------------------------------------------

reset
mkdir -p "$STATE/galdr"
ln -s "$OLD/statusline/statusline.sh" "$LINK"
run
check "renews-after-version-change: a link to 0.5.0 now points at 0.6.0" 'silent && points "$LINK" "$NEW"'
check "renews-after-version-change: no temporary link is left behind" \
    '[[ $(ls -A "$STATE/galdr") == statusline.sh ]]'

# --- renews-dangling -----------------------------------------------------------

reset
mkdir -p "$STATE/galdr"
ln -s "$CACHE/0.4.0/statusline/statusline.sh" "$LINK"
run
check "renews-dangling: a link to a removed version is renewed" 'silent && points "$LINK" "$NEW"'

reset
mkdir -p "$STATE/galdr" "$SB/somedir"
ln -s "$SB/somedir" "$LINK"
run
check "renews-dangling: a link to a directory is replaced, not moved into" \
    'silent && points "$LINK" "$NEW" && [[ -z $(ls -A "$SB/somedir") ]]'
rm -rf "$SB/somedir"

reset
mkdir -p "$STATE/galdr"
echo stale >"$LINK"
run
check "a plain file in the link's place is replaced by the link" 'silent && points "$LINK" "$NEW"'

# --- keeps-correct-link ----------------------------------------------------------

reset
run
touch -h -t 200001010000 "$LINK"
before=$(stamp "$LINK")
run
check "keeps-correct-link: a correct link keeps its inode and mtime" \
    'silent && points "$LINK" "$NEW" && [[ $(stamp "$LINK") == "$before" ]]'

# --- state-dir-unwritable ----------------------------------------------------------

reset
: >"$SB/notadir"
run XDG_STATE_HOME="$SB/notadir"
check "state-dir-unwritable: the state home is a file: exit 0, nothing printed" 'silent'
rm -f "$SB/notadir"

reset
mkdir -p "$STATE"
chmod 500 "$STATE"
run
check "state-dir-unwritable: a read-only state home: exit 0, nothing printed" 'silent'
chmod 700 "$STATE"

reset
mkdir -p "$STATE/galdr"
ln -s "$OLD/statusline/statusline.sh" "$LINK"
chmod 500 "$STATE/galdr"
run
check "state-dir-unwritable: a stale link in a read-only directory: exit 0, nothing printed" 'silent'
chmod 700 "$STATE/galdr"

reset
run HOME= XDG_STATE_HOME=
check "no HOME and no XDG_STATE_HOME: exit 0, nothing printed, nothing made" \
    'silent && [[ ! -e $SB/.local ]]'

reset
run CLAUDE_PLUGIN_ROOT="$SB/nowhere"
check "a plugin root without a status line: no link is made" 'silent && [[ ! -L $LINK ]]'

# --- xdg-state-relative --------------------------------------------------------------

reset
run XDG_STATE_HOME=rel/state
check "xdg-state-relative: a relative XDG_STATE_HOME counts as unset" \
    'silent && points "$H/.local/state/galdr/statusline.sh" "$NEW"'
check "xdg-state-relative: nothing is made under the working directory" '[[ ! -e $SB/rel ]]'
reset
run XDG_STATE_HOME=
check "an empty XDG_STATE_HOME falls back to ~/.local/state" \
    'silent && points "$H/.local/state/galdr/statusline.sh" "$NEW"'

# --- plugin-root-space -----------------------------------------------------------------

# The hook runs from a copy of the plugin under a directory whose name has a
# space, invoked the way hooks.json writes it.
PLUGIN=${SELF%/*/*/*}
SPACE="$SB/a b/galdr"
mkdir -p "$SB/a b" && cp -r -- "$PLUGIN" "$SPACE"
cp -- "$HOOK" "$SPACE/hooks/statusline-link.sh"
entries=$(jq -c '[.hooks.SessionStart[]?.hooks[]? | select(.command? // "" | contains("/hooks/statusline-link.sh"))]' \
    "$SPACE/hooks/hooks.json" 2>/dev/null)
want='[{"type":"command","command":"bash \"${CLAUDE_PLUGIN_ROOT}/hooks/statusline-link.sh\"","timeout":5}]'
check "plugin-root-space: hooks.json has one SessionStart entry, timeout 5" '[[ $entries == "$want" ]]'
cmd=$(jq -r '.[0].command // empty' <<<"$entries")
reset
out=$(cd "$SB" && env -i HOME="$H" PATH="$SYS" XDG_STATE_HOME="$STATE" CLAUDE_PLUGIN_ROOT="$SPACE" \
    bash -c "${cmd:-false}" </dev/null 2>"$SB/err")
rc=$? err=$(<"$SB/err")
check "plugin-root-space: run as hooks.json writes it, the link names the spaced root" \
    'silent && points "$LINK" "$SPACE"'

reset
out=$(cd "$SB" && env -i HOME="$H" PATH="$SYS" XDG_STATE_HOME="$STATE" \
    bash "$SPACE/hooks/statusline-link.sh" </dev/null 2>"$SB/err")
rc=$? err=$(<"$SB/err")
check "without CLAUDE_PLUGIN_ROOT, the root is the hook's own plugin" 'silent && points "$LINK" "$SPACE"'

# macOS's /bin/bash 3.2 runs the hook when no newer bash comes first in PATH.
mkdir -p "$SB/bash3" && bash3_stub "$SB/bash3"
reset
out=$(cd "$SB" && env -i HOME="$H" PATH="$SB/bash3:$SYS" XDG_STATE_HOME="$STATE" CLAUDE_PLUGIN_ROOT="$SPACE" \
    "$BASH" -c "${cmd:-false}" </dev/null 2>"$SB/err")
rc=$? err=$(<"$SB/err")
check "bash3: under bash 3.2 it still makes the link" 'silent && points "$LINK" "$SPACE"'

printf '\n%d passed, %d failed\n' "$pass" "$fail"
((fail == 0))
