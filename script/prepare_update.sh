#!/bin/bash
# Run after stapling. No network writes unless --draft is explicitly supplied.
set -euo pipefail
cd "$(dirname "$0")/.."
source script/update_channel.sh
repo=ruanbyte/MicDock
plist=Resources/Desk-Info.plist
version=$(plutil -extract CFBundleShortVersionString raw "$plist")
build=$(plutil -extract CFBundleVersion raw "$plist")
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$build" =~ ^[1-9][0-9]*$ ]]
tag="v$version"
name="MicDock-$version-arm64.dmg"
dir="$PWD/dist/Release-$version"
disk="$dir/$name"
notice="$dir/MicDock-$version-LC3plus.md"
prefix="https://github.com/$repo/releases/download/$tag/"
tools=("$PWD"/.build/artifacts/*/Sparkle/bin)
[[ ${#tools[@]} == 1 && -x "$tools/sign_update" ]]
account=local.micdesk.desktop
if [[ $# != 0 && ( $# != 3 || $1 != --draft ) ]]; then
    echo 'Usage: script/prepare_update.sh [--draft COMMIT_SHA NOTES_FILE]' >&2
    exit 2
fi
[[ ! -L "$dir" && ! -L "$notice" && ! -L "$dir/appcast.xml" ]]
[[ "$("$tools/generate_keys" --account "$account" -p)" == "$MICDOCK_PUBLIC_ED_KEY" ]] || {
    echo "Restore the release signing key before preparing updates." >&2; exit 1
}
bash Tests/Packaging/DiskImage.sh "$disk"
work=$(mktemp -d /private/tmp/micdock-feed.XXXXXXXX)
trap 'rm -rf "$work"' EXIT
cp "$disk" "$work/$name"
"$tools/generate_appcast" --account "$account" --maximum-deltas 0 --download-url-prefix "$prefix" "$work"
feed="$work/appcast.xml"
"$tools/sign_update" --account "$account" --verify "$feed"
signature=$(python3 - "$feed" "$prefix$name" "$build" "$version" "$disk" <<'PY'
import os, sys, xml.etree.ElementTree as ET
feed, url, build, version, disk = sys.argv[1:]
root = ET.parse(feed)
item, = root.findall("channel/item")
archive, = item.findall("enclosure")
s = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
if (root.findtext("channel/" + s + "bundleIdentifier") != "local.micdesk.desktop"
        or item.findtext(s + "version") != build or item.findtext(s + "shortVersionString") != version
        or archive.get("url") != url or archive.get("length") != str(os.stat(disk).st_size)
        or archive.get(s + "installationType", "application") != "application"):
    sys.exit("Release metadata does not match the final MicDock image")
print(archive.attrib[s + "edSignature"])
PY
)
"$tools/sign_update" --account "$account" --verify "$disk" "$signature"
# Keep the standalone notice readable outside the source tree.
grep -q '^## 技术与许可依据' Docs/Licensing.md
sed '/^## 技术与许可依据/,$d' Docs/Licensing.md > "$notice"
printf '[Technical details / 技术与许可依据](https://github.com/%s/blob/%s/Docs/Licensing.md)\n' "$repo" "$tag" >> "$notice"
mv "$feed" "$dir/appcast.xml"
echo "Verified $tag ($build) • $dir"
if [[ $# == 3 ]]; then
    [[ "$2" =~ ^[a-f0-9]{40}$ && -s "$3" ]]
    # Reject stale builds, including a renamed DMG with the same build number.
    latest=$(gh release list -R "$repo" --exclude-drafts --exclude-pre-releases --limit 100 \
        --json tagName,isLatest --jq '.[] | select(.isLatest) | .tagName')
    if [[ -n "$latest" ]]; then
        curl -fsSL --proto '=https' "$MICDOCK_FEED_URL" -o "$work/previous.xml"
        "$tools/sign_update" --account "$account" --verify "$work/previous.xml"
        previous=$(xmllint --nonet --xpath 'string(/rss/channel/item[1]/*[local-name()="version"])' "$work/previous.xml")
        [[ "$previous" =~ ^[1-9][0-9]*$ && "$build" -gt "$previous" ]] || {
            echo "Increase CFBundleVersion before uploading." >&2; exit 1
        }
    fi
    gh release create "$tag" -R "$repo" --draft --target "$2" --title "MicDock $version" --notes-file "$3" \
        "$disk" "$disk.sha256" "$notice" "$dir/appcast.xml"
fi
