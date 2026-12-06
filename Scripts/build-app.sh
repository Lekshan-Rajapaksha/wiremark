#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
root="$PWD"
configuration="${CONFIGURATION:-release}"
if [[ $# -eq 0 ]]; then set -- arm64 x86_64; fi

build_root="$root/.build"
mkdir -p "$root/dist" "$build_root/clang-cache" "$build_root/manifest-cache"
export CLANG_MODULE_CACHE_PATH="$build_root/clang-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$build_root/manifest-cache"
options=(--build-system native --disable-sandbox --cache-path "$build_root/cache" --config-path "$build_root/config" --security-path "$build_root/security")

output="$(mktemp -d "$root/dist/.wiremark.XXXXXX")"
trap 'rm -rf "$output"' EXIT
bundle="$output/Wiremark.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
binaries=()
for architecture in "$@"; do
    case "$architecture" in
        arm64|x86_64) ;;
        *) echo "Unsupported Mac architecture: $architecture" >&2; exit 1 ;;
    esac
    args=("${options[@]}" --scratch-path "$build_root/$architecture" --triple "$architecture-apple-macosx14.0" -c "$configuration")
    swift build "${args[@]}" --product Wiremark
    binary_path="$(swift build "${args[@]}" --show-bin-path)"
    binaries+=("$binary_path/Wiremark")
done

lipo -create "${binaries[@]}" -output "$bundle/Contents/MacOS/Wiremark"
chmod +x "$bundle/Contents/MacOS/Wiremark"
cp Resources/Info.plist "$bundle/Contents/Info.plist"
swift Scripts/make-icon.swift "$bundle/Contents/Resources/Wiremark.icns"
if [[ -n "${CODESIGN_IDENTITY:-}" ]]; then
    codesign --force --sign "$CODESIGN_IDENTITY" --options runtime --timestamp "$bundle"
else
    codesign --force --sign - --timestamp=none "$bundle"
fi
codesign --verify --strict "$bundle"
ditto -c -k --keepParent "$bundle" "$output/Wiremark.zip"

image_folder="$output/disk-image"
mkdir -p "$image_folder"
ditto "$bundle" "$image_folder/Wiremark.app"
ln -s /Applications "$image_folder/Applications"
hdiutil create -volname Wiremark -fs HFS+ -srcfolder "$image_folder" -format UDZO "$output/Wiremark.dmg"
if [[ -n "${CODESIGN_IDENTITY:-}" ]]; then
    codesign --force --sign "$CODESIGN_IDENTITY" --timestamp "$output/Wiremark.dmg"
    codesign --verify --strict "$output/Wiremark.dmg"
fi
hdiutil verify "$output/Wiremark.dmg"

if [[ -d "$root/dist/Wiremark.app" ]]; then
    mv "$root/dist/Wiremark.app" "$output/previous.app"
fi
mv "$bundle" "$root/dist/Wiremark.app"
mv -f "$output/Wiremark.zip" "$root/dist/Wiremark.zip"
mv -f "$output/Wiremark.dmg" "$root/dist/Wiremark.dmg"
echo "Built $root/dist/Wiremark.dmg"
