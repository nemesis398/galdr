#!/usr/bin/env bash
# setup.sh: every file write of /galdr:setup. The skill holds the dialog; this
# script surveys the machine and writes what the user agreed to:
#
#   survey                                 what is installed and configured
#   begin                                  a backup directory for this run
#   config <leaf> <answers.json> --backup <dir>
#                                          merge answers into a leaf's config
#   statusline --backup <dir> [--replace]  wire the status line in settings.json
#   plane <url> <workspace-slug> --backup <dir> [--replace]
#                                          handoff's plane.mcpUrl and the
#                                          user-scope Plane MCP server
#
# Output is JSON on stdout, messages go to stderr. Exit codes: 0 done,
# 1 error, 2 usage, 3 needs the user's yes (rerun with --replace), 4 claude is
# not on the PATH (the command to run is on stdout as text), 5 Nix-managed,
# skipped.
#
# It runs under macOS's /bin/bash 3.2 with jq and POSIX tools only: no Bash 4
# feature, and only the options GNU and BSD tools share (links are followed
# with plain readlink in a loop).
# Every file is written mode 600 through a temporary file in its directory
# and a rename, to the end of its chain of symbolic links, so a dotfiles link
# stays a link. A file whose links lead into the Nix store is never written.
# GALDR_SETUP_TEST_BETWEEN is a test hook: a command run between reading a
# file and renaming its new version over it, honored only when set.

set -o pipefail

fail() { local code=$1; shift; printf 'setup: %s\n' "$*" >&2; exit "$code"; }
usage() {
    [ -n "${1:-}" ] && printf 'setup: %s\n' "$1" >&2
    cat >&2 <<'EOF'
usage: setup.sh survey
       setup.sh begin
       setup.sh config <leaf> <answers.json> --backup <dir>
       setup.sh statusline --backup <dir> [--replace]
       setup.sh plane <url> <workspace-slug> --backup <dir> [--replace]
EOF
    exit 2
}

command -v jq >/dev/null 2>&1 || fail 1 "jq is not installed; install it and run setup again"
[ -n "${HOME:-}" ] || fail 1 "HOME is not set"

