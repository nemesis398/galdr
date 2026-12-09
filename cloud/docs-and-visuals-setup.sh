#!/bin/bash
# Setup script for the "Docs & Visuals" cloud environment.
#
# Runs as root on Ubuntu 24.04 before Claude Code starts; paste it into the
# environment's Setup script box (limit 64 KB). It holds no secret.
# Idempotent: every step checks for its result first. Total run time must stay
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

DOCBUILDER_VERSION="v10.0.0"
DOCBUILDER_SHA256="194f348429239fbcee4d1c29861550127885facdbb700706c7bb1429a21b33e4"
DOCBUILDER_URL="https://github.com/ONLYOFFICE/DocumentBuilder/releases/download/${DOCBUILDER_VERSION}/onlyoffice-documentbuilder-linux-x86_64.tar.xz"
DOCBUILDER_DIR="/opt/onlyoffice-documentbuilder"
FONT_DIR="/usr/local/share/fonts/general-sans"
FONT_URL="https://api.fontshare.com/v2/fonts/download/general-sans"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
FAILED=()

log() { printf '[docs-and-visuals] %s\n' "$*"; }

install_base_packages() {
  local missing=()
  local pkg
  for pkg in curl ca-certificates unzip xz-utils fontconfig poppler-utils python3-pip; do
    dpkg -s "$pkg" >/dev/null 2>&1 || missing+=("$pkg")
  done
  [ "${#missing[@]}" -eq 0 ] && return 0
  apt-get update -qq && apt-get install -y -qq --no-install-recommends "${missing[@]}"
}

install_general_sans() {
  if ls "$FONT_DIR"/*.ttf >/dev/null 2>&1 || ls "$FONT_DIR"/*.otf >/dev/null 2>&1; then
    log "General Sans already installed"
    return 0
  fi
  local zip="$WORK/general-sans.zip" out="$WORK/general-sans"
  curl -fsSL --retry 3 --max-time 120 -L -o "$zip" "$FONT_URL" || return 1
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

install_python_pptx() {
  python3 -c 'import pptx' 2>/dev/null && { log "python-pptx already installed"; return 0; }
  pip install --quiet --break-system-packages python-pptx 2>/dev/null \
    || pip install --quiet python-pptx
}

install_document_builder() {
  if [ -x "$DOCBUILDER_DIR/docbuilder" ]; then
    log "Document Builder already installed"
    return 0
  fi
  local archive="$WORK/docbuilder.tar.xz" out="$WORK/docbuilder"
  curl -fsSL --retry 3 --max-time 240 -L -o "$archive" "$DOCBUILDER_URL" || return 1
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

# TODO(D2): D2 picks the Excalidraw renderer (the diagram skill in galdr).
# Replace this placeholder with that renderer's install commands, for example
# an npm package or a pinned release, and keep it idempotent.
install_excalidraw_renderer() {
  log "Excalidraw renderer: not chosen yet (TODO D2), skipped"
  return 0
}

install_headless_chromium() {
  # Cloud sessions ship Chrome for Testing at /usr/bin/google-chrome.
  local c
  for c in "${CHROME_PATH:-}" /usr/bin/google-chrome /usr/bin/chromium /usr/bin/chromium-browser /opt/chrome/chrome; do
    [ -n "$c" ] && [ -x "$c" ] && { log "browser present: $c"; return 0; }
  done
  # Ubuntu's chromium package is a snap stub, so fetch Chrome for Testing.
  command -v npx >/dev/null 2>&1 || apt-get install -y -qq --no-install-recommends nodejs npm || return 1
  apt-get install -y -qq --no-install-recommends \
    libnss3 libatk1.0-0t64 libatk-bridge2.0-0t64 libcups2t64 libdrm2 libgbm1 \
    libxkbcommon0 libxcomposite1 libxdamage1 libxfixes3 libxrandr2 libasound2t64 \
    libpango-1.0-0 libcairo2 libxshmfence1 || true
  mkdir -p /opt/chrome-install
  ( cd /opt/chrome-install && npx --yes @puppeteer/browsers@2.3.0 install chrome@stable --path /opt/chrome-install ) || return 1
  local bin
  bin="$(find /opt/chrome-install -type f -name chrome | head -n 1)"
  [ -n "$bin" ] || return 1
  ln -sf "$bin" /usr/local/bin/google-chrome
}

install_base_packages || { log "base packages failed"; FAILED+=(base); }

# The downloads are independent; run them side by side.
run() { local name="$1"; shift; "$@" || { log "$name failed"; touch "$WORK/failed.$name"; }; }
run general-sans install_general_sans &
run python-pptx install_python_pptx &
run document-builder install_document_builder &
run excalidraw install_excalidraw_renderer &
run chromium install_headless_chromium &
wait

for f in "$WORK"/failed.*; do [ -e "$f" ] && FAILED+=("${f##*/failed.}"); done
if [ "${#FAILED[@]}" -gt 0 ]; then
  log "finished with failures: ${FAILED[*]}"
else
  log "finished, everything installed"
fi
# A failed optional install must not stop the session from starting.
exit 0
