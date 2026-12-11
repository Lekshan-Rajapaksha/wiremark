#!/bin/bash
set -euo pipefail

if [[ $# -ne 2 || ! "$2" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "Usage: bash Scripts/verify-dmg.sh <Wiremark.dmg> <vX.Y.Z>" >&2
    exit 2
fi

disk_image="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
expected_version="${2#v}"
mountpoint="$(mktemp -d "${TMPDIR:-/tmp}/wiremark-check.XXXXXX")"
mounted=0
cleanup() {
    if [[ "$mounted" -eq 1 ]]; then hdiutil detach "$mountpoint" -quiet; fi
    rmdir "$mountpoint"
}
trap cleanup EXIT

codesign --verify --strict "$disk_image"
xcrun stapler validate "$disk_image"
hdiutil attach -readonly -nobrowse -mountpoint "$mountpoint" "$disk_image" -quiet
mounted=1
app="$mountpoint/Wiremark.app"
version="$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
if [[ "$version" != "$expected_version" ]]; then
    echo "DMG version $version does not match release tag $2." >&2
    exit 1
fi

test "$(readlink "$mountpoint/Applications")" = /Applications
test -s "$app/Contents/Resources/LICENSE"
codesign --verify --strict "$app"
architectures=" $(lipo -archs "$app/Contents/MacOS/Wiremark") "
if [[ "$architectures" != *" arm64 "* || "$architectures" != *" x86_64 "* ]]; then
    echo "The release DMG must support both Apple silicon and Intel." >&2
    exit 1
fi

echo "Verified Wiremark $version for Apple silicon and Intel"
shasum -a 256 "$disk_image"