# absolute <path>: the path when it is absolute, else nothing, so a relative
# XDG_* counts as unset.
absolute() { case $1 in /*) printf '%s' "$1" ;; esac; }
CONFIG_HOME=$(absolute "${XDG_CONFIG_HOME:-}")
CONFIG_HOME=${CONFIG_HOME:-$HOME/.config}
STATE_HOME=$(absolute "${XDG_STATE_HOME:-}")
STATE_HOME=${STATE_HOME:-$HOME/.local/state}
CLAUDE_DIR=$(absolute "${CLAUDE_CONFIG_DIR:-}")
if [ -n "$CLAUDE_DIR" ]; then
    CLAUDE_JSON=$CLAUDE_DIR/.claude.json
else
    CLAUDE_DIR=$HOME/.claude
    CLAUDE_JSON=$HOME/.claude.json
fi
SETTINGS=$CLAUDE_DIR/settings.json
PLUGINS_FILE=$CLAUDE_DIR/plugins/installed_plugins.json
LINK=$STATE_HOME/galdr/statusline.sh
LEAVES="galdr handoff journal ai-memory"
NIX_STORE=${GALDR_SETUP_NIX_STORE:-/nix/store}
NIX_STORE=${NIX_STORE%/}
if [ -d "$NIX_STORE" ]; then NIX_STORE=$(cd -P -- "$NIX_STORE" && pwd -P); fi

TMP_ROOT=$(absolute "${TMPDIR:-}")
TMP_ROOT=${TMP_ROOT:-/tmp}
WORK=$(mktemp -d "${TMP_ROOT%/}/galdr-setup.XXXXXX") || fail 1 "cannot make a temporary directory"
trap 'rm -rf "$WORK"' EXIT
printf '{}\n' >"$WORK/empty.json"

# --- paths -----------------------------------------------------------------

# config_var <leaf>: the variable that overrides the leaf's config path,
# <NAME>_CONFIG with the name in upper case and - as _. Only the leaves and
# prose have one.
config_var() {
    local s=$1 out="" c lo=abcdefghijklmnopqrstuvwxyz up=ABCDEFGHIJKLMNOPQRSTUVWXYZ i
    case " $LEAVES prose " in *" $s "*) ;; *) return 1 ;; esac
    while [ -n "$s" ]; do
        c=${s%"${s#?}"} s=${s#?}
        case $c in
            -) c=_ ;;
            [a-z]) i=${lo%%"$c"*}; c=${up:${#i}:1} ;;
        esac
        out=$out$c
    done
    printf '%s_CONFIG\n' "$out"
}
is_leaf() { case " $LEAVES " in *" $1 "*) return 0 ;; esac; return 1; }

# config_path <leaf>: <NAME>_CONFIG, else $CONFIG_HOME/<leaf>/config.json.
config_path() {
    local var val
    var=$(config_var "$1") || return 1
    val=${!var:-}
    if [ -z "$val" ]; then
        printf '%s/%s/config.json' "$CONFIG_HOME" "$1"
    elif [ -n "$(absolute "$val")" ]; then
        printf '%s' "$val"
    else
        printf '%s/%s' "$PWD" "$val"
    fi
}

# canon <path>: the path with its directory resolved physically, in CANON.
canon() {
    local d=${1%/*} b=${1##*/}
    [ -n "$d" ] || d=/
    if [ -d "$d" ]; then d=$(cd -P -- "$d" 2>/dev/null && pwd -P) || d=${1%/*}; fi
    CANON=${d%/}/$b
}
in_store() { case $1 in "$NIX_STORE"/*) return 0 ;; esac; return 1; }

# resolve <path>: follows the chain of symbolic links with readlink, at most
# 40 hops, into RESOLVED. Returns 5 when a hop lies in the Nix store and 1
# when the chain does not end.
resolve() {
    local p n=0 t
    canon "$1"; p=$CANON
    in_store "$p" && return 5
    while [ -L "$p" ]; do
        n=$((n + 1))
        [ "$n" -le 40 ] || return 1
        t=$(readlink "$p") || return 1
        case $t in /*) p=$t ;; *) p=${p%/*}/$t ;; esac
        canon "$p"; p=$CANON
        in_store "$p" && return 5
    done
    RESOLVED=$p
}

# resolve_or_exit <path>: resolve, exiting 5 or 1 when it cannot be written.
resolve_or_exit() {
    resolve "$1"
    case $? in
        0) ;;
        5) fail 5 "$1 is managed by Nix; skipped, change it in the Nix configuration" ;;
        *) fail 1 "$1 is a chain of more than 40 links, or a link that cannot be read; nothing written" ;;
    esac
}

mkdirs() { (umask 077 && mkdir -p -- "$1"); }
# json_ok <file>: the file holds one JSON object.
json_ok() { jq -s -e 'length == 1 and (.[0] | type) == "object"' "$1" >/dev/null 2>&1; }

# --- plugins ---------------------------------------------------------------

# plugin_field <name> <field>: the field of the user-scope entry for
# <name>@galdr in the plugins file, or nothing.
plugin_field() {
    [ -f "$PLUGINS_FILE" ] || return 0
    jq -r --arg k "$1@galdr" --arg f "$2" '
        [(.plugins[$k]? // [])[]? | objects | select(.scope == "user")][0][$f]? // empty | strings
    ' "$PLUGINS_FILE" 2>/dev/null
}
example_of() {
    local ip
    ip=$(plugin_field "$1" installPath)
    [ -n "$ip" ] && [ -f "$ip/config.example.json" ] && printf '%s/config.example.json' "$ip"
    return 0
}

# --- writing ---------------------------------------------------------------

# backup_file <path> <copy>: puts <copy> (the content of <path> before this
# run's first change) at <backup><path>, once per file per run.
backup_file() {
    local dest=$BACKUP$1
    [ -e "$dest" ] && return 0
    if ! { mkdirs "${dest%/*}" && cp -- "$2" "$dest" && chmod 600 "$dest"; }; then
        fail 1 "cannot back up $1 into $BACKUP; nothing written"
    fi
}

# update_file <path> <fn>: writes what <fn> prints, given a copy of the file's
# current content ($1, absent when the file is), to the end of the path's link
# chain. Re-reads before the rename and starts over when another writer
# changed the file meanwhile, at most three times. Sets CHANGED.
update_file() {
    local path=$1 fn=$2 real dir tmp tries=0
    CHANGED=false
    resolve_or_exit "$path"
    real=$RESOLVED dir=${RESOLVED%/*}
    while [ "$tries" -lt 3 ]; do
        tries=$((tries + 1))
        rm -f "$WORK/snap"
        if [ -e "$real" ]; then cp -- "$real" "$WORK/snap" || fail 1 "cannot read $path"; fi
        "$fn" "$WORK/snap" >"$WORK/new" || fail 1 "cannot compute the new $path; nothing written"
        # A snapshot that does not parse makes the comparison below differ,
        # but none gets this far: <fn> fails on it, and the callers move such
        # a config away or refuse such a settings.json before.
        if [ -e "$WORK/snap" ] &&
            [ "$(jq -S . "$WORK/snap" 2>/dev/null)" = "$(jq -S . "$WORK/new")" ]; then
            return 0
        fi
        mkdirs "$dir" || fail 1 "cannot make $dir"
        tmp=$(mktemp "$dir/.${real##*/}.XXXXXX") || fail 1 "cannot write in $dir"
        if ! { cat "$WORK/new" >"$tmp" && chmod 600 "$tmp"; }; then
            rm -f "$tmp"; fail 1 "cannot write $tmp"
        fi
        if [ -n "${GALDR_SETUP_TEST_BETWEEN:-}" ]; then "$BASH" -c "$GALDR_SETUP_TEST_BETWEEN"; fi
        if { [ -e "$WORK/snap" ] && cmp -s "$real" "$WORK/snap"; } ||
            { [ ! -e "$WORK/snap" ] && [ ! -e "$real" ]; }; then
            [ -e "$WORK/snap" ] && backup_file "$path" "$WORK/snap"
            mv -f "$tmp" "$real" || { rm -f "$tmp"; fail 1 "cannot rename $tmp to $real"; }
            CHANGED=true
            return 0
        fi
        rm -f "$tmp"
    done
    fail 1 "$path kept changing while it was being written; nothing written, run again"
}

