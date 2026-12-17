#!/bin/sh
# check-vendored.sh <copy>: checks a vendored copy of agent-hook-shim against
# the canonical sha256 for the version its header names.
#
# A vendored copy is the canonical shim, unchanged, with its header line:
#   # agent-hook-shim v<N>, canonical: galdr/plugins/galdr/shim
# The table below holds the sha256 of each canonical version. Exits 0 when the
# copy's sha256 equals the table entry for its version, 1 when it differs or
# the header is missing or names an unknown version, 2 on a usage error.

set -u

if [ $# -ne 1 ]; then
    printf 'usage: check-vendored.sh <copy>\n' >&2
    exit 2
fi
copy=$1
if [ ! -f "$copy" ]; then
    printf 'check-vendored: %s: no such file\n' "$copy" >&2
    exit 1
fi

# Canonical sha256 by version. Add a row when the shim changes.
canonical_sha() {
    case $1 in
        1) printf '%s\n' 'd115763664e707327b86a129defdbdd30649ca0fbe99f215d9dfcb9e83c5b899' ;;
        2) printf '%s\n' '8e1dc5572020daf71a52ceb4aa7fb351d630e91580aa106ba04c68f6504e3982' ;;
        *) return 1 ;;
    esac
}

sha256_file() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print $1}'
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" | awk '{print $1}'
    elif command -v openssl >/dev/null 2>&1; then
        openssl dgst -sha256 "$1" | awk '{print $NF}'
    else
        printf 'check-vendored: no sha256 tool on PATH\n' >&2
        return 1
    fi
}

header=$(sed -n '1,5s/^# agent-hook-shim v\([0-9][0-9]*\), canonical: galdr\/plugins\/galdr\/shim$/\1/p' \
    "$copy" | sed -n '1p')
if [ -z "$header" ]; then
    printf 'check-vendored: %s: no agent-hook-shim version header\n' "$copy" >&2
    exit 1
fi

if ! expected=$(canonical_sha "$header"); then
    printf 'check-vendored: %s: unknown version %s\n' "$copy" "$header" >&2
    exit 1
fi

if ! actual=$(sha256_file "$copy"); then
    exit 1
fi
if [ "$actual" != "$expected" ]; then
    printf 'check-vendored: %s: v%s differs from canonical (expected %s, got %s)\n' \
        "$copy" "$header" "$expected" "$actual" >&2
    exit 1
fi
exit 0
