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
# jq for the hooks and status line, so they work on a Mac without one (macOS 14 has none built in)
# and whatever PATH Claude Code runs with: the official jqlang release (MIT), pinned by checksum,
# both architectures in one file. Downloaded once into build/vendor.
JQ_VERSION=1.8.2
JQ_SHA_ARM64=2d75340ba57a4b4b4c8708a21c2dc8e958a48aaa8bba13b27f77f6e4c0eca07e
JQ_SHA_AMD64=e94b266e3c26690550006abe63152b782280f4e14374accdf04cbde844f00bc0
JQ_CACHE="build/vendor/jq-$JQ_VERSION"
mkdir -p "$JQ_CACHE"
for arch in arm64 amd64; do
  file="$JQ_CACHE/jq-macos-$arch"
  want=$([ "$arch" = arm64 ] && echo "$JQ_SHA_ARM64" || echo "$JQ_SHA_AMD64")
  if [ ! -f "$file" ] || [ "$(shasum -a 256 "$file" | cut -d' ' -f1)" != "$want" ]; then
    curl -fsSL "https://github.com/jqlang/jq/releases/download/jq-$JQ_VERSION/jq-macos-$arch" -o "$file.part"
    [ "$(shasum -a 256 "$file.part" | cut -d' ' -f1)" = "$want" ] || { rm -f "$file.part"; echo "jq-macos-$arch: checksum mismatch" >&2; exit 1; }
    mv -f "$file.part" "$file"
  fi
done
mkdir -p "$APP/Contents/Helpers"
lipo -create "$JQ_CACHE/jq-macos-arm64" "$JQ_CACHE/jq-macos-amd64" -output "$APP/Contents/Helpers/jq"
chmod 755 "$APP/Contents/Helpers/jq"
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
    <key>CFBundleShortVersionString</key><string>0.3.31</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleDisplayName</key><string>Mac Island</string>
    <key>CFBundleVersion</key><string>31</string>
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
# Nested code first: the bundled jq gets its own signature, then the app seals it.
codesign --force --sign "${IDENTITY:--}" "$APP/Contents/Helpers/jq" >/dev/null
codesign --force --sign "${IDENTITY:--}" "$APP" >/dev/null
[ -n "$IDENTITY" ] || echo "Signed ad-hoc; run scripts/make-signing-identity.sh once so permissions survive rebuilds."
./scripts/check-bundle.sh "$APP"
echo "Built $APP"
