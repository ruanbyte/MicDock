#!/bin/bash
# Validate the actual read-only volume and a drag-equivalent scratch copy.
# This test never starts the app, runs the installers or writes to /Applications.
set -euo pipefail
disk="${1:?Usage: bash Tests/Packaging/DiskImage.sh path/to/image.dmg}"
disk="$(cd "$(dirname "$disk")" && pwd -P)/$(basename "$disk")"
cd "$(dirname "$0")/../.."
python="${MICDOCK_DMG_PYTHON:-$PWD/.build/dmg-venv/bin/python3}"
[[ -f "$disk" && ! -L "$disk" && -f "$disk.sha256" ]]
[[ "$(cd "$(dirname "$disk")" && shasum -a 256 "$(basename "$disk")")" == "$(cat "$disk.sha256")" ]]
hdiutil verify "$disk" >/dev/null
work=$(mktemp -d /private/tmp/micdock-disk.XXXXXXXX)
mount="$work/mount"
mountpoint_active() {
    /sbin/mount | grep -F " on $mount (" >/dev/null
}
cleanup() {
    if mountpoint_active; then
        diskutil eject "$mount" >/dev/null || { echo "Could not detach $mount" >&2; exit 1; }
    fi
    rm -rf "$work"
}
trap cleanup EXIT
mkdir "$mount"
hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$mount" "$disk" >/dev/null
[[ -d "$mount/MicDock.app" && ! -L "$mount/MicDock.app" ]]
[[ "$(readlink "$mount/Applications")" == /Applications ]]
[[ -s "$mount/.VolumeIcon.icns" && -s "$mount/.background.tiff" ]]
"$python" -I - "$mount" <<'PY'
import sys
from pathlib import Path
from ds_store import DSStore
from mac_alias import Alias

root = Path(sys.argv[1])
visible = {p.name for p in root.iterdir() if not p.name.startswith(".")}
if visible != {"Applications", "MicDock.app"}:
    raise SystemExit("Unexpected visible volume contents")
with DSStore.open(str(root / ".DS_Store"), "r") as ds:
    browser, icons = ds["."]["bwsp"], ds["."]["icvp"]
    alias = Alias.from_bytes(icons["backgroundImageAlias"])
    if not (browser["WindowBounds"].endswith("{600, 388}}")
            and not browser["ShowToolbar"] and not browser["ShowSidebar"]
            and icons["backgroundType"] == 2 and icons["iconSize"] == 116
            and alias.target.filename == ".background.tiff" and alias.volume.name == "MicDock"
            and tuple(ds["MicDock.app"]["Iloc"]) == (152, 171)
            and tuple(ds["Applications"]["Iloc"]) == (448, 171)):
        raise SystemExit("Finder layout or background alias is invalid")
PY
tiffutil -info "$mount/.background.tiff" >"$work/tiff" 2>&1
for line in "Width: 600 Image Length: 388" "Width: 1200 Image Length: 776" "Resolution: 144, 144"; do
    grep -q "$line" "$work/tiff"
done
if xattr "$mount/MicDock.app" | grep -Eq '^com.apple.(FinderInfo|ResourceFork)$'; then
    echo "Finder metadata was written to the signed app" >&2; exit 1
fi
codesign --verify --deep --strict "$mount/MicDock.app"
app="$work/MicDock.app"
ditto "$mount/MicDock.app" "$app"
codesign --verify --deep --strict "$app"
info="$app/Contents/Info.plist"
for key in CFBundleName CFBundleIdentifier CFBundleVersion CFBundleShortVersionString LSMinimumSystemVersion LSUIElement; do
    [[ "$(plutil -extract "$key" raw "$info")" == "$(plutil -extract "$key" raw Resources/Desk-Info.plist)" ]]
