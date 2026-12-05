#!/usr/bin/env bash
# Checks that an app bundle (or the one inside a DMG) copies anywhere without anyone else's
# rights: owned by the builder (not root), plain modes (no setuid/setgid/sticky, nothing
# group/world-writable), no ACLs, no extended attributes, a valid signature, a universal signed jq
# for the hooks; and for a DMG, a compressed read-only image whose Applications link points at
# /Applications.
#   scripts/check-bundle.sh build/MacIsland.app
#   scripts/check-bundle.sh --dmg build/MacIsland.dmg
set -euo pipefail

fail=0
bad() { echo "check-bundle: $*" >&2; fail=1; }

check_app() {
  local app=$1 owner=${2:-}
  [ -d "$app/Contents/MacOS" ] || { bad "$app is not an app bundle"; return; }
  # Owner: the builder for a built app; ownership isn't recorded on the DMG (mounted noowners).
  if [ -n "$owner" ]; then
    local others
    others=$(find "$app" ! -user "$owner" -print | head -3)
    [ -z "$others" ] || bad "not owned by $owner: $others"
  fi
  local odd
  odd=$(find "$app" \( -perm -4000 -o -perm -2000 -o -perm -1000 -o -perm -0020 -o -perm -0002 \) -print | head -3)
  [ -z "$odd" ] || bad "setuid/setgid/sticky or group/world-writable: $odd"
  odd=$(find "$app" ! -perm -0400 -print | head -3)
  [ -z "$odd" ] || bad "not readable by its owner: $odd"
  odd=$(find "$app" -type d ! -perm -0755 -print | head -3)
  [ -z "$odd" ] || bad "folders not rwxr-xr-x: $odd"
  if ls -leR "$app" | grep -qE '^ [0-9]+: '; then bad "ACLs in $app"; fi
  local attrs
  attrs=$(xattr -lr "$app" 2>/dev/null | grep -v 'com.apple.quarantine' || true)
  [ -z "$attrs" ] || bad "extended attributes: $(echo "$attrs" | head -3)"
  codesign --verify --strict --deep "$app" 2>/dev/null || bad "signature of $app doesn't verify"
  # The jq the hooks fall back on: both architectures, signed, and it runs.
  local jq="$app/Contents/Helpers/jq"
  if [ -x "$jq" ]; then
    local archs=" $(lipo -archs "$jq" 2>/dev/null) "
    case "$archs" in *" arm64 "*) ;; *) bad "$jq has no arm64 slice" ;; esac
    case "$archs" in *" x86_64 "*) ;; *) bad "$jq has no x86_64 slice" ;; esac
    codesign --verify --strict "$jq" 2>/dev/null || bad "signature of $jq doesn't verify"
    [ "$(printf '{"a":[1,2]}' | "$jq" -c '.a | length' 2>/dev/null)" = 2 ] || bad "$jq doesn't run"
  else
    bad "no bundled jq at $jq"
  fi
}

if [ "${1:-}" = "--dmg" ]; then
  dmg=${2:?usage: check-bundle.sh --dmg <file.dmg>}
  hdiutil imageinfo "$dmg" | grep -q 'Format: UDZO' || bad "$dmg is not a compressed read-only (UDZO) image"
  mnt=$(mktemp -d)
  hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$mnt" "$dmg" >/dev/null
  trap 'hdiutil detach -quiet "$mnt" 2>/dev/null || true; rmdir "$mnt" 2>/dev/null || true' EXIT
  [ -L "$mnt/Applications" ] && [ "$(readlink "$mnt/Applications")" = "/Applications" ] \
    || bad "the DMG has no Applications link to /Applications"
  check_app "$mnt/MacIsland.app"
else
  check_app "${1:?usage: check-bundle.sh <App.app> | --dmg <file.dmg>}" "$(id -un)"
fi

[ "$fail" = 0 ] && echo "check-bundle: ${2:-$1} OK"
exit "$fail"
