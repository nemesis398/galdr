#!/usr/bin/env bash
# Tests for setup.sh, one directory up: the script behind /galdr:setup that
# surveys a machine and writes the leaves' config files, the statusLine in
# settings.json and the Plane MCP server.
#
# Every case gets a fresh fake HOME under the sandbox with the plugins file
# of fixtures/installed_plugins.json and a fake plugin cache whose leaves
# carry the examples of fixtures/examples/. The script runs with a PATH of
# links to the tools it may use, plus a fake `claude` (fixtures/claude) that
# appends its arguments to a log, so a missing jq or claude is simulated by
# leaving it out, and nothing outside the sandbox is read or written.
#
# The script runs as "${SETUP_BASH:-bash}" setup.sh, so CI can run it under
# macOS's /bin/bash 3.2 while this harness runs under any newer Bash. Every
# case runs once per userland of ../../hooks/tests/lib/bsd-shims.sh.
#
# Run:  bash setup.test.sh          (exit 0 = all green)
# SETUP_UNDER_TEST=<file> tests another copy, for mutation runs.
# The sandbox lives under ${TMPDIR:-/tmp} and is removed on exit.

# The checks are eval'd, so their $ expand at check time, and the variables
# they read look unused to shellcheck.
# shellcheck disable=SC2016,SC2034

set -uo pipefail

