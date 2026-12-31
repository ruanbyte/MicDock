#!/bin/bash
# Test the real Sparkle update UI, installer and relaunch in disposable bundles.
# No production keys, feeds, driver packages or installed app are used.
set -euo pipefail
cd "$(dirname "$0")/../.."
artifacts=("$PWD"/.build/artifacts/*/Sparkle)
tools="${artifacts[0]}/bin"
framework="${artifacts[0]}/Sparkle.xcframework/macos-arm64_x86_64"
[[ ${#artifacts[@]} == 1 && -x "$tools/generate_appcast" ]]
work=$(mktemp -d /private/tmp/micdock-rehearsal.XXXXXXXX)
server=
id="local.micdesk.rehearsal.$(uuidgen)"
cleanup() {
    if [[ -n "$server" ]]; then kill "$server" 2>/dev/null || true; wait "$server" 2>/dev/null || true; fi
    defaults delete "$id" 2>/dev/null || true
    rm -rf "$work"
}
trap cleanup EXIT
app="$work/UpdateProbe.app"
plist="$app/Contents/Info.plist"
web="$work/site"
releases="$web/ruanbyte/MicDock/releases"
archives="$releases/download/v0.9.6"
feed="$releases/latest/download"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Frameworks" "$archives" "$feed"
python3 -u - "$web" "$work/port" <<'PY' &
import http.server, os, pathlib, sys
os.chdir(sys.argv[1])
server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), http.server.SimpleHTTPRequestHandler)
pathlib.Path(sys.argv[2]).write_text(str(server.server_port))
server.serve_forever()
PY
server=$!
umask 077
xcrun swift -e '
import CryptoKit
import Foundation
let key = Curve25519.Signing.PrivateKey()
try key.rawRepresentation.base64EncodedData().write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
print(key.publicKey.rawRepresentation.base64EncodedString())' "$work/key" > "$work/public"
umask 022
url="http://127.0.0.1:$(cat "$work/port")/ruanbyte/MicDock/releases"
plutil -create xml1 "$plist"
for pair in CFBundleIdentifier:"$id" CFBundleName:UpdateProbe CFBundleExecutable:UpdateProbe CFBundleVersion:34 \
    CFBundlePackageType:APPL CFBundleShortVersionString:0.9.5 LSMinimumSystemVersion:26.0 \
    SUPublicEDKey:"$(cat "$work/public")" SUFeedURL:"$url/latest/download/appcast.xml"; do
    plutil -insert "${pair%%:*}" -string "${pair#*:}" "$plist"
done
for flag in LSUIElement SUVerifyUpdateBeforeExtraction SURequireSignedFeed SURequireFeedBundleIdentifier SUEnableAutomaticChecks; do
    plutil -insert "$flag" -bool true "$plist"
done
for flag in SUAllowsPackageUpdates SUAllowsAutomaticUpdates SUAutomaticallyUpdate; do
    plutil -insert "$flag" -bool false "$plist"
done
# Narrow the transport check in the temporary copy to loopback HTTP.
sed -e 's/url.scheme == "https"/url.scheme == "http", url.host == "127.0.0.1"/' \
    -e "s/(url.port ?? 443) == 443/url.port == $(cat "$work/port")/" \
    Sources/MicDeskApp/Services/MicDockUpdates.swift > "$work/MicDockUpdates.swift"
xcrun swiftc -swift-version 6 -DMICDOCK_SPARKLE -F "$framework" -framework Sparkle \
    -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
    "$work/MicDockUpdates.swift" Tests/Packaging/UpdateProbe.swift -o "$app/Contents/MacOS/UpdateProbe"
ditto "$framework/Sparkle.framework" "$app/Contents/Frameworks/Sparkle.framework"
codesign --sign - "$app"
mkdir "$work/stage"
next="$work/stage/UpdateProbe.app"
ditto "$app" "$next"
plutil -replace CFBundleVersion -string 35 "$next/Contents/Info.plist"
plutil -replace CFBundleShortVersionString -string 0.9.6 "$next/Contents/Info.plist"
codesign --force --sign - "$next"
disk="$archives/MicDock-0.9.6-arm64.dmg"
hdiutil create -quiet -format UDZO -fs HFS+ -volname UpdateProbe -srcfolder "$work/stage" "$disk"
"$tools/generate_appcast" --ed-key-file - --maximum-deltas 0 --download-url-prefix "$url/download/v0.9.6/" "$archives" < "$work/key"
mv "$archives/appcast.xml" "$feed/"
"$tools/sign_update" --verify --ed-key-file - "$feed/appcast.xml" < "$work/key"
mv "$feed/appcast.xml" "$work/valid.xml"
sed 's/0\.9\.6/0.9.7/g' "$work/valid.xml" > "$feed/appcast.xml"
"$app/Contents/MacOS/UpdateProbe" -AppleLanguages '(en)' --tampered-feed
[[ -f "$work/rejected" && ! -f "$work/restarted" ]]
mv "$work/valid.xml" "$feed/appcast.xml"
"$app/Contents/MacOS/UpdateProbe" -AppleLanguages '(en)'
for i in {1..100}; do
    if [[ -f "$work/restarted" ]]; then break; fi
    sleep .1
done
[[ "$(cat "$work/restarted")" == 0.9.6 && "$(plutil -extract CFBundleVersion raw "$plist")" == 35 ]]
codesign --verify --deep --strict "$app"
echo "Sparkle passed • scheduled reminder, busy guard, cancellation, DMG install and relaunch"
