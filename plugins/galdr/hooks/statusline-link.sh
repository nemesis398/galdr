#!/usr/bin/env bash
# statusline-link.sh: SessionStart hook (the plugin's README). Keeps
# ${XDG_STATE_HOME:-~/.local/state}/galdr/statusline.sh a symbolic link to
# statusline/statusline.sh of the plugin version that runs this session.
#
# Why: the install directory carries the plugin's version, so a statusLine
# that names it goes blank without an error after an update. A statusLine
# that names this link keeps working, because the first session after the
# update renews the link. /galdr:setup makes the same link for the first time
# and points the setting at it.
#
# The link is replaced when it is missing, dangling or points elsewhere: a
# temporary link beside it, then mv -f over it, so a status line rendering at
# that moment sees the old link or the new one, never none. A link that is
# right already is left alone, mtime and all. It reads no input, prints
# nothing and exits 0 whatever happens, so it never fails a session. It runs
# under macOS's /bin/bash 3.2 too, with ln, mv, mkdir, rm and readlink.
#
# An XDG_STATE_HOME that is not an absolute path counts as unset. The plugin
# root is CLAUDE_PLUGIN_ROOT, else the directory above this script.

root=${CLAUDE_PLUGIN_ROOT:-}
case $root in
    /*) ;;
    *)
        here=${BASH_SOURCE[0]%/*}
        [ "$here" = "${BASH_SOURCE[0]}" ] && here=.
        root=$(cd -P -- "$here/.." 2>/dev/null && pwd -P) || exit 0
        ;;
esac
target=$root/statusline/statusline.sh
[ -f "$target" ] || exit 0

state=${XDG_STATE_HOME:-}
case $state in
    /*) ;;
    *)
        [ -n "${HOME:-}" ] || exit 0
        state=$HOME/.local/state
        ;;
esac
dir=$state/galdr
link=$dir/statusline.sh

{ [ -d "$dir" ] || mkdir -p -- "$dir"; } 2>/dev/null || exit 0

if [ -L "$link" ]; then
    [ "$(readlink -- "$link" 2>/dev/null)" = "$target" ] && exit 0
    # mv onto a link to a directory would move into that directory.
    [ -d "$link" ] && { rm -f -- "$link" 2>/dev/null || exit 0; }
elif [ -d "$link" ]; then
    # A real directory in the link's place is not this hook's to remove.
    exit 0
fi

tmp=$dir/.statusline.sh.$$
rm -f -- "$tmp" 2>/dev/null
if ln -s -- "$target" "$tmp" 2>/dev/null; then
    mv -f -- "$tmp" "$link" 2>/dev/null || rm -f -- "$tmp" 2>/dev/null
fi
exit 0
