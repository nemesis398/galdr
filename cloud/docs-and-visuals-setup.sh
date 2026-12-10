#!/bin/bash
# Setup script for the "Docs & Visuals" cloud environment.
#
# Runs as root on Ubuntu 24.04 before Claude Code starts; paste it into the
# environment's Setup script box (limit 64 KB). It holds no secret.
# Idempotent: every step checks for its result first. The names of failed steps
# go to /var/tmp/docs-and-visuals-setup.status ("ok" when none failed). Total run time must stay
# under about five minutes, or the environment is not cached.
#
# Needs network access "Limited" with package managers allowed, plus these
# extra allowed domains:
#   api.fontshare.com
#   cdn.fontshare.com
# (GitHub release hosts, npm, PyPI and storage.googleapis.com are already on
# the default allowlist.)

set -u
export DEBIAN_FRONTEND=noninteractive

PPTX_VERSION="1.0.2"
DOCBUILDER_VERSION="v10.0.0"
DOCBUILDER_SHA256="194f348429239fbcee4d1c29861550127885facdbb700706c7bb1429a21b33e4"
DOCBUILDER_URL="https://github.com/ONLYOFFICE/DocumentBuilder/releases/download/${DOCBUILDER_VERSION}/onlyoffice-documentbuilder-linux-x86_64.tar.xz"
DOCBUILDER_DIR="/opt/onlyoffice-documentbuilder"
FONT_DIR="/usr/local/share/fonts/general-sans"
FONT_URL="https://api.fontshare.com/v2/fonts/download/general-sans"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
FAILED=()
STATUS_FILE="/var/tmp/docs-and-visuals-setup.status"

log() { printf '[docs-and-visuals] %s\n' "$*"; }

install_base_packages() {
  local missing=()
  local pkg
  for pkg in curl ca-certificates unzip xz-utils fontconfig poppler-utils python3-pip librsvg2-bin; do
    dpkg -s "$pkg" >/dev/null 2>&1 || missing+=("$pkg")
  done
  [ "${#missing[@]}" -eq 0 ] && return 0
  apt-get update -qq && apt-get install -y -qq --no-install-recommends "${missing[@]}"
}

# shellcheck disable=SC2329 # called through run below
install_general_sans() {
  if ls "$FONT_DIR"/*.ttf >/dev/null 2>&1 || ls "$FONT_DIR"/*.otf >/dev/null 2>&1; then
    log "General Sans already installed"
    return 0
  fi
  local zip="$WORK/general-sans.zip" out="$WORK/general-sans"
  timeout 240 curl -fsSL --retry 3 --max-time 120 -L -o "$zip" "$FONT_URL" || return 1
  mkdir -p "$out" "$FONT_DIR"
  unzip -q -o "$zip" -d "$out" || return 1
  # Static TTF files only; the variable fonts are not needed.
  find "$out" -type f \( -iname '*.ttf' -o -iname '*.otf' \) -path '*static*' -exec cp {} "$FONT_DIR"/ \;
  if ! ls "$FONT_DIR"/* >/dev/null 2>&1; then
    find "$out" -type f \( -iname '*.ttf' -o -iname '*.otf' \) -exec cp {} "$FONT_DIR"/ \;
  fi
  ls "$FONT_DIR"/* >/dev/null 2>&1 || return 1
  fc-cache -f "$FONT_DIR" >/dev/null 2>&1
}

# shellcheck disable=SC2329 # called through run below
install_python_pptx() {
  python3 -c 'import pptx' 2>/dev/null && { log "python-pptx already installed"; return 0; }
  timeout 240 python3 -m pip install --quiet --break-system-packages "python-pptx==${PPTX_VERSION}"
}

# shellcheck disable=SC2329 # called through run below
install_document_builder() {
  if [ -x "$DOCBUILDER_DIR/docbuilder" ]; then
    log "Document Builder already installed"
    return 0
  fi
  local archive="$WORK/docbuilder.tar.xz" out="$WORK/docbuilder"
  timeout 240 curl -fsSL --retry 3 --max-time 240 -L -o "$archive" "$DOCBUILDER_URL" || return 1
  echo "$DOCBUILDER_SHA256  $archive" | sha256sum -c --status - || { log "Document Builder sha256 mismatch"; return 1; }
  mkdir -p "$out" && tar -xJf "$archive" -C "$out" || return 1
  # The archive unpacks to opt/onlyoffice/documentbuilder/ (binary, libraries, fonts).
  local bin
  bin="$(find "$out" -type f -name docbuilder | head -n 1)"
  [ -n "$bin" ] || return 1
  rm -rf "$DOCBUILDER_DIR"
  mv "$(dirname "$bin")" "$DOCBUILDER_DIR" || return 1
  bin="$DOCBUILDER_DIR/docbuilder"
  chmod +x "$bin"
  # The binary finds its libraries next to itself, so a wrapper sets the path.
  cat > /usr/local/bin/docbuilder <<WRAP
#!/bin/sh
D="$(dirname "$bin")"
export LD_LIBRARY_PATH="\$D\${LD_LIBRARY_PATH:+:\$LD_LIBRARY_PATH}"
exec "\$D/docbuilder" "\$@"
WRAP
  chmod +x /usr/local/bin/docbuilder
}

# shellcheck disable=SC2329 # called through run below
install_headless_chromium() {
  # Cloud sessions ship Chrome for Testing at /usr/bin/google-chrome.
  local c
  for c in "${CHROME_PATH:-}" /usr/bin/google-chrome /usr/bin/chromium /usr/bin/chromium-browser /opt/chrome/chrome; do
    [ -n "$c" ] && [ -x "$c" ] && { log "browser present: $c"; return 0; }
  done
  log "no Chrome found; this image should ship /usr/bin/google-chrome"
  return 1
}

install_base_packages || { log "base packages failed"; FAILED+=(base); }

# The downloads are independent; run them side by side.
run() { local name="$1"; shift; "$@" || { log "$name failed"; touch "$WORK/failed.$name"; }; }
run general-sans install_general_sans &
run python-pptx install_python_pptx &
run document-builder install_document_builder &
run chromium install_headless_chromium &
wait

for f in "$WORK"/failed.*; do [ -e "$f" ] && FAILED+=("${f##*/failed.}"); done
# The status file outlives the run; read it in a session to see what failed.
if [ "${#FAILED[@]}" -gt 0 ]; then
  printf 'failed: %s\n' "${FAILED[*]}" > "$STATUS_FILE"
else
  echo ok > "$STATUS_FILE"
fi
if [ "${#FAILED[@]}" -gt 0 ]; then
  log "finished with failures: ${FAILED[*]}"
else
  log "finished, everything installed"
fi
# A failed optional install must not stop the session from starting.
exit 0
