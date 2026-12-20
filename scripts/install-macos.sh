#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."

has_dotnet_10() {
    local versions
    versions="$("$1" --list-sdks 2>/dev/null)" && grep -q '^10\.' <<< "$versions"
}

sdk_dir="$HOME/Library/Application Support/OpenCaption/dotnet"
dotnet=${OPENCAPTION_DOTNET:-}
if [[ -n "$dotnet" ]]; then
    if ! has_dotnet_10 "$dotnet"; then
        echo "OPENCAPTION_DOTNET must point to dotnet with the .NET 10 SDK installed." >&2
        exit 1
    fi
else
    for candidate in dotnet /usr/local/share/dotnet/dotnet "$HOME/.dotnet/dotnet" "$sdk_dir/dotnet"; do
        if has_dotnet_10 "$candidate"; then
            dotnet="$candidate"
            break
        fi
    done
    if [[ -z "$dotnet" ]]; then
        echo "Finding the .NET 10 SDK for OpenCaption..."
        staging="$(mktemp -d "${TMPDIR:-/tmp}/opencaption-dotnet.XXXXXX")"
        trap 'rm -rf "$staging"' EXIT
        installer="$staging/dotnet-install.sh"
        curl -fsSL --retry 3 https://dot.net/v1/dotnet-install.sh -o "$installer"
        release="$(bash "$installer" --channel 10.0 --dry-run --no-path)"
        urls="$(awk '/URL #[0-9]+/ && $NF ~ /^https:\/\// { print $NF }' <<< "$release")"
        archive="$staging/dotnet-sdk.tar.gz"
        downloaded=false
        echo "Downloading the .NET 10 SDK..."
        while IFS= read -r url; do
            [[ -n "$url" ]] || continue
            if curl --fail --location --retry 3 --proto '=https' --progress-bar "$url" -o "$archive"; then
                downloaded=true
                break
            fi
        done <<< "$urls"
        if [[ "$downloaded" != true ]]; then
            echo "Could not download the .NET 10 SDK." >&2
            exit 1
        fi

        echo "Extracting the .NET 10 SDK..."
        mkdir "$staging/sdk"
        tar -xzf "$archive" -C "$staging/sdk"
        if ! has_dotnet_10 "$staging/sdk/dotnet"; then
            echo "The downloaded .NET 10 SDK could not be verified." >&2
            exit 1
        fi
        mkdir -p "$sdk_dir"
        ditto "$staging/sdk" "$sdk_dir"
        dotnet="$sdk_dir/dotnet"
        if ! has_dotnet_10 "$dotnet"; then
            echo "The .NET 10 SDK was not available after installation." >&2
            exit 1
        fi
        echo ".NET 10 SDK ready."
    fi
fi

export OPENCAPTION_DOTNET="$dotnet"
./scripts/package-macos.sh
install_dir=${OPENCAPTION_INSTALL_DIR:-/Applications}
if [[ "$install_dir" == /Applications && ! -w "$install_dir" ]]; then
    sudo ditto dist/OpenCaption.app "$install_dir/OpenCaption.app"
else
    mkdir -p "$install_dir"
    ditto dist/OpenCaption.app "$install_dir/OpenCaption.app"
fi
printf 'Installed OpenCaption in %s.\n' "$install_dir"