SELF=$(readlink -f "$0")
SETUP=${SETUP_UNDER_TEST:-${SELF%/*/*}/setup.sh}
SETUP=$(readlink -f "$SETUP")
[ -f "$SETUP" ] || { echo "missing $SETUP" >&2; exit 2; }
FIX=${SELF%/*}/fixtures
# shellcheck source=/dev/null
. "${SELF%/*/*/*}/hooks/tests/lib/bsd-shims.sh"
bsd_each_userland "$SELF" "$@"

SB=$(mktemp -d "${TMPDIR:-/tmp}/setup-test.XXXXXX")
# Resolved, as macOS keeps /tmp and /var/folders under /private.
SB=$(cd -P -- "$SB" && pwd -P)
trap 'rm -rf "$SB"' EXIT

pass=0 fail=0
ok()  { printf '  \e[32m✓\e[0m %s\n' "$1"; pass=$((pass + 1)); }
bad() { printf '  \e[31m✗\e[0m %s\n%s\n' "$1" "$2"; fail=$((fail + 1)); }

# --- the sandbox -----------------------------------------------------------

SYS=$SB/sys NOJQ=$SB/nojq STUBS=$SB/stubs
mkdir -p "$SYS" "$NOJQ" "$STUBS"
for t in bash cat chmod cmp cp date env jq ln mkdir mktemp mv readlink rm; do
    p=$(type -P "$t") || { echo "the tests need $t, which is not installed" >&2; exit 2; }
    ln -s "$p" "$SYS/$t"
    [[ $t == jq ]] || ln -s "$p" "$NOJQ/$t"
done
bsd_apply "$SYS" "$NOJQ" || exit 2
# The stub starts with the bash that runs the tests: the Nix build sandbox
# has no /usr/bin/env.
{ printf '#!%s\n' "$BASH"; tail -n +2 "$FIX/claude"; } >"$STUBS/claude"
chmod +x "$STUBS/claude"

# fresh [home name]: a new case directory $C with HOME=$H (default name
# "home"), the plugins file and the plugin cache the fixture names.
fresh() {
    C=$SB/case
    rm -rf "$C"
    H=$C/${1:-home} CFG=$C/${1:-home}/.claude
    CACHE=$CFG/plugins/cache
    mkdir -p "$CFG/plugins" "$C/tmp"
    sed "s|@CACHE@|$CACHE|g" "$FIX/installed_plugins.json" >"$CFG/plugins/installed_plugins.json"
    local d
    for d in galdr/galdr/0.6.0:galdr galdr/conscience/0.1.0: galdr/handoff/0.1.0:handoff \
        galdr/handoff/0.2.0:handoff galdr/journal/0.4.0:journal \
        elsewhere/ai-memory/0.2.1:ai-memory galdr/ai-memory/0.2.1:ai-memory; do
        mkdir -p "$CACHE/${d%%:*}"
        [[ -n ${d#*:} ]] && cp "$FIX/examples/${d#*:}.json" "$CACHE/${d%%:*}/config.example.json"
        [[ -f $FIX/readmes/${d#*:}.md ]] && cp "$FIX/readmes/${d#*:}.md" "$CACHE/${d%%:*}/README.md"
    done
    mkdir -p "$CACHE/galdr/galdr/0.6.0/statusline"
    printf 'echo galdr-statusline\n' >"$CACHE/galdr/galdr/0.6.0/statusline/statusline.sh"
    LINK=$H/.local/state/galdr/statusline.sh
    TARGET=$CACHE/galdr/galdr/0.6.0/statusline/statusline.sh
    : >"$C/claude.log"
}

# run [ENV=VAL ...] -- ARGS: setup.sh ARGS in the sandbox. Sets $out, $err, $rc.
run() {
    local envs=()
    while [[ $1 != -- ]]; do envs+=("$1"); shift; done
    shift
    out=$(cd "$C" && env -i HOME="$H" PATH="$STUBS:$SYS" TMPDIR="$C/tmp" CLAUDE_LOG="$C/claude.log" \
        ${envs[@]+"${envs[@]}"} "${SETUP_BASH:-bash}" "$SETUP" "$@" 2>"$C/err")
    rc=$?
    err=$(<"$C/err")
}
j() { jq -r "$1" <<<"$out"; }
check() { if eval "$2"; then ok "$1"; else bad "$1" "    rc: $rc
    out: $out
    err: $err
    claude.log: $(cat "$C/claude.log" 2>/dev/null)"; fi; }
# begin: a backup directory for this run, in $B.
begin() { run "$@" -- begin; B=$(j .backup); }
answers() { printf '%s\n' "$1" >"$C/answers.json"; }
put() { mkdir -p "${1%/*}"; printf '%s\n' "$2" >"$1"; }
# shellcheck disable=SC2012 # the mode string is all it reads
mode() { ls -ld -- "$1" | cut -c1-10; }
lines() { if [[ -z $1 ]]; then echo 0; else printf '%s\n' "$1" | wc -l | tr -d ' '; fi; }
files() { find "$1" -type f | wc -l | tr -d ' '; }
same() { cmp -s -- "$1" "$2"; }
# jeq FILE JSON: FILE holds JSON equal to JSON.
jeq() { [[ $(jq -S . "$1" 2>/dev/null) == "$(jq -S . <<<"$2")" ]]; }
conf() { printf '%s/.config/%s/config.json' "$H" "$1"; }
SETTINGS() { printf '%s/settings.json' "$CFG"; }
want_line() { jq -nc --arg c "$1" '{type: "command", command: $c, padding: 0, refreshInterval: 60}'; }

echo "setup"

# --- usage and jq ----------------------------------------------------------

fresh
run -- ; r1=$rc
run -- frobnicate; r2=$rc
begin
answers '{}'
run -- config handoff "$C/answers.json"
check "usage: no command, an unknown one, or a write without --backup exit 2" '[[ $r1 == 2 && $r2 == 2 && $rc == 2 ]]'
run -- config nosuchleaf "$C/answers.json" --backup "$B"
check "usage: a leaf without values exits 2" '[[ $rc == 2 ]]'
run -- config handoff "$C/answers.json" --backup "$C/nonexistent"
check "usage: a backup directory that does not exist exits 1" '[[ $rc == 1 ]]'

fresh
run PATH="$NOJQ:$STUBS" -- survey
check "no-jq: exit 1, one line on stderr, nothing on stdout" '[[ $rc == 1 && -z $out && $(lines "$err") == 1 && $err == *jq* ]]'

# --- survey ----------------------------------------------------------------

fresh
run -- survey
check "survey-clean-home: exit 0, one JSON object, nothing on stderr" '[[ $rc == 0 && -z $err ]] && jq -e "type == \"object\"" >/dev/null <<<"$out"'
check "survey-clean-home: the user-scope galdr plugins with version and installPath" \
    '[[ $(j ".plugins | keys | join(\",\")") == conscience,galdr,handoff,journal && $(j .plugins.galdr.installPath) == "$CACHE/galdr/galdr/0.6.0" && $(j .plugins.handoff.version) == 0.2.0 ]]'
check "survey-clean-home: each leaf with values is missing at its default path" \
    '[[ $(j ".configs | keys | join(\",\")") == ai-memory,galdr,handoff,journal && $(j "[.configs[].state] | unique | join(\",\")") == missing && $(j .configs.handoff.path) == "$(conf handoff)" && $(j ".configs[\"ai-memory\"].path") == "$(conf ai-memory)" ]]'
check "survey-clean-home: example is the installed config.example.json, null when not installed" \
    '[[ $(j .configs.journal.example) == "$CACHE/galdr/journal/0.4.0/config.example.json" && $(j ".configs[\"ai-memory\"].example") == null ]]'
check "survey-clean-home: no prose config, no statusLine, no Plane server, claude on PATH" \
    '[[ $(j .prose.path) == "$(conf prose)" && $(j .prose.exists) == false && $(j .statusLine.command) == null && $(j .statusLine.owner) == none && $(j .statusLine.state) == missing && $(j .plane.handoffInstalled) == true && $(j .plane.server) == absent && $(j .claudeOnPath) == true ]]'
rm -f "$CFG/plugins/installed_plugins.json"
run PATH="$SYS" -- survey
check "survey-clean-home: no plugins file: no plugins, no examples, claude not on PATH" \
    '[[ $rc == 0 && $(j ".plugins | length") == 0 && $(j "[.configs[].example] | unique | join(\",\")") == "" && $(j .configs.galdr.example) == null && $(j .plane.handoffInstalled) == false && $(j .claudeOnPath) == false ]]'

fresh
put "$(conf galdr)" '{"web":{}}'
put "$(conf handoff)" 'not json {'
put "$(conf journal)" '[1, 2]'
put "$(conf prose)" '{}'
put "$(SETTINGS)" "{\"statusLine\":$(want_line "bash $LINK")}"
put "$H/.claude.json" '{"mcpServers":{"plane":{"type":"http","url":"https://plane.example.org/mcp"}}}'
run -- survey
check "survey-configured: ok, unparseable (also a non-object) and missing" \
    '[[ $rc == 0 && $(j .configs.galdr.state) == ok && $(j .configs.handoff.state) == unparseable && $(j .configs.journal.state) == unparseable && $(j ".configs[\"ai-memory\"].state") == missing ]]'
check "survey-configured: prose exists, the link statusLine is galdr's, the server is present" \
    '[[ $(j .prose.exists) == true && $(j .statusLine.command) == "bash $LINK" && $(j .statusLine.owner) == galdr && $(j .statusLine.state) == ok && $(j .plane.server) == present ]]'
mv "$CFG" "$C/cfgdir"
run CLAUDE_CONFIG_DIR="$C/cfgdir" -- survey
check "survey-configured: CLAUDE_CONFIG_DIR moves settings.json and the plugins file" \
    '[[ $rc == 0 && $(j .plugins.galdr.version) == 0.6.0 && $(j .statusLine.owner) == galdr ]]'

fresh
f=$CFG/plugins/installed_plugins.json
jq '.plugins["handoff@elsewhere"] = .plugins["handoff@galdr"] | del(.plugins["handoff@galdr"])' "$f" >"$f.new" && mv "$f.new" "$f"
run -- survey
check "survey-same-name-other-marketplace: handoff and ai-memory from elsewhere are not installed" \
    '[[ $rc == 0 && $(j ".plugins | has(\"handoff\") or has(\"ai-memory\")") == false && $(j .plane.handoffInstalled) == false && $(j .configs.handoff.example) == null ]]'

fresh
f=$CFG/plugins/installed_plugins.json
jq '.plugins["handoff@galdr"] |= map(select(.scope == "project"))' "$f" >"$f.new" && mv "$f.new" "$f"
run -- survey
check "survey-project-scope-only: project-scope handoff and ai-memory are not installed" \
    '[[ $rc == 0 && $(j ".plugins | has(\"handoff\") or has(\"ai-memory\")") == false && $(j .plane.handoffInstalled) == false ]]'

# --- config ----------------------------------------------------------------

fresh
begin
answers '{"user":{"name":"Alice"},"plane":{"mcpUrl":"https://plane.example.org/mcp"}}'
run -- config handoff "$C/answers.json" --backup "$B"
check "config-new: exit 0, path and changed true" '[[ $rc == 0 && $(j .path) == "$(conf handoff)" && $(j .changed) == true ]]'
check "config-new: the file holds the answers" 'jeq "$(conf handoff)" "$(<"$C/answers.json")"'
check "config-new: no file existed, so the backup stays empty" '[[ $(files "$B") == 0 ]]'
answers '{"vault":{"root":"~/notes"}}'
run -- config journal "$C/answers.json" --backup "$B"
check "config-new: a path value starting ~/ is expanded" '[[ $rc == 0 && $(jq -r .vault.root "$(conf journal)") == "$H/notes" ]]'

fresh
begin
put "$(conf handoff)" '{"user":{"name":"Alice"},"handoff":{"assignee":"a","workspaces":{"home":{"default":true}}},"extra":{"kept":1}}'
answers '{"user":{"name":"Bob"},"handoff":{"workspaces":{"work":{"default":false,"projects":{}}}}}'
run -- config handoff "$C/answers.json" --backup "$B"
check "config-merge-keeps-unasked: deep merge keeps every key not asked" \
    '[[ $rc == 0 ]] && jeq "$(conf handoff)" "{\"user\":{\"name\":\"Bob\"},\"handoff\":{\"assignee\":\"a\",\"workspaces\":{\"home\":{\"default\":true},\"work\":{\"default\":false,\"projects\":{}}}},\"extra\":{\"kept\":1}}"'

fresh
begin
put "$(conf handoff)" '{"user":{"name":"Alice"},"plane":{"mcpUrl":"https://plane.example.org/mcp"},"handoff":{"assignee":"a","workspaces":{"home":{}}}}'
answers '{"plane":{"mcpUrl":null},"handoff":{"workspaces":null}}'
run -- config handoff "$C/answers.json" --backup "$B"
check "config-null-clears: null removes the key, a scalar or a whole object" \
    '[[ $rc == 0 && $(j .changed) == true ]] && jeq "$(conf handoff)" "{\"user\":{\"name\":\"Alice\"},\"plane\":{},\"handoff\":{\"assignee\":\"a\"}}"'

fresh
begin
put "$(conf handoff)" '{"user": {"name": "Alice"},'
cp "$(conf handoff)" "$C/orig"
answers '{"user":{"name":"Bob"}}'
run -- config handoff "$C/answers.json" --backup "$B"
check "config-unparseable-moved: written from the answers alone, and stderr says so" \
    '[[ $rc == 0 && -n $err ]] && jeq "$(conf handoff)" "{\"user\":{\"name\":\"Bob\"}}"'
check "config-unparseable-moved: the old file is in the backup byte for byte" 'same "$B$(conf handoff)" "$C/orig"'

fresh
begin
answers '{"user":{"name":"Bob"}}'
run HANDOFF_CONFIG="$C/else where/h.json" AI_MEMORY_CONFIG="$C/m.json" -- config handoff "$C/answers.json" --backup "$B"
check "config-env-override-path: <NAME>_CONFIG is where it writes" \
    '[[ $rc == 0 && $(j .path) == "$C/else where/h.json" && ! -e "$(conf handoff)" ]] && jeq "$C/else where/h.json" "{\"user\":{\"name\":\"Bob\"}}"'
check "config-env-override-path: its new directory is mode 700" '[[ $(mode "$C/else where") == drwx------ ]]'
run HANDOFF_CONFIG="$C/else where/h.json" AI_MEMORY_CONFIG="$C/m.json" -- survey
check "config-env-override-path: survey reports it, and AI_MEMORY_CONFIG for ai-memory" \
    '[[ $(j .configs.handoff.path) == "$C/else where/h.json" && $(j .configs.handoff.state) == ok && $(j ".configs[\"ai-memory\"].path") == "$C/m.json" ]]'

fresh
begin
for a in '{"plane":{"mcpUrl":"https://plane.example.org/mcp","bogus":1}}' '{"nope":{}}' \
    '{"user":{"name":{"first":"Alice"}}}' '{"handoff":{"assignee":{"id":"a"}}}' '[1]' 'not json'; do
    answers "$a"
    run -- config handoff "$C/answers.json" --backup "$B"
    check "config-unknown-key: $a: exit 2, nothing written" '[[ $rc == 2 && -n $err && ! -e "$(conf handoff)" ]]'
done
answers '{"plane":{"mcpUrl":"https://plane.example.org/mcp","bogus":1}}'
run -- config handoff "$C/answers.json" --backup "$B"
check "config-unknown-key: stderr names the key path" '[[ $err == *plane.bogus* ]]'
answers '{"handoff":{"workspaces":{"work":{"default":true}}}}'
run -- config handoff "$C/answers.json" --backup "$B"
check "config-unknown-key: a new entry in a map of the example (workspaces) is no unknown key" '[[ $rc == 0 ]]'

# ai-memory, installed for the user, and a config to compare against.
fresh
begin
PF=$CFG/plugins/installed_plugins.json
jq '.plugins["ai-memory@galdr"][0] |= (.scope = "user" | del(.projectPath))' "$PF" >"$C/pf" && mv "$C/pf" "$PF"
put "$(conf ai-memory)" '{"user":{"name":"Alice"}}'
cp "$(conf ai-memory)" "$C/orig"
answers '{"memory":{"domainz":{"a":["b"]}}}'
run -- config ai-memory "$C/answers.json" --backup "$B"
check "config-typo-under-single-key-parent: memory.domainz: exit 2, the file unchanged" \
    '[[ $rc == 2 && $err == *memory.domainz* ]] && same "$(conf ai-memory)" "$C/orig"'
answers '{"memory":{"domains":{"rust":["cargo"]}}}'
run -- config ai-memory "$C/answers.json" --backup "$B"
check "config-typo-under-single-key-parent: a new domain under memory.domains is written" \
    '[[ $rc == 0 && $(jq -c ".memory.domains.rust" "$(conf ai-memory)") == "[\"cargo\"]" ]]'
check "config-typo-under-single-key-parent: the fixture maps each domain to a list, as ai-memory's example does" \
    'jq -e "[.memory.domains[] | type] | length > 0 and all(. == \"array\")" "$FIX/examples/ai-memory.json" >/dev/null'


fresh
begin
answers '{"statusline":{"sshHosts":{"backup":"backup.example.org"}}}'
run -- config galdr "$C/answers.json" --backup "$B"
check "config-new-entry-in-open-object: statusline.sshHosts.backup: exit 0, written" \
    '[[ $rc == 0 ]] && jeq "$(conf galdr)" "$(<"$C/answers.json")"'
answers '{"statusline":{"requiredEnv":{"x":1}}}'
run -- config galdr "$C/answers.json" --backup "$B"
check "config-new-entry-in-open-object: nothing goes under a row whose example value is a list" \
    '[[ $rc == 2 && $err == *statusline.requiredEnv.x* ]]'

fresh
begin
rm -f "$CACHE/galdr/handoff/0.2.0/README.md"
answers '{"handoff":{"workspaces":{"work":{"default":true}}}}'
run -- config handoff "$C/answers.json" --backup "$B"
check "config-no-readme: a key the example lacks is unknown: exit 2, nothing written" \
    '[[ $rc == 2 && $err == *handoff.workspaces.work* && ! -e "$(conf handoff)" ]]'
answers '{"handoff":{"workspaces":{"home":{"default":false}}}}'
run -- config handoff "$C/answers.json" --backup "$B"
check "config-no-readme: a key path of the example is accepted" '[[ $rc == 0 && $(jq .handoff.workspaces.home.default "$(conf handoff)") == false ]]'

fresh
begin
mkdir -p "$C/dotfiles" "$H/.config/handoff"
printf '%s\n' '{"user":{"name":"Alice"}}' >"$C/dotfiles/handoff.json"
ln -s handoff.json "$C/dotfiles/link.json"
ln -s ../../../dotfiles/link.json "$(conf handoff)"
answers '{"user":{"name":"Bob"}}'
run -- config handoff "$C/answers.json" --backup "$B"
check "config-through-symlink: the link chain stays as it was" \
    '[[ $rc == 0 && -L "$(conf handoff)" && $(readlink "$(conf handoff)") == ../../../dotfiles/link.json && $(readlink "$C/dotfiles/link.json") == handoff.json ]]'
check "config-through-symlink: the final target holds the new value" 'jeq "$C/dotfiles/handoff.json" "{\"user\":{\"name\":\"Bob\"}}"'

fresh
begin
mkdir -p "$C/dotfiles"
printf '%s\n' '{"theme":"dark"}' >"$C/dotfiles/settings.json"
ln -s ../../dotfiles/settings.json "$(SETTINGS)"
run -- statusline --backup "$B"
check "statusline-settings-through-symlink: settings.json is still the same link" \
    '[[ $rc == 0 && -L "$(SETTINGS)" && $(readlink "$(SETTINGS)") == ../../dotfiles/settings.json ]]'
check "statusline-settings-through-symlink: its target holds the new statusLine" \
    'jeq "$C/dotfiles/settings.json" "{\"theme\":\"dark\",\"statusLine\":$(want_line "bash $LINK")}"'

fresh
begin
answers '{"web":{"searxngUrl":"https://search.example.org"}}'
run -- config galdr "$C/answers.json" --backup "$B"
check "config-mode-600: a new file is 600, its new directories 700" \
    '[[ $rc == 0 && $(mode "$(conf galdr)") == -rw------- && $(mode "$H/.config/galdr") == drwx------ && $(mode "$H/.config") == drwx------ ]]'
put "$(conf journal)" '{}'
chmod 644 "$(conf journal)"
answers '{"user":{"name":"Alice"}}'
run -- config journal "$C/answers.json" --backup "$B"
check "config-mode-600: a rewritten 644 file becomes 600" '[[ $rc == 0 && $(mode "$(conf journal)") == -rw------- ]]'
check "config-mode-600: no temporary file is left beside it" '[[ $(ls -A "$H/.config/journal") == config.json ]]'

# --- statusline ------------------------------------------------------------

fresh
begin
run -- statusline --backup "$B"
check "statusline-absent: exit 0, the settings path, changed true" '[[ $rc == 0 && $(j .path) == "$(SETTINGS)" && $(j .changed) == true ]]'
check "statusline-absent: statusLine runs the link" 'jeq "$(SETTINGS)" "{\"statusLine\":$(want_line "bash $LINK")}"'
check "statusline-absent: the link points at galdr's installed statusline.sh" '[[ -L $LINK && $(readlink "$LINK") == "$TARGET" ]]'
check "statusline-absent: the command renders" '[[ $(cd "$C" && bash -c "$(jq -r .statusLine.command "$(SETTINGS)")") == galdr-statusline ]]'
run -- survey
check "statusline-absent: survey counts it as galdr's" '[[ $(j .statusLine.owner) == galdr ]]'

fresh
begin
put "$(SETTINGS)" '{"statusLine":{"type":"command","command":"bash ~/.claude/plugins/cache/galdr/galdr/0.5.0/statusline/statusline.sh"}}'
run -- survey
check "statusline-galdr-cache-path: a cache path of galdr counts as galdr's" '[[ $(j .statusLine.owner) == galdr ]]'
run -- statusline --backup "$B"
check "statusline-galdr-cache-path: rewritten to the link without --replace" \
    '[[ $rc == 0 && $(j .changed) == true ]] && jeq "$(SETTINGS)" "{\"statusLine\":$(want_line "bash $LINK")}"'

fresh
begin
put "$(SETTINGS)" '{"statusLine":{"type":"command","command":"bash /nix/store/abc-galdr/statusline/statusline.sh"}}'
cp "$(SETTINGS)" "$C/orig"
run -- survey
check "statusline-foreign: a Nix store path is foreign" '[[ $(j .statusLine.owner) == foreign ]]'
run -- statusline --backup "$B"
check "statusline-foreign: exit 3, settings.json unchanged, nothing backed up" '[[ $rc == 3 && -n $err ]] && same "$(SETTINGS)" "$C/orig" && [[ $(files "$B") == 0 ]]'
put "$(SETTINGS)" '{"statusLine":{"type":"command","command":"bash ~/.claude/plugins/cache/galdr/galdr/0.5.0/statusline/statusline.sh --flag"}}'
run -- survey
check "statusline-foreign: a galdr path with more arguments is foreign" '[[ $(j .statusLine.owner) == foreign ]]'

fresh
begin
put "$(SETTINGS)" '{"statusLine":{"type":"command","command":"my-statusline"},"theme":"dark"}'
cp "$(SETTINGS)" "$C/orig"
run -- statusline --backup "$B" --replace
check "statusline-foreign-replace: with --replace it is replaced" \
    '[[ $rc == 0 && $(j .changed) == true ]] && jeq "$(SETTINGS)" "{\"theme\":\"dark\",\"statusLine\":$(want_line "bash $LINK")}"'
check "statusline-foreign-replace: the backup keeps the old one" 'same "$B$(SETTINGS)" "$C/orig"'

fresh
begin
put "$(SETTINGS)" '{"theme": "dark",}'
cp "$(SETTINGS)" "$C/orig"
run -- survey
check "survey-settings-unparseable: state unparseable, nothing on stderr" '[[ $rc == 0 && -z $err && $(j .statusLine.state) == unparseable ]]'
run -- statusline --backup "$B" --replace
check "statusline-settings-unparseable: exit 1, one line, settings.json byte for byte" \
    '[[ $rc == 1 && -z $out && $(lines "$err") == 1 ]] && same "$(SETTINGS)" "$C/orig"'

fresh
begin
put "$(SETTINGS)" '{"theme":"dark"}'
cat >"$C/between.sh" <<EOF
n=\$(cat "$C/count" 2>/dev/null || echo 0)
echo \$((n + 1)) >"$C/count"
if [ "\$n" = 0 ] || [ -e "$C/always" ]; then
    jq --arg n "\$n" '.model = "other-writer" | .writes = \$n' "$(SETTINGS)" >"$(SETTINGS).o" && mv "$(SETTINGS).o" "$(SETTINGS)"
fi
EOF
run GALDR_SETUP_TEST_BETWEEN="bash '$C/between.sh'" -- statusline --backup "$B"
check "statusline-concurrent-writer: the other writer's keys survive the retry" \
    '[[ $rc == 0 && $(<"$C/count") == 2 ]] && jeq "$(SETTINGS)" "{\"theme\":\"dark\",\"model\":\"other-writer\",\"writes\":\"0\",\"statusLine\":$(want_line "bash $LINK")}"'
put "$(SETTINGS)" '{"theme":"dark"}'
rm -f "$C/count"; : >"$C/always"
run GALDR_SETUP_TEST_BETWEEN="bash '$C/between.sh'" -- statusline --backup "$B"
check "statusline-concurrent-writer: a writer that never stops: three tries, exit 1, its file stands" \
    '[[ $rc == 1 && -n $err && $(<"$C/count") == 3 && $(jq -r .writes "$(SETTINGS)") == 2 && $(jq "has(\"statusLine\")" "$(SETTINGS)") == false ]]'

fresh
begin
other='{"env":{"A":"1"},"permissions":{"allow":["Bash(ls:*)"],"deny":[]},"n":1.5,"big":9007199254740991,"u":"äö €","hooks":{},"z":null}'
put "$(SETTINGS)" "$other"
run -- statusline --backup "$B"
check "statusline-keeps-other-keys: every other key keeps its value" \
    '[[ $rc == 0 && $(jq -S "del(.statusLine)" "$(SETTINGS)") == "$(jq -S . <<<"$other")" ]]'

# --- plane -----------------------------------------------------------------

WANT_SERVER='{"type":"http","url":"https://plane.example.org/mcp","headers":{"Authorization":"Bearer ${PLANE_API_TOKEN}","x-workspace-slug":"my-ws"}}'
# logged N: line N of the fake claude's log.
logged() { sed -n "${1}p" "$C/claude.log"; }
server_ok() { local l; l=$(logged "$1"); [[ $l == "mcp add-json -s user plane "* ]] && [[ $(jq -S . <<<"${l#mcp add-json -s user plane }") == "$(jq -S . <<<"$WANT_SERVER")" ]]; }

fresh
begin
run PLANE_API_TOKEN=tok-not-for-files -- plane https://plane.example.org/mcp my-ws --backup "$B"
check "plane-adds: exit 0, plane.mcpUrl in handoff's config" \
    '[[ $rc == 0 && $(j .path) == "$(conf handoff)" && $(j .changed) == true && $(jq -r .plane.mcpUrl "$(conf handoff)") == https://plane.example.org/mcp ]]'
check "plane-adds: one add-json with the literal \${PLANE_API_TOKEN}" '[[ $(lines "$(<"$C/claude.log")") == 1 ]] && server_ok 1'
check "plane-adds: the token itself is nowhere" '! grep -rq tok-not-for-files "$C" && [[ $out != *tok-not* && $err != *tok-not* ]]'
run -- plane 'https://plane.example.org/mcp x' my-ws --backup "$B"; r1=$rc
run -- plane https://plane.example.org/mcp "my'ws" --backup "$B"
check "plane-adds: a URL or slug that does not look like one exits 2" '[[ $r1 == 2 && $rc == 2 && $(lines "$(<"$C/claude.log")") == 1 ]]'
f=$CFG/plugins/installed_plugins.json
jq 'del(.plugins["handoff@galdr"])' "$f" >"$f.new" && mv "$f.new" "$f"
run -- plane https://plane.example.org/mcp my-ws --backup "$B"
check "plane-adds: handoff not installed: exit 1" '[[ $rc == 1 && -n $err ]]'

fresh
begin
put "$H/.claude.json" '{"mcpServers":{"plane":{"type":"http","url":"https://old.example.org/mcp"}}}'
run -- plane https://plane.example.org/mcp my-ws --backup "$B"
check "plane-present: exit 3, claude not called, nothing written" '[[ $rc == 3 && -n $err && ! -s $C/claude.log && ! -e "$(conf handoff)" ]]'
run -- plane https://plane.example.org/mcp my-ws --backup "$B" --replace
check "plane-present: with --replace it removes the old server, then adds" \
    '[[ $rc == 0 && $(logged 1) == "mcp remove -s user plane" && $(lines "$(<"$C/claude.log")") == 2 ]] && server_ok 2'

fresh
begin
run PATH="$SYS" -- plane https://plane.example.org/mcp my-ws --backup "$B"
check "plane-no-claude: exit 4, plane.mcpUrl written anyway" '[[ $rc == 4 && $(jq -r .plane.mcpUrl "$(conf handoff)") == https://plane.example.org/mcp ]]'
check "plane-no-claude: stdout is the add-json command, which runs as is" \
    '[[ $(lines "$out") == 1 && $out == "claude mcp add-json -s user plane "* ]] && (cd "$C" && env -i PATH="$STUBS:$SYS" CLAUDE_LOG="$C/claude.log" PLANE_API_TOKEN=tok-x bash -c "$out") && server_ok 1'

fresh
begin
put "$H/.claude.json" '{"mcpServers":{"plane":{"type":"http","url":"https://old.example.org/mcp"}}}'
run PATH="$SYS" -- plane https://plane.example.org/mcp my-ws --backup "$B" --replace
check "plane-replace-no-claude: exit 4, the remove command on the line before the add-json command" \
    '[[ $rc == 4 && $(lines "$out") == 2 && $(sed -n 1p <<<"$out") == "claude mcp remove -s user plane" && $(sed -n 2p <<<"$out") == "claude mcp add-json -s user plane "* ]]'
check "plane-replace-no-claude: both lines run as is, in order" \
    '(cd "$C" && env -i PATH="$STUBS:$SYS" CLAUDE_LOG="$C/claude.log" PLANE_API_TOKEN=tok-x bash -c "$out") && [[ $(logged 1) == "mcp remove -s user plane" ]] && server_ok 2'

# --- Nix -------------------------------------------------------------------

fresh
begin
STORE=$C/nix/store
put "$STORE/abc-hm-files/journal.json" '{"user":{"name":"Alice"}}'
mkdir -p "$C/hm" "$H/.config/journal"
ln -s "$STORE/abc-hm-files/journal.json" "$C/hm/journal.json"
ln -s "$C/hm/journal.json" "$(conf journal)"
cp "$STORE/abc-hm-files/journal.json" "$C/orig"
answers '{"user":{"name":"Bob"}}'
run GALDR_SETUP_NIX_STORE="$STORE" -- config journal "$C/answers.json" --backup "$B"
check "nix-link-skipped: a config linked into the store: exit 5, one line" '[[ $rc == 5 && $(lines "$err") == 1 ]]'
check "nix-link-skipped: the link and the store file are untouched" \
    '[[ $(readlink "$(conf journal)") == "$C/hm/journal.json" ]] && same "$STORE/abc-hm-files/journal.json" "$C/orig" && [[ $(files "$B") == 0 ]]'
run GALDR_SETUP_NIX_STORE="$STORE" -- survey
check "nix-link-skipped: survey says nix" '[[ $(j .configs.journal.state) == nix ]]'
put "$STORE/def-settings.json" '{"theme":"dark"}'
ln -s "$STORE/def-settings.json" "$(SETTINGS)"
run GALDR_SETUP_NIX_STORE="$STORE" -- statusline --backup "$B" --replace
run GALDR_SETUP_NIX_STORE="$STORE" -- survey
check "survey-settings-nix: a settings.json linked into the store has state nix" '[[ $rc == 0 && $(j .statusLine.state) == nix ]]'
run GALDR_SETUP_NIX_STORE="$STORE" -- statusline --backup "$B" --replace
check "nix-link-skipped: settings.json linked into the store: exit 5, untouched" \
    '[[ $rc == 5 && $(readlink "$(SETTINGS)") == "$STORE/def-settings.json" ]] && jeq "$STORE/def-settings.json" "{\"theme\":\"dark\"}"'

# --- backups ---------------------------------------------------------------

fresh
begin
check "begin: a new directory under the state directory, mode 700" \
    '[[ $rc == 0 && -d $B && $(mode "$B") == drwx------ && $B == "$H/.local/state/galdr/setup-backup-"* ]] && [[ ${B##*/} =~ ^setup-backup-[0-9]{8}T[0-9]{6}Z(-[0-9]+)?$ ]]'
