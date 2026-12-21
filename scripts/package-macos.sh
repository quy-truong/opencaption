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

dotnet=${OPENCAPTION_DOTNET:-dotnet}
if ! command -v "$dotnet" >/dev/null 2>&1; then
    echo "Install the .NET 10 SDK to build the offline translation helper." >&2
    exit 1
fi
case "$(uname -m)" in
    arm64) translation_rid=osx-arm64 ;;
    x86_64) translation_rid=osx-x64 ;;
esac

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
translation="$app/Contents/Resources/Translation"
"$dotnet" publish macos-translation/OpenCaption.Translation.csproj -c Release -r "$translation_rid" --self-contained -o "$translation"
for dependency in libonnxruntime.dylib Microsoft.ML.Tokenizers.dll translation-languages.json; do
    if [[ ! -f "$translation/$dependency" ]]; then
        echo "Missing offline translation dependency: $dependency" >&2
        exit 1
    fi
done
mkdir -p "$translation/translation"
tokenizer_source=https://huggingface.co/facebook/m2m100_418M/resolve/55c2e61bbf05dfb8d7abccdc3fae6fc8512fd636
for name in sentencepiece.bpe.model vocab.json; do
    curl -fsSL --retry 3 "$tokenizer_source/$name" -o "$translation/translation/$name"
done
(
    cd "$translation/translation"
    shasum -a 256 -c <<'CHECKSUMS'
d8f7c76ed2a5e0822be39f0a4f95a55eb19c78f4593ce609e2edbc2aea4d380a  sentencepiece.bpe.model
b6e77e474aeea8f441363aca7614317c06381f3eacfe10fb9856d5081d1074cc  vocab.json
CHECKSUMS
)
curl -fsSL --retry 3 https://huggingface.co/kein5/m2m100_418M-onnx-int8/resolve/edfdb3e670e257cee60858861031fe40e2e17934/LICENSE \
    -o "$translation/translation/LICENSE-M2M100"
find "$translation" -type f -name '*.dylib' -exec codesign --force --sign "$signing_identity" '{}' \;
codesign --force --sign "$signing_identity" "$translation/OpenCaption.Translation"
recognition="$app/Contents/Resources/Recognition"
"$dotnet" publish recognition/OpenCaption.Recognition.csproj -c Release -r "$translation_rid" --self-contained -o "$recognition"
find "$recognition" -type f -name '*.dylib' -exec codesign --force --sign "$signing_identity" '{}' \;
codesign --force --sign "$signing_identity" "$recognition/OpenCaption.Recognition"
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
