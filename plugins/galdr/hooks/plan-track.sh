#!/usr/bin/env bash
# plan-track.sh: PostToolUse hook for Edit, Write and Bash, and
# PostToolUseFailure hook for Bash (the plugin's README; hooks.json wires
# it). When a session changes a plan, it records which one, so the status
# line can print the plan and its progress next to the branch.
#
# Why: a long session drifts from plan to plan, and the frontmatter's
# progress is what says how far the current one is. The status line runs
# after every message and may start no process but jq, so it cannot search
# the transcript for the plan. This hook writes the answer where the status
# line reads it with `read`.
#
# A plan is a *.md file directly in the directory the config key plans.dir
# names (an absolute path), read from the file GALDR_CONFIG names, else from
# ${XDG_CONFIG_HOME:-~/.config}/galdr/config.json. Without the key, nothing
# is recorded. A split plan is a folder in plans.dir: its hub is
# <slug>/<slug>.md, its parts are <slug>/<slug> – <section>.md, and a part
# split deeper is a folder <slug>/<slug> – <section>/ whose own notes are
# named after it the same way. An edit of the hub or of any of its parts
# records the hub, because the hub's progress counts all of them; a part
# whose hub is missing or a symbolic link records nothing. The record is one
# line, the plan's absolute path, in
#
#   ${XDG_STATE_HOME:-~/.local/state}/galdr/plan/<session id>
#
# written to a temp file in the same directory and moved over the old one,
# so the status line never reads half a line. Each write also deletes the
# state files that have not been written for 30 days: their sessions are
# long over.
#
# A Bash call names no file. For one, the plan is the newest file that the
# command names and that changed since the call started. "Names" means that
# the command holds the plan's file name without .md, or the name of a split
# plan's folder; that keeps out a plan another session writes meanwhile, and
# "changed" keeps out one that is only read. A name the shell puts together
# (a glob, a script's own list) is not seen, nor is what a background command
# writes after the call returned. The start is now less the input's
# duration_ms, in whole seconds and two more for the way to this hook;
# without duration_ms nothing is recorded. A call that fails can have changed
# the plan before, hence PostToolUseFailure. The hook runs after every Bash
# call, so a command that names no plan costs one jq and a few globs.
#
# The session id and the file path come from the hook input and are not
# trusted. The id is cleaned to [A-Za-z0-9-], the way the status line cleans
# it, so the state file is always a plain name in galdr/plan/; an id with
# nothing left writes nothing. The path must be absolute, name an existing
# regular file that is no symbolic link, and its directory must be plans.dir,
# or a hub's folder in it, once both are resolved with `cd -P` (a builtin, so
# no readlink -f, which macOS lacks): `..`, a symlinked parent and a trailing
# slash all compare as the directories they lead to, so a hub folder that
# links outside plans.dir is no hub folder. A path or a plans.dir with a control
# character in it is no path. The path recorded is the resolved one.
#
# Fails open on everything: no jq, input or config that does not parse, an
# unwritable state directory. It prints nothing and exits 0, and below bash 4
# it does nothing.
#
# Tests: tests/plan-track.test.sh, run with bash and no arguments.

[ "${BASH_VERSINFO[0]:-0}" -ge 4 ] 2>/dev/null || exit 0
command -v jq >/dev/null || exit 0
unset CDPATH

