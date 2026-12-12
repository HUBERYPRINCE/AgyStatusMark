#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_BUNDLE="${ROOT_DIR}/AgyStatusMarkHUD.app"
MACOS_DIR="${APP_BUNDLE}/Contents/MacOS"
PLUGIN_SRC="${ROOT_DIR}/plugin"
PLUGIN_DEST="${HOME}/.gemini/config/plugins/agy-status-mark"

echo "[1/3] Compiling native Swift Status-Mark HUD..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}"
cp "${ROOT_DIR}/Info.plist" "${APP_BUNDLE}/Contents/Info.plist"

swiftc -O \
  -target "$(uname -m)-apple-macos13.0" \
  -framework Cocoa \
  -framework ApplicationServices \
  -framework QuartzCore \
  -lsqlite3 \
  "${ROOT_DIR}/src/Models.swift" \
  "${ROOT_DIR}/src/WindowTracker.swift" \
  "${ROOT_DIR}/src/ConversationSwitcher.swift" \
  "${ROOT_DIR}/src/StatusMarkViews.swift" \
  "${ROOT_DIR}/src/ReadOnlyDBFallback.swift" \
  "${ROOT_DIR}/src/AppDelegate.swift" \
  "${ROOT_DIR}/src/main.swift" \
  -o "${MACOS_DIR}/AgyStatusMarkHUD"

codesign --force --deep --sign - "${APP_BUNDLE}" >/dev/null 2>&1 || true

echo "[2/3] Installing Antigravity plugin -> ${PLUGIN_DEST} ..."
mkdir -p "${PLUGIN_DEST}/sidecars/hud/bin"
rsync -a --delete --exclude 'sidecars/hud/bin' "${PLUGIN_SRC}/" "${PLUGIN_DEST}/"
rm -rf "${PLUGIN_DEST}/sidecars/hud/bin/AgyStatusMarkHUD.app"
cp -R "${APP_BUNDLE}" "${PLUGIN_DEST}/sidecars/hud/bin/AgyStatusMarkHUD.app"
cp "${ROOT_DIR}/README.md" "${PLUGIN_DEST}/README.md"

echo "[3/3] Build & plugin sync complete!"
if [[ "${1:-}" == "--demo" ]]; then
  echo "Triggering top-left Status-Mark demo preview..."
  if pgrep -x "AgyStatusMarkHUD" >/dev/null 2>&1; then
    "${PLUGIN_DEST}/sidecars/hud/bin/AgyStatusMarkHUD.app/Contents/MacOS/AgyStatusMarkHUD" --trigger-demo
  else
    nohup "${PLUGIN_DEST}/sidecars/hud/bin/AgyStatusMarkHUD.app/Contents/MacOS/AgyStatusMarkHUD" --demo >/dev/null 2>&1 &
  fi
fi