# merge_config <current>: the current config (or {}) under ANSWERS, deep for
# objects; a null answer removes its key, and ~/ in a string is $HOME.
merge_config() {
    local cur=$1
    [ -e "$cur" ] || cur=$WORK/empty.json
    jq --arg home "$HOME" --slurpfile a "$ANSWERS" '
        def expand:
            if type == "object" then map_values(expand)
            elif type == "array" then map(expand)
            elif type == "string" and startswith("~/") then $home + .[1:]
            elif . == "~" then $home
            else . end;
        ($a[0] | expand) as $n
        | reduce ([$n | paths(. == null)] | map(select(all(.[]; type == "string"))))[] as $p
            (. * $n; delpaths([$p]))
    ' "$cur"
}

# write_config <leaf> <answers file>: merges and writes; sets CPATH, CHANGED.
write_config() {
    local dest
    CPATH=$(config_path "$1")
    resolve_or_exit "$CPATH"
    if [ -e "$RESOLVED" ] && ! json_ok "$RESOLVED"; then
        dest=$BACKUP$CPATH
        [ -e "$dest" ] && dest=$dest.unparseable.$$
        if ! { mkdirs "${dest%/*}" && mv -f -- "$RESOLVED" "$dest" && chmod 600 "$dest"; }; then
            fail 1 "$CPATH does not parse and cannot be moved to $BACKUP; nothing written"
        fi
        printf 'setup: %s did not parse; moved to %s and written from the answers alone\n' "$CPATH" "$dest" >&2
    fi
    ANSWERS=$2
    update_file "$CPATH" merge_config
}

# --- commands --------------------------------------------------------------

# statusline_now: SL_CMD (the command or nothing) and SL_OWNER of
# settings.json, and SL_STATE of the file itself (ok, missing, unparseable or
# nix).
statusline_now() {
    SL_CMD="" SL_OWNER=none SL_STATE=ok
    resolve "$SETTINGS"
    case $? in
        0) [ -e "$RESOLVED" ] || SL_STATE=missing ;;
        5) SL_STATE=nix ;;
        *) SL_STATE=unparseable ;;
    esac
    [ -e "$SETTINGS" ] || return 0
    if ! json_ok "$SETTINGS"; then
        SL_OWNER=foreign
        [ "$SL_STATE" = nix ] || SL_STATE=unparseable
        return 0
    fi
    jq -e '.statusLine != null' "$SETTINGS" >/dev/null 2>&1 || return 0
    SL_CMD=$(jq -r '.statusLine.command? | strings' "$SETTINGS" 2>/dev/null)
    if is_galdr_command "$SL_CMD"; then SL_OWNER=galdr; else SL_OWNER=foreign; fi
}

