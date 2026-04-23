#!/bin/zsh

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
OUT_DIR="$ROOT_DIR/build"
MODULE_CACHE_DIR="$ROOT_DIR/.module-cache"
ASSETS_DIR="$ROOT_DIR/assets"
APP_NAME="CPA menubar"
EXECUTABLE_NAME="CPAMenubar"
APP_DIR="$OUT_DIR/$APP_NAME.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
MASTER_ICON="$ASSETS_DIR/AppIcon.png"
BUNDLED_BINARY="$RESOURCES_DIR/cli-proxy-api"
BUNDLED_STATIC_DIR="$RESOURCES_DIR/static"
STATIC_ASSETS_DIR="$ASSETS_DIR/static"
STATUS_ICON_FILL="$ASSETS_DIR/dashboard-3-fill.png"
STATUS_ICON_LINE="$ASSETS_DIR/dashboard-3-line.png"
RELEASE_METADATA="$RESOURCES_DIR/release-metadata.json"
RELEASE_URL="${CPA_RELEASE_URL:-https://github.com/router-for-me/CLIProxyAPI/releases/download/v6.9.34/CLIProxyAPI_6.9.34_darwin_arm64.tar.gz}"
RELEASE_TAG="$(basename "$(dirname "$RELEASE_URL")")"
RELEASE_ARCHIVE="$OUT_DIR/$(basename "$RELEASE_URL")"
RELEASE_EXTRACT_DIR="$OUT_DIR/release-extract"

if [[ -d "$APP_DIR" ]]; then
  mv "$APP_DIR" "$OUT_DIR/$APP_NAME.app.old.$(date +%s)" 2>/dev/null || true
fi
mkdir -p "$OUT_DIR" "$MODULE_CACHE_DIR" "$MACOS_DIR" "$RESOURCES_DIR"

if [[ ! -f "$MASTER_ICON" ]]; then
  env CLANG_MODULE_CACHE_PATH="$MODULE_CACHE_DIR" SWIFT_MODULE_CACHE_PATH="$MODULE_CACHE_DIR" xcrun swift \
    "$ROOT_DIR/IconGenerator.swift" "$OUT_DIR" 1024 >/dev/null
  mkdir -p "$ASSETS_DIR"
  cp "$OUT_DIR/icon_1024x1024.png" "$MASTER_ICON"
fi
cp "$MASTER_ICON" "$RESOURCES_DIR/AppIcon.png"
cp "$STATUS_ICON_FILL" "$RESOURCES_DIR/dashboard-3-fill.png"
cp "$STATUS_ICON_LINE" "$RESOURCES_DIR/dashboard-3-line.png"

cat > "$RELEASE_METADATA" <<EOF
{"tag":"$RELEASE_TAG","commit":"release","assetName":"$(basename "$RELEASE_URL")","downloadedAt":null}
EOF

rm -rf "$RELEASE_EXTRACT_DIR"
mkdir -p "$RELEASE_EXTRACT_DIR"
curl -L "$RELEASE_URL" -o "$RELEASE_ARCHIVE"
tar -xzf "$RELEASE_ARCHIVE" -C "$RELEASE_EXTRACT_DIR"
cp "$RELEASE_EXTRACT_DIR/cli-proxy-api" "$BUNDLED_BINARY"
chmod +x "$BUNDLED_BINARY"
rm -rf "$BUNDLED_STATIC_DIR"
cp -R "$STATIC_ASSETS_DIR" "$BUNDLED_STATIC_DIR"

env CLANG_MODULE_CACHE_PATH="$MODULE_CACHE_DIR" SWIFT_MODULE_CACHE_PATH="$MODULE_CACHE_DIR" xcrun swiftc \
  -O \
  -framework AppKit \
  -framework ServiceManagement \
  -framework UserNotifications \
  "$ROOT_DIR/CLIProxyStatusBar.swift" \
  -o "$MACOS_DIR/$EXECUTABLE_NAME"

cat > "$CONTENTS_DIR/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleExecutable</key>
  <string>CPAMenubar</string>
  <key>CFBundleIdentifier</key>
  <string>com.codeincd.cpa-menubar</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleName</key>
  <string>CPA menubar</string>
  <key>CFBundleDisplayName</key>
  <string>CPA menubar</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>1.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>13.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
PLIST

env CLANG_MODULE_CACHE_PATH="$MODULE_CACHE_DIR" SWIFT_MODULE_CACHE_PATH="$MODULE_CACHE_DIR" xcrun swift \
  "$ROOT_DIR/SetBundleIcon.swift" "$APP_DIR" "$MASTER_ICON" >/dev/null 2>&1 || true
codesign --force --deep --sign - "$APP_DIR" >/dev/null 2>&1 || true

echo "$APP_DIR"
