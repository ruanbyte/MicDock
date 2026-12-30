#!/bin/bash
# Export the six original transmitter models. Never load hardware or start the app.
set -euo pipefail
cd "$(dirname "$0")/.."
destination=dist/Models
case "${1:-}" in
  "") ;;
  --local) destination=dist/LocalModels ;;
  *) echo "Usage: $0 [--local]" >&2; exit 2 ;;
esac
mkdir -p .build dist
stage="$(mktemp -d "$PWD/.build/model-export.XXXXXXXX")"
mkdir "$stage/Models"
MICDESK_EXPORT="$stage" swift test -c release --filter exportMicDeskModels

(
    cd "$stage"
    shopt -s nullglob
    models=(*.usda)
    [[ ${#models[@]} -eq 6 ]] || { echo "Expected six model layers" >&2; exit 1; }
    for layer in "${models[@]}"; do
        name="${layer%.usda}"
        /usr/bin/usdcat "$layer" -o "$name.usdc"
        /usr/bin/usdzip "Models/$name.usdz" "$name.usdc"
        /usr/bin/usdchecker --arkit --strict "Models/$name.usdz"
    done
    cd Models
    shasum -a 256 ./*.usdz > .micdesk-generated
)
# Only replace a previous set from this tool. Keep it as a recoverable backup.
if [[ -e "$destination" || -L "$destination" ]]; then
    if ! (
        [[ -d "$destination" && ! -L "$destination" ]] || exit 1
        cd "$destination" || exit 1
        shopt -s nullglob dotglob
        entries=(*)
        [[ ${#entries[@]} -eq 7 && -f .micdesk-generated && ! -L .micdesk-generated ]] || exit 1
        for path in "$stage"/Models/*.usdz; do
            file="${path##*/}"
            [[ -f "$file" && ! -L "$file" ]] || exit 1
        done
        shasum -a 256 ./*.usdz | cmp -s - .micdesk-generated
    ); then
        echo "Protecting existing $destination. Move custom models before exporting." >&2
        exit 1
    fi
    mv "$destination" "$stage/previous"
fi
if ! mv "$stage/Models" "$destination"; then
    if [[ -d "$stage/previous" ]]; then mv "$stage/previous" "$destination"; fi
    exit 1
fi
du -h "$destination"/*.usdz
