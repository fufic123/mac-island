#!/usr/bin/env bash
# Builds the app and publishes it as a GitHub release: ./scripts/release.sh v0.2.0
set -euo pipefail
cd "$(dirname "$0")/.."
TAG=${1:?usage: release.sh <tag>}

# Never release with a failing check (the idle-state suite among them).
swift run IslandCoreChecks | grep -v '^✔' || { echo "IslandCoreChecks failed: not releasing" >&2; exit 1; }
./scripts/bundle.sh
rm -f build/MacIsland.zip
ditto -c -k --keepParent build/MacIsland.app build/MacIsland.zip
# The DMG is for the download button (drag to Applications); the zip is for scripts/install.sh.
./scripts/make-dmg.sh
gh release create "$TAG" build/MacIsland.dmg build/MacIsland.zip --title "Mac Island $TAG" --generate-notes
