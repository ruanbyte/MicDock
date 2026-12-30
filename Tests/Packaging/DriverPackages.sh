#!/bin/bash
# Offline integration tests only. Never invoke installer, change audio, or
# launch the production helper. All fixtures use an unprivileged fake volume.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
[[ "$EUID" -ne 0 ]] || { echo "Run without administrator privileges" >&2; exit 1; }
cd "$(dirname "$0")/../.."
mkdir -p .build/driver-package-tests
root="$(mktemp -d "$PWD/.build/driver-package-tests/sandbox.XXXXXXXX")"
trap 'rm -rf "$root"' EXIT
unset MICDOCK_APPLICATION_IDENTITY MICDOCK_INSTALLER_IDENTITY
export MICDOCK_DRIVER_COMPONENTS="$root/components"
unset MICDOCK_NOTARY_DIR
MICDOCK_NOTARY_DIR="$root/notary" bash script/build_driver_packages.sh "$root/packages" >/dev/null
ditto -x -k "$root"/notary/MicDock-Input-*.zip "$root/unpacked"
signed_driver="$root/unpacked/MicDeskInput.driver"
codesign --verify --strict "$signed_driver"
if MICDOCK_NOTARY_DIR="$root/notary" bash script/build_driver_packages.sh "$root/conflict" >/dev/null 2>&1; then exit 1; fi
for name in MicDock-Input MicDock-Remove-Input MicDock-Restore-Input; do
    product="$root/packages/$name.pkg"
    output="$root/expanded-$name"
    pkgutil --expand-full "$product" "$output"
    xml="$output/Distribution"
    part="$output/$name-component.pkg"
    [[ "$(xmllint --xpath 'string(//domains/@enable_localSystem)' "$xml")" == true ]]
    [[ "$(xmllint --xpath 'string(//domains/@enable_anywhere)' "$xml")" == false ]]
    [[ "$(xmllint --xpath 'string(//pkg-info/@auth)' "$part/PackageInfo")" == root ]]
    [[ ! -e "$part/Payload" && -x "$part/Scripts/postinstall" ]]
    codesign --verify --strict "$part/Scripts/MicDockMaintenance"
    python3 - "$signed_driver" "$part/Scripts/MicDockMaintenance" <<'CHECK'
import base64, sys
from pathlib import Path
driver, helper = map(Path, sys.argv[1:])
binary = helper.read_bytes()
for item in ("Info.plist", "MacOS/MicDeskInput", "Resources/LICENSE", "_CodeSignature/CodeResources"):
    data = (driver / "Contents" / item).read_bytes()
    if not data or base64.b64encode(data) not in binary:
        raise SystemExit(f"Driver notarization archive mismatch in {item}")
CHECK
    for lang in en zh-Hans; do
        [[ -s "$output/Resources/$lang.lproj/welcome.html" && -s "$output/Resources/$lang.lproj/conclusion.html" ]]
        plutil -lint "$output/Resources/$lang.lproj/Localizable.strings" >/dev/null
    done
    sh -n "$part/Scripts/postinstall"
    if grep -Eq '(launchctl|killall|/bin/rm|/bin/mv|sudo|installer )' "$part/Scripts/postinstall"; then exit 1; fi
    # Replace the helper with a sentinel. The production helper must never
    # run inside tests, even if the volume guard regresses.
    rm "$part/Scripts/MicDockMaintenance"
    printf '#!/bin/sh\ntouch called\nexit 1\n' >"$part/Scripts/MicDockMaintenance"
    chmod 755 "$part/Scripts/MicDockMaintenance"
    if "$part/Scripts/postinstall" "$product" / /Volumes/Test; then exit 1; fi
    [[ ! -e "$part/Scripts/called" ]]
    if /usr/bin/pgrep -x 'MicDock|MicDesk' >/dev/null; then
        if "$part/Scripts/postinstall" "$product" / / 2>/dev/null; then exit 1; fi
        [[ ! -e "$part/Scripts/called" ]]
    fi
done
for name in MicDock-Input MicDock-Remove-Input; do
    [[ -s "$root/components/$name-component.pkg" ]]
done
if MICDOCK_INSTALLER_IDENTITY=invalid bash script/build_driver_packages.sh "$root/invalid" >/dev/null 2>&1; then exit 1; fi
if MICDOCK_APPLICATION_IDENTITY=invalid bash script/build_driver_packages.sh "$root/invalid" >/dev/null 2>&1; then exit 1; fi
[[ ! -e "$root/invalid/MicDock-Input.pkg" ]]
echo "PASS three localized archives, two integration components, script guards and signing fail-closed"

# Use synthetic old and foreign fixtures. No read or write of system HAL.
bundle="$root/current.driver"
mkdir -p "$bundle/Contents/"{MacOS,Resources}
cp Driver/Info.plist "$bundle/Contents/"
cp LICENSE "$bundle/Contents/Resources/"
xcrun clang -std=c11 -Wall -Werror -O2 -mmacosx-version-min=26.0 -IDriver/Pipe -IDriver/Pipe/include \
    -fvisibility=hidden -bundle Driver/MicDeskInput.c Driver/Pipe/MDPipe.c -framework CoreFoundation \
    -o "$bundle/Contents/MacOS/MicDeskInput"
cp -R "$bundle" "$root/legacy.driver"
cp -R "$bundle" "$root/foreign.driver"
plutil -replace CFBundleName -string "MicDesk Input" "$root/legacy.driver/Contents/Info.plist"
plutil -replace CFBundleShortVersionString -string 0.2.0 "$root/legacy.driver/Contents/Info.plist"
plutil -replace CFBundleVersion -string 1 "$root/legacy.driver/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string org.example.unrelated "$root/foreign.driver/Contents/Info.plist"
for fixture in "$root"/*.driver; do
    codesign --force --sign - --timestamp=none "$fixture" >/dev/null 2>&1
    codesign --verify --strict "$fixture"
done
xcrun swiftc -swift-version 6 -warnings-as-errors Installer/Driver/DriverTransaction.swift \
    Tests/Packaging/DriverTransactionTests.swift -o "$root/check-transaction"
"$root/check-transaction" "$root"