# is_galdr_command <command>: true when it only runs the link or a
# statusline/statusline.sh in galdr's plugin cache, as `[bash |sh ]<path>`,
# the path quoted or not, starting with ~/ or $HOME/ or absolute. The ~ and
# $HOME below are the literal text of the command.
# shellcheck disable=SC2088,SC2016
is_galdr_command() {
    local c=$1 pre v
    case $c in "bash "*) c=${c#bash } ;; "sh "*) c=${c#sh } ;; esac
    while :; do case $c in " "*) c=${c# } ;; *" ") c=${c% } ;; *) break ;; esac; done
    case $c in
        \'*\') c=${c#\'}; c=${c%\'} ;;
        \"*\") c=${c#\"}; c=${c%\"} ;;
        *[[:space:]]*) return 1 ;;
    esac
    case $c in
        "~/"*) c=$HOME/${c#"~/"} ;;
        '$HOME/'*) c=$HOME/${c#'$HOME/'} ;;
        '${HOME}/'*) c=$HOME/${c#'${HOME}/'} ;;
    esac
    case $c in *[\'\"\\\`\$\;\&\|\<\>\(\)]*) return 1 ;; esac
    [ "$c" = "$LINK" ] && return 0
    pre=$CLAUDE_DIR/plugins/cache/galdr/galdr/
    case $c in
        "$pre"*/statusline/statusline.sh)
            v=${c#"$pre"}
            v=${v%/statusline/statusline.sh}
            case $v in "" | */*) return 1 ;; esac
            return 0 ;;
    esac
    return 1
}

cmd_survey() {
    local plugins configs leaf path state ex prose pe hi srv cop
    plugins='{}'
    if [ -f "$PLUGINS_FILE" ]; then
        plugins=$(jq -c '
            [(.plugins? // {}) | objects | to_entries[] | select(.key | endswith("@galdr"))
             | {name: (.key | sub("@galdr$"; "")),
                e: ([.value[]? | objects | select(.scope == "user")][0])}
             | select(.e != null)
             | {(.name): {version: .e.version, installPath: .e.installPath}}]
            | add // {}' "$PLUGINS_FILE" 2>/dev/null) || plugins='{}'
        [ -n "$plugins" ] || plugins='{}'
    fi
    configs='{}'
    for leaf in $LEAVES; do
        path=$(config_path "$leaf")
        resolve "$path"
        case $? in
            5) state=nix ;;
            0) if [ ! -e "$RESOLVED" ]; then state=missing
               elif json_ok "$RESOLVED"; then state=ok
               else state=unparseable; fi ;;
            *) state=unparseable ;;
        esac
        ex=$(example_of "$leaf")
        configs=$(jq -c --arg l "$leaf" --arg p "$path" --arg s "$state" --arg e "$ex" \
            '.[$l] = {path: $p, state: $s, example: (if $e == "" then null else $e end)}' <<<"$configs")
    done
    prose=$(config_path prose)
    pe=false; [ -e "$prose" ] && pe=true
    statusline_now
    hi=false; [ -n "$(plugin_field handoff installPath)" ] && hi=true
    srv=absent; plane_present && srv=present
    cop=false; command -v claude >/dev/null 2>&1 && cop=true
    jq -nc --argjson plugins "$plugins" --argjson configs "$configs" --arg pp "$prose" \
        --argjson pe "$pe" --arg sc "$SL_CMD" --arg so "$SL_OWNER" --arg ss "$SL_STATE" --argjson hi "$hi" \
        --arg srv "$srv" --argjson cop "$cop" '
        {plugins: $plugins, configs: $configs, prose: {path: $pp, exists: $pe},
         statusLine: {command: (if $sc == "" then null else $sc end), owner: $so, state: $ss},
         plane: {handoffInstalled: $hi, server: $srv}, claudeOnPath: $cop}'
}

cmd_begin() {
    local base=$STATE_HOME/galdr ts d n=1
    mkdirs "$base" || fail 1 "cannot make $base"
    ts=$(date -u +%Y%m%dT%H%M%SZ) || fail 1 "date failed"
    d=$base/setup-backup-$ts
    until (umask 077 && mkdir -- "$d") 2>/dev/null; do
        [ -e "$d" ] || fail 1 "cannot make $d"
        n=$((n + 1))
        [ "$n" -le 99 ] || fail 1 "too many backups in $base this second"
        d=$base/setup-backup-$ts-$n
    done
    chmod 700 "$d"
    jq -nc --arg b "$d" '{backup: $b}'
}

need_backup() {
    [ -n "$BACKUP" ] || usage "$CMD needs --backup <dir>, the directory begin printed"
    [ -d "$BACKUP" ] || fail 1 "$BACKUP is not a directory; run begin first"
    BACKUP=$(cd -P -- "$BACKUP" && pwd -P) || fail 1 "cannot enter $BACKUP"
}

# plane_present: the user-scope MCP server named plane exists.
plane_present() {
    [ -f "$CLAUDE_JSON" ] && jq -e '.mcpServers.plane? != null' "$CLAUDE_JSON" >/dev/null 2>&1
}

print_result() { jq -nc --arg p "$1" --argjson c "$2" '{path: $p, changed: $c}'; }

cmd_config() {
    local leaf=$1 answers=$2 example badkeys readme rows
    is_leaf "$leaf" || usage "$leaf is not a leaf with values (one of: $LEAVES)"
    need_backup
    { [ -f "$answers" ] && json_ok "$answers"; } || usage "$answers is not a file with one JSON object"
    example=$(example_of "$leaf")
    [ -n "$example" ] || fail 1 "$leaf is not installed for the user, so there is no config.example.json to check against; nothing written"
    # A key path the example lacks is an error, except one strictly under an
    # open key: a key path with a row "| `K` |" in the README.md beside the
    # example and an object as its value in the example, such as
    # handoff.workspaces or statusline.sshHosts. Without a README, no key is open.
    readme=${example%/*}/README.md
    rows='[]'
    if [ -f "$readme" ]; then
        # shellcheck disable=SC2016 # the backticks are the README's
        rows=$(jq -Rnc '[inputs | select(startswith("| `")) | .[3:]
            | index("` |") as $i | select($i != null) | .[:$i]]' "$readme") ||
            fail 1 "cannot read $readme"
    fi
    badkeys=$(jq -rn --slurpfile a "$answers" --slurpfile e "$example" --argjson rows "$rows" '
        $e[0] as $ex
        | [$ex | paths | select(all(.[]; type == "string"))] as $known
        | [$known[] | . as $p
            | select(any($rows[]; . == ($p | join(".")))
                and ($ex | getpath($p) | type) == "object")] as $open
        | def under($q): any($open[]; length < ($q | length) and . == $q[:length]);
          def bad($p):
            . as $x | keys_unsorted[] as $k | ($p + [$k]) as $q
            | if under($q) then empty
              elif any($known[]; . == $q) then
                  (if ($x[$k] | type) == "object" then $x[$k] | bad($q) else empty end)
              else $q end;
        [$a[0] | bad([]) | join(".")] | unique | join(", ")') ||
        fail 1 "cannot read $example"
    [ -z "$badkeys" ] || usage "$leaf: $example has no key $badkeys; nothing written"
    write_config "$leaf" "$answers"
    print_result "$CPATH" "$CHANGED"
}

# set_statusline <current>: the current settings with statusLine set.
set_statusline() {
    local cur=$1
    if [ -e "$cur" ]; then
        json_ok "$cur" || fail 1 "$SETTINGS stopped parsing while it was being written; nothing written"
    else
        cur=$WORK/empty.json
    fi
    jq --arg c "$NEW_COMMAND" '.statusLine = {type: "command", command: $c, padding: 0, refreshInterval: 60}' "$cur"
}

# make_link <target>: points LINK at <target> unless it does already; sets
# LINK_CHANGED. Replaced through a temporary link and mv -f, never ln -sfn.
make_link() {
    local dir=${LINK%/*} tmp
    LINK_CHANGED=false
    [ -L "$LINK" ] && [ "$(readlink "$LINK")" = "$1" ] && return 0
    [ -d "$LINK" ] && [ ! -L "$LINK" ] && fail 1 "$LINK is a directory; nothing written"
    mkdirs "$dir" || fail 1 "cannot make $dir"
    tmp=$dir/.statusline.sh.$$
    rm -f -- "$tmp"
    ln -s -- "$1" "$tmp" || fail 1 "cannot make a link in $dir"
    [ -L "$LINK" ] && [ -d "$LINK" ] && rm -f -- "$LINK"
    mv -f -- "$tmp" "$LINK" || { rm -f -- "$tmp"; fail 1 "cannot replace $LINK"; }
    LINK_CHANGED=true
}

cmd_statusline() {
    local ip target changed=false
    need_backup
    ip=$(plugin_field galdr installPath)
    [ -n "$ip" ] || fail 1 "galdr is not installed for the user in $PLUGINS_FILE; nothing written"
    target=$ip/statusline/statusline.sh
    [ -f "$target" ] || fail 1 "$target does not exist; nothing written"
    resolve_or_exit "$SETTINGS"
    if [ -e "$RESOLVED" ] && ! json_ok "$RESOLVED"; then
        fail 1 "$SETTINGS does not parse; fix it by hand and run setup again; nothing written"
    fi
    case $LINK in *\'*) fail 1 "the state path $LINK holds a single quote; nothing written" ;; esac
    make_link "$target"
    statusline_now
    if [ "$SL_OWNER" = foreign ] && [ "$REPLACE" != 1 ]; then
        fail 3 "statusLine in $SETTINGS runs something else ($SL_CMD); rerun with --replace to replace it"
    fi
    case $LINK in
        *[!A-Za-z0-9_./-]*) NEW_COMMAND="bash '$LINK'" ;;
        *) NEW_COMMAND="bash $LINK" ;;
    esac
    update_file "$SETTINGS" set_statusline
    if [ "$CHANGED" = true ] || [ "$LINK_CHANGED" = true ]; then changed=true; fi
    print_result "$SETTINGS" "$changed"
}

cmd_plane() {
    local url=$1 slug=$2 present=false server
    case $url in http://?* | https://?*) ;; *) usage "$url is not an http or https URL" ;; esac
    case $url in *[[:space:]\'\"\\\`\$]*) usage "the URL holds a space, a quote or a \$" ;; esac
    case $slug in "" | *[!A-Za-z0-9._-]*) usage "$slug is not a workspace slug" ;; esac
    need_backup
    [ -n "$(plugin_field handoff installPath)" ] ||
        fail 1 "handoff is not installed for the user in $PLUGINS_FILE; nothing written"
    plane_present && present=true
    if [ "$present" = true ] && [ "$REPLACE" != 1 ]; then
        fail 3 "an MCP server named plane exists already; rerun with --replace to replace it"
    fi
    jq -n --arg u "$url" '{plane: {mcpUrl: $u}}' >"$WORK/plane.json"
    write_config handoff "$WORK/plane.json"
    # The token stays the literal ${PLANE_API_TOKEN}; Claude Code expands it
    # when it connects.
    server=$(jq -nc --arg u "$url" --arg s "$slug" \
        '{type: "http", url: $u, headers: {Authorization: "Bearer ${PLANE_API_TOKEN}", "x-workspace-slug": $s}}')
    if ! command -v claude >/dev/null 2>&1; then
        printf 'setup: claude is not on the PATH; plane.mcpUrl is written, run the commands on stdout to add the server\n' >&2
        [ "$present" = true ] && printf 'claude mcp remove -s user plane\n'
        printf "claude mcp add-json -s user plane '%s'\n" "$server"
        exit 4
    fi
    if [ "$present" = true ]; then
        claude mcp remove -s user plane >&2 || fail 1 "claude mcp remove -s user plane failed"
    fi
    claude mcp add-json -s user plane "$server" >&2 || fail 1 "claude mcp add-json -s user plane failed"
    print_result "$CPATH" "$CHANGED"
}

# --- arguments -------------------------------------------------------------

CMD=${1:-}
[ $# -gt 0 ] && shift
BACKUP="" REPLACE=0 A1="" A2="" NPOS=0
while [ $# -gt 0 ]; do
    case $1 in
        --backup) [ $# -ge 2 ] || usage "--backup needs a directory"; BACKUP=$2; shift 2 ;;
        --backup=*) BACKUP=${1#--backup=}; shift ;;
        --replace) REPLACE=1; shift ;;
        -*) usage "unknown option $1" ;;
        *) NPOS=$((NPOS + 1))
           case $NPOS in 1) A1=$1 ;; 2) A2=$1 ;; *) usage "too many arguments" ;; esac
           shift ;;
    esac
done
case $CMD:$NPOS in
    survey:0) cmd_survey ;;
    begin:0) cmd_begin ;;
    config:2) cmd_config "$A1" "$A2" ;;
    statusline:0) cmd_statusline ;;
    plane:2) cmd_plane "$A1" "$A2" ;;
    *) usage ;;
esac
