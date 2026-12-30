#!/bin/bash
# Invoked only with a newly signed staging bundle. No Finder automation,
# installations, application restarts, notarization submissions or uploads.
set -euo pipefail
cd "$(dirname "$0")/../.."
app="${1:?Expected the staged application}"
python="${MICDOCK_DMG_PYTHON:-$PWD/.build/dmg-venv/bin/python3}"
[[ -x "$python" ]] && "$python" -I -c 'import dmgbuild, ds_store, mac_alias' || {
    echo "Set up the isolated DMG tools first. See Docs/Release.md." >&2; exit 1
}
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
arch=$(lipo -archs "$app/Contents/MacOS/MicDock")
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$arch" =~ ^(arm64|x86_64)$ ]]
kind=local
if [[ -n "${MICDOCK_APPLICATION_IDENTITY:-}" ]]; then kind=candidate; fi
name="MicDock-$version-$arch-$kind.dmg"
out="dist/DMG-$version"
[[ ! -L dist && ! -L "$out" ]]
mkdir -p "$out"
work=$(mktemp -d "$PWD/.build/disk-image.XXXXXXXX")
trap 'rm -rf "$work"' EXIT

xcrun swift script/dmg/Background.swift "$work"
tiffutil -cathidpicheck "$work/background.tiff" "$work/background@2x.tiff" -out "$work/retina.tiff"
"$python" -I script/dmg/layout.py "$app" "$work/retina.tiff" "$work/$name"
if [[ "$kind" == candidate ]]; then
    codesign --sign "$MICDOCK_APPLICATION_IDENTITY" --timestamp "$work/$name"
fi
(cd "$work" && shasum -a 256 "$name" >"$name.sha256")
bash Tests/Packaging/DiskImage.sh "$work/$name"
for file in "$name" "$name.sha256"; do
    [[ ! -L "$out/$file" && ! -d "$out/$file" ]]
done
mv -f "$work/$name" "$work/$name.sha256" "$out/"
printf '%s\n' "$PWD/$out/$name"
