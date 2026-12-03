#!/usr/bin/env bash
# Builds a release binary and wraps it into build/MacIsland.app.
set -euo pipefail

cd "$(dirname "$0")/.."
swift build -c release

APP=build/MacIsland.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$(swift build -c release --show-bin-path)/MacIsland" "$APP/Contents/MacOS/MacIsland"
mkdir -p "$APP/Contents/Resources"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# The app connects itself to Claude Code on first launch with these.
cp scripts/island-hook.sh scripts/island-statusline.sh scripts/install-hooks.sh "$APP/Contents/Resources/"
chmod +x "$APP/Contents/Resources/"*.sh
# The VS Code helper that picks the right integrated terminal, packed as a .vsix (a zip).
VSIX_DIR=$(mktemp -d)
mkdir -p "$VSIX_DIR/extension"
cp vscode-extension/package.json vscode-extension/extension.js "$VSIX_DIR/extension/"
cp vscode-extension/extension.vsixmanifest "vscode-extension/[Content_Types].xml" "$VSIX_DIR/"
(cd "$VSIX_DIR" && zip -qrX "$OLDPWD/$APP/Contents/Resources/mac-island-terminals.vsix" .)
rm -rf "$VSIX_DIR"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>MacIsland</string>
    <key>CFBundleIdentifier</key><string>com.fufic123.macisland</string>
    <key>CFBundleExecutable</key><string>MacIsland</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.3.30</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleDisplayName</key><string>Mac Island</string>
    <key>CFBundleVersion</key><string>30</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>LSUIElement</key><true/>
    <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
    <key>NSAppleEventsUsageDescription</key><string>Mac Island switches to the terminal tab running the Claude session you click.</string>
</dict>
</plist>
PLIST

# Plain permissions and no extended attributes or ACLs, so copying the app (Finder drag from the
# DMG, the updater, replacing an older copy) never needs anyone else's rights. Checked by
# scripts/check-bundle.sh.
xattr -cr "$APP"
chmod -R -N "$APP" 2>/dev/null || true
chmod -R u+rwX,go+rX,go-w,-s,-t "$APP"

# A stable identity (scripts/make-signing-identity.sh) keeps granted permissions across rebuilds;
# an ad-hoc signature changes with every build, so macOS treats each build as a new app.
IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/MacIsland Local Signing/ {print $2; exit}')
codesign --force --sign "${IDENTITY:--}" "$APP" >/dev/null
[ -n "$IDENTITY" ] || echo "Signed ad-hoc; run scripts/make-signing-identity.sh once so permissions survive rebuilds."
./scripts/check-bundle.sh "$APP"
echo "Built $APP"