B1=$B
begin
check "begin: a second run in the same second gets its own directory" '[[ $rc == 0 && -d $B && $B != "$B1" ]]'
put "$(conf handoff)" '{"user":{"name":"A0"}}'
cp "$(conf handoff)" "$C/orig"
for n in A1 A2; do
    answers "{\"user\":{\"name\":\"$n\"}}"
    run -- config handoff "$C/answers.json" --backup "$B"
done
check "backup-once-per-file: two writes keep the first version, once" \
    '[[ $rc == 0 && $(files "$B") == 1 ]] && same "$B$(conf handoff)" "$C/orig" && jeq "$(conf handoff)" "{\"user\":{\"name\":\"A2\"}}"'
put "$(SETTINGS)" '{"theme":"dark"}'
run -- statusline --backup "$B"
check "backup-once-per-file: settings.json is backed up beside it, mode 600" \
    '[[ $rc == 0 && $(files "$B") == 2 ]] && jeq "$B$(SETTINGS)" "{\"theme\":\"dark\"}" && [[ $(mode "$B$(SETTINGS)") == -rw------- ]]'

fresh
begin
put "$(SETTINGS)" '{"theme":"dark"}'
setup_all() {
    changed=""
    local leaf
    for leaf in galdr handoff journal; do
        answers '{"web":{"searxngUrl":"https://search.example.org"}}'
        [[ $leaf == galdr ]] || answers '{"user":{"name":"Alice"},"vault":{"root":"~/vault"}}'
        [[ $leaf == handoff ]] && answers '{"user":{"name":"Alice"},"plane":{"mcpUrl":"https://plane.example.org/mcp"}}'
        run -- config "$leaf" "$C/answers.json" --backup "$B"
        changed+="$leaf=$rc:$(j .changed) "
    done
    run -- statusline --backup "$B"
    changed+="statusline=$rc:$(j .changed)"
}
setup_all
first=$changed
begin
setup_all
check "second-run-no-change: the first run changes each file" '[[ $first == "galdr=0:true handoff=0:true journal=0:true statusline=0:true" ]]'
check "second-run-no-change: the second changes none, and backs up nothing" \
    '[[ $changed == "galdr=0:false handoff=0:false journal=0:false statusline=0:false" && $(files "$B") == 0 ]]'

