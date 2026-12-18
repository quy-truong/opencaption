#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
./scripts/package-macos.sh
install_dir=${OPENCAPTION_INSTALL_DIR:-/Applications}
if [[ "$install_dir" == /Applications && ! -w "$install_dir" ]]; then
    sudo ditto dist/OpenCaption.app "$install_dir/OpenCaption.app"
else
    mkdir -p "$install_dir"
    ditto dist/OpenCaption.app "$install_dir/OpenCaption.app"
fi
printf 'Installed OpenCaption in %s.\n' "$install_dir"
