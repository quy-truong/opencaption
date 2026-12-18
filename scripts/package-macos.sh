#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
if ! xcodebuild -version >/dev/null 2>&1; then
    echo "OpenCaption requires full Xcode with the macOS 26 SDK or newer." >&2
    echo "Install Xcode, then select it in Xcode > Settings > Locations > Command Line Tools." >&2
    exit 1
fi

sdk_version="$(xcrun --sdk macosx --show-sdk-version 2>/dev/null || true)"
sdk_major="${sdk_version%%.*}"
if [[ ! "$sdk_major" =~ ^[0-9]+$ ]] || (( sdk_major < 26 )); then
    printf 'OpenCaption requires the macOS 26 SDK or newer. Selected SDK: %s.\n' "${sdk_version:-unavailable}" >&2
    echo "Update Xcode or select a newer installation in Xcode > Settings > Locations." >&2
    exit 1
fi

signing_identity=${OPENCAPTION_SIGN_IDENTITY:-}
if [[ -z "$signing_identity" ]]; then
    identities="$(security find-identity -v -p codesigning)"
    development_identities="$(awk '/"Apple Development:/ {print $2}' <<< "$identities")"
    case "$development_identities" in
        '')
            signing_identity=-
            echo "No Apple Development identity found. Using ad hoc signing. macOS may ask for recording permission after a rebuild." >&2
            ;;
        *$'\n'*)
            echo "Multiple Apple Development identities found. Set OPENCAPTION_SIGN_IDENTITY to the desired identity hash." >&2
            printf '%s\n' "$identities" >&2
            exit 1
            ;;
        *)
            signing_identity="$development_identities"
            ;;
    esac
fi

build_path="$PWD/.build"
swift build --disable-sandbox --build-path "$build_path" -c release --product OpenCaption
bin_path="$(swift build --disable-sandbox --build-path "$build_path" -c release --show-bin-path)"
mkdir -p dist
staging="$(mktemp -d "$PWD/dist/.package.XXXXXX")"
trap 'rm -rf "$staging"' EXIT

app="$staging/OpenCaption.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin_path/OpenCaption" "$app/Contents/MacOS/"
iconset="$staging/OpenCaption.iconset"
mkdir "$iconset"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" assets/opencaption-logo.png --out "$iconset/icon_${size}x${size}.png" >/dev/null
    retina=$((size * 2))
    sips -z "$retina" "$retina" assets/opencaption-logo.png --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$app/Contents/Resources/OpenCaption.icns"
cp scripts/Info.plist "$app/Contents/"
codesign --force --sign "$signing_identity" "$app"
codesign --verify --strict "$app"
ditto "$app" dist/OpenCaption.app

mkdir "$staging/image"
mv "$app" "$staging/image/"
ln -s /Applications "$staging/image/Applications"
hdiutil create -ov -volname OpenCaption -srcfolder "$staging/image" -format UDZO dist/OpenCaption.dmg
