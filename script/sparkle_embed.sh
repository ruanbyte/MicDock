#!/bin/bash
# Run on a fresh staging bundle before signing the outer app.
set -euo pipefail
fail() { echo "MicDock updater: $*" >&2; exit 1; }
[[ $# == 3 ]] || fail "expected STAGED_APP BIN_DIR SIGNING_IDENTITY"
app=$1
identity=$3
feed=${MICDOCK_FEED_URL:-}
key=${MICDOCK_PUBLIC_ED_KEY:-}
if [[ -z "$feed" && -z "$key" ]]; then
    # Catch an accidental release/local build cache mix-up before installing.
    if [[ -f "$app/Contents/MacOS/MicDock" ]] && otool -L "$app/Contents/MacOS/MicDock" | grep 'Sparkle.framework/' >/dev/null; then
        fail "binary still links Sparkle but update configuration is absent"
    fi
    exit 0
fi
[[ -n "$feed" && -n "$key" ]] || fail "set both MICDOCK_FEED_URL and MICDOCK_PUBLIC_ED_KEY"
[[ -n "$identity" ]] || fail "missing signing identity"
[[ -d "$app" && ! -L "$app" && ! -L "$app/Contents" ]] || fail "invalid staging bundle"
plist="$app/Contents/Info.plist"
exe="$app/Contents/MacOS/MicDock"
[[ -f "$plist" && ! -L "$plist" && -x "$exe" && ! -L "$exe" ]] || fail "missing staged MicDock"
[[ "$(plutil -extract CFBundleExecutable raw "$plist")" == MicDock &&
   "$(plutil -extract CFBundleIdentifier raw "$plist")" == local.micdesk.desktop &&
   "$(plutil -extract CFBundleVersion raw "$plist")" =~ ^[1-9][0-9]*$ &&
   -n "$(plutil -extract CFBundleShortVersionString raw "$plist")" ]] || fail "invalid app identity or version"

# Reject credentials, plain HTTP, fragments and invalid public keys before
# writing either setting into the bundle.
/usr/bin/xcrun swift -e '
import Foundation
let env = ProcessInfo.processInfo.environment
guard let feed = env["MICDOCK_FEED_URL"], let url = URL(string: feed, encodingInvalidCharacters: false),
      url.scheme == "https", let host = url.host, !host.isEmpty,
      url.user == nil, url.password == nil, url.fragment == nil, (url.port ?? 443) == 443, url.query == nil,
      let key = env["MICDOCK_PUBLIC_ED_KEY"], let data = Data(base64Encoded: key),
      data.count == 32, data.base64EncodedString() == key, data.contains(where: { $0 != 0 })
else { exit(1) }' || fail "expected an HTTPS feed and a base64-encoded 32-byte public key"

bin="$(cd "$2" && pwd -P)"
source="$bin/Sparkle.framework"
[[ -d "$source" && "$(plutil -extract CFBundleShortVersionString raw "$source/Resources/Info.plist")" == 2.11.2 ]] ||
    fail "build MicDock using the pinned Sparkle 2.11.2 dependency"
codesign --verify --strict --deep "$source"
otool -L "$exe" | grep -F '@rpath/Sparkle.framework/Versions/B/Sparkle ' >/dev/null || fail "missing Sparkle link"
otool -l "$exe" | grep -F 'path @executable_path/../Frameworks ' >/dev/null || fail "missing framework rpath"
# SwiftPM supports both .build/out/Products/Release and .build/<triple>/release.
licenses=()
for store in "$bin"/../../artifacts "$bin"/../../../artifacts; do
    for file in "$store"/*/Sparkle/LICENSE; do
        if [[ -f "$file" ]]; then licenses+=("$file"); fi
    done
done
[[ ${#licenses[@]} -eq 1 ]] || fail "could not identify the Sparkle distribution license"
[[ "$(shasum -a 256 "${licenses[0]}" | cut -d' ' -f1)" == 389a4e4e9a32f059775b13a06e25a591445ba229d2838d26dd3e7c0c45127cfe ]] ||
    fail "unexpected Sparkle license"

timestamp=--timestamp=none
if [[ -n "${MICDOCK_APPLICATION_IDENTITY:-}" ]]; then
    [[ "$identity" == "$MICDOCK_APPLICATION_IDENTITY" && "$identity" != "-" ]] || fail "mismatched release identity"
    timestamp=--timestamp
fi

framework="$app/Contents/Frameworks/Sparkle.framework"
[[ ! -e "$framework" && ! -L "$framework" && ! -L "$app/Contents/Frameworks" && ! -L "$app/Contents/Resources" ]] ||
    fail "use a fresh staging bundle"
mkdir -p "$app/Contents/Frameworks" "$app/Contents/Resources"
install -m 644 "${licenses[0]}" "$app/Contents/Resources/Sparkle-LICENSE.txt"
ditto --norsrc --noextattr "$source" "$framework"
chmod -R go-w "$framework"
version="$framework/Versions/B"
[[ -x "$version/Sparkle" && -x "$version/Autoupdate" && -x "$version/Updater.app/Contents/MacOS/Updater" ]] ||
    fail "incomplete Sparkle framework"
sign_component() {
    local component=$1
    shift
    codesign --force --sign "$identity" --options runtime "$timestamp" "$@" "$component"
    codesign --verify --strict "$component"
    if [[ "$timestamp" == --timestamp ]]; then
        local detail
        detail="$(codesign --display --verbose=4 "$component" 2>&1)"
        [[ "$detail" == *'Authority=Developer ID Application:'* && "$detail" == *'Timestamp='* ]] ||
            fail "nested components require timestamped Developer ID Application signatures"
    fi
}
sign_component "$version/XPCServices/Installer.xpc"
sign_component "$version/XPCServices/Downloader.xpc" --preserve-metadata=entitlements
sign_component "$version/Autoupdate"
sign_component "$version/Updater.app"
sign_component "$framework"
codesign --verify --deep --strict "$framework"

plutil -insert SUFeedURL -string "$feed" "$plist"
plutil -insert SUPublicEDKey -string "$key" "$plist"
plutil -insert SUVerifyUpdateBeforeExtraction -bool true "$plist"
plutil -insert SURequireFeedBundleIdentifier -bool true "$plist"
plutil -insert SURequireSignedFeed -bool true "$plist"
plutil -insert SUEnableAutomaticChecks -bool true "$plist"
plutil -insert SUScheduledCheckInterval -integer 14400 "$plist"
plutil -insert SUAllowsPackageUpdates -bool false "$plist"
plutil -insert SUAllowsAutomaticUpdates -bool false "$plist"
plutil -insert SUAutomaticallyUpdate -bool false "$plist"
plutil -lint "$plist"