state=${XDG_STATE_HOME:-${HOME:-/nonexistent}/.local/state}/galdr/plan
[[ $state == /* ]] || exit 0
values=${GALDR_CONFIG:-${XDG_CONFIG_HOME:-${HOME:-/nonexistent}/.config}/galdr/config.json}
[[ -f $values && -r $values ]] || values=/dev/null

# One line: the cleaned session id, the file path, plans.dir, duration_ms and
# the command, each led by _ so an empty one keeps its place when read splits
# on the tabs. A path that is no string, or holds a control character (a tab
# among them), is empty. In the command, control characters become spaces and
# backslashes go, so a name with an escaped space is still found.
# The jq variable $values must reach jq unexpanded.
# shellcheck disable=SC2016
prog='
def path: strings | select(test("[[:cntrl:]]") | not);
def line: strings | explode
    | map(select(. != 92) | if . < 32 or . == 127 then 32 else . end) | implode;
(try input catch null) as $in
| [($in | (.session_id? | strings) // "" | gsub("[^A-Za-z0-9-]"; "")),
   ($in | (.tool_input?.file_path? | path) // ""),
   (($values | try fromjson catch null) | (objects | .plans? | objects | .dir? | path) // ""),
   ($in | (.duration_ms? | numbers | floor | tostring) // ""),
   ($in | (.tool_input?.command? | line) // "")]
| map("_" + .) | join("\t")'
IFS=$'\t' read -r sid file dir ms cmd <<<"$(jq -nr --rawfile values "$values" "$prog" 2>/dev/null)"
sid=${sid#_} file=${file#_} dir=${dir#_} ms=${ms#_} cmd=${cmd#_}

[[ -n $sid && $dir == /* ]] || exit 0
cd -P -- "$dir" 2>/dev/null || exit 0
dir=$PWD

# plan_of <file>: sets $plan to the plan the file is or belongs to, or fails.
plan_of() {
    local base=${1##*/} parent=${1%/*} slug up top above hubdir
    [[ $base == ?*.md && -f $1 && ! -L $1 ]] || return 1
    cd -P -- "${parent:-/}" 2>/dev/null || return 1
    parent=$PWD

    # Directly in plans.dir, the file is the plan. One folder down, the
    # folder is the hub's (slug is top); two down, it is a part's folder in
    # the hub's, named "<top> – <section>". Either way the file is that
    # folder's own note or one of its parts, and the plan is the hub.
    if [[ $parent == "$dir" ]]; then
        plan=${parent%/}/$base
        return 0
    fi
    slug=${parent##*/} up=${parent%/*}
    if [[ ${up:-/} == "$dir" ]]; then
        top=$slug hubdir=$parent
    else
        top=${up##*/} above=${up%/*}
        [[ ${above:-/} == "$dir" && $slug == "$top – "?* ]] || return 1
        hubdir=$up
    fi
    [[ $base == "$slug.md" || $base == "$slug – "?*.md ]] || return 1
    [[ -f $hubdir/$top.md && ! -L $hubdir/$top.md ]] && plan=$hubdir/$top.md
}

# changed_plan: sets $plan to the newest plan that $cmd names and that
# changed in the last $ms milliseconds, or fails.
changed_plan() {
    local named=() f name start newest=""
    [[ -n $cmd && $ms =~ ^[0-9]{1,10}$ ]] || return 1
    shopt -s nullglob
    for f in "${dir%/}"/*; do
        name=${f##*/}
        [[ $cmd == *"${name%.md}"* ]] || continue
        if [[ -d $f ]]; then named+=("$f"/*.md "$f"/*/*.md); else named+=("$f"); fi
    done
    ((${#named[@]})) || return 1

    # find compares the times: bash reads none, and stat differs between GNU
    # and BSD. In UTC, so the hour a clock is set back is not read twice.
    printf -v start '%(%s)T' -1 2>/dev/null || return 1
    TZ=UTC0 printf -v start '%(%Y-%m-%d %H:%M:%S)T' "$((start - (ms + 999) / 1000 - 2))"
    while IFS= read -r -d '' f; do
        [[ -z $newest || $f -nt $newest ]] && plan_of "$f" && newest=$f
    done < <(TZ=UTC0 find "${named[@]}" -maxdepth 0 -type f -newermt "$start" -print0 2>/dev/null)
    [[ -n $newest ]]
}

if [[ $file == /* ]]; then plan_of "$file"; else changed_plan; fi || exit 0

# The braces come first so the shell's own "no such file" goes to /dev/null
# too: a redirection is opened before a later 2> takes effect.
tmp=$state/.$sid.$$
if { [[ -d $state ]] || mkdir -p -- "$state"; } 2>/dev/null \
    && { printf '%s\n' "$plan" >"$tmp"; } 2>/dev/null; then
    mv -f -- "$tmp" "$state/$sid" 2>/dev/null
    find "$state" -maxdepth 1 -type f -mtime +30 -delete 2>/dev/null
fi
rm -f -- "$tmp" 2>/dev/null
exit 0