# --- paths -----------------------------------------------------------------

fresh "my home"
begin
check "home-with-space: begin works under it" '[[ $rc == 0 && -d $B && $B == "$H/"* ]]'
answers '{"user":{"name":"Alice"}}'
run -- config handoff "$C/answers.json" --backup "$B"
check "home-with-space: config writes under it" '[[ $rc == 0 && $(j .path) == "$(conf handoff)" ]] && jeq "$(conf handoff)" "$(<"$C/answers.json")"'
put "$(SETTINGS)" '{"statusLine":{"type":"command","command":"bash '"'$H/.claude/plugins/cache/galdr/galdr/0.5.0/statusline/statusline.sh'"'"}}'
run -- survey
check "home-with-space: a quoted galdr cache path counts as galdr's" '[[ $(j .statusLine.owner) == galdr ]]'
run -- statusline --backup "$B"
check "home-with-space: the statusLine command quotes the link and renders" \
    '[[ $rc == 0 && $(cd "$C" && bash -c "$(jq -r .statusLine.command "$(SETTINGS)")") == galdr-statusline ]]'
run -- survey
check "home-with-space: survey counts the quoted link as galdr's" '[[ $(j .statusLine.owner) == galdr ]]'

fresh
run XDG_CONFIG_HOME=rel/config XDG_STATE_HOME=rel/state -- survey
check "xdg-relative: a relative XDG_CONFIG_HOME is ignored" '[[ $rc == 0 && $(j .configs.galdr.path) == "$(conf galdr)" && $(j .prose.path) == "$(conf prose)" ]]'
begin XDG_STATE_HOME=rel/state
check "xdg-relative: a relative XDG_STATE_HOME is ignored" '[[ $rc == 0 && $B == "$H/.local/state/galdr/setup-backup-"* && ! -e "$C/rel" ]]'
run XDG_STATE_HOME=rel/state -- statusline --backup "$B"
check "xdg-relative: the link goes to ~/.local/state" '[[ $rc == 0 && -L $LINK ]]'
run XDG_CONFIG_HOME="$C/xdg" XDG_STATE_HOME="$C/state" -- survey
check "xdg-relative: absolute ones are honored" '[[ $(j .configs.galdr.path) == "$C/xdg/galdr/config.json" ]]'

printf '\n%d passed, %d failed\n' "$pass" "$fail"
((fail == 0))