done
arch=$(lipo -archs "$app/Contents/MacOS/MicDock")
version=$(plutil -extract CFBundleShortVersionString raw "$info")
release=false
case "$(basename "$disk")" in
    "MicDock-$version-$arch-local.dmg")
        codesign -dvv "$app" >"$work/signing" 2>&1
        grep -q '^Signature=adhoc' "$work/signing" ;;
    "MicDock-$version-$arch-candidate.dmg"|"MicDock-$version-$arch.dmg")
        source script/update_channel.sh
        [[ "$(plutil -extract SUFeedURL raw "$info")" == "$MICDOCK_FEED_URL" ]]
        [[ "$(plutil -extract SUPublicEDKey raw "$info")" == "$MICDOCK_PUBLIC_ED_KEY" ]]
        [[ "$(plutil -extract SUScheduledCheckInterval raw "$info")" == 14400 ]]
        for flag in SUEnableAutomaticChecks SURequireSignedFeed SURequireFeedBundleIdentifier SUVerifyUpdateBeforeExtraction; do
            [[ "$(plutil -extract "$flag" raw "$info")" == true ]]
        done
        for flag in SUAllowsAutomaticUpdates SUAutomaticallyUpdate SUAllowsPackageUpdates; do
            [[ "$(plutil -extract "$flag" raw "$info")" == false ]]
        done
        [[ -s "$app/Contents/Resources/Sparkle-LICENSE.txt" ]]
        otool -L "$app/Contents/MacOS/MicDock" | grep -F '@rpath/Sparkle.framework/Versions/B/Sparkle ' >/dev/null
        req='anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'
        codesign --verify --strict -R="$req" "$disk"
        codesign --verify --strict -R="$req" "$app"
        if [[ "$disk" == */MicDock-"$version"-"$arch".dmg ]]; then
            release=true
            xcrun stapler validate -q "$disk"
            spctl --assess --type open --context context:primary-signature "$disk"
            spctl --assess --type execute "$app"
        fi ;;
    *) echo 'Unexpected image name or architecture' >&2; exit 1 ;;
esac
resources="$app/Contents/Resources"
cmp LICENSE "$resources/LICENSE"
cmp THIRD_PARTY_NOTICES.md "$resources/THIRD_PARTY_NOTICES.md"
cmp Vendor/liblc3/LICENSE "$resources/liblc3-LICENSE.txt"
cmp Vendor/liblc3/UPSTREAM.md "$resources/liblc3-UPSTREAM.md"
for kind in Input Restore-Input Remove-Input; do
    archive="$resources/Installers/MicDock-$kind.pkg"
    if [[ "$disk" == *-candidate.dmg || "$release" == true ]]; then
        pkgutil --check-signature "$archive" >"$work/installer"
        grep -q '1\. Developer ID Installer:' "$work/installer"
    fi
    pkgutil --expand-full "$archive" "$work/pkg-$kind"
    helper=$(find "$work/pkg-$kind" -name MicDockMaintenance -type f)
    codesign --verify --strict "$helper"
    if [[ "$release" == true ]]; then
        codesign --verify --strict -R="$req" "$helper"
        spctl --assess --type install "$archive"
    fi
done
# Inspect the expanded packages, including the executable maintenance tools.
# Never follow the volume's Applications symlink.
"$python" -I - "$app" "$work"/pkg-* "$mount/.DS_Store" "$mount/.background.tiff" <<'PY'
import sys
from pathlib import Path

for root in map(Path, sys.argv[1:]):
    for f in root.rglob("*") if root.is_dir() else [root]:
        if f.is_symlink() or not f.is_file():
            continue
        if f.name in {".env", ".git", "desktop-signing-id"} or f.suffix.lower() in {
            ".p8", ".p12", ".pem", ".wav", ".log", ".mobileprovision", ".pcm", ".m4a"
        }:
            raise SystemExit("Private file in package")
        data = f.read_bytes()
        if any(value in data for value in (b"/Users/", b"-----BEGIN PRIVATE KEY", b"Apple Development:")):
            raise SystemExit(f"Personal build data in {f.name}")
PY
echo "DMG passed • checksum, Finder layout, Retina artwork, app copy, signatures, driver packages and notices."
