#!/bin/bash
# Offline developer build by default. The production path verifies both
# identities and embeds a timestamp. Never install or restart Core Audio here.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
unset CDPATH
fail() { printf 'MicDock: %s\n' "$*" >&2; exit 1; }
[[ $# == 1 && -n "$1" ]] || fail "Usage: $0 <output-directory>"
prepare_folder() {
    [[ ! -L "$1" ]] || fail "Output directory cannot be a symlink"
    mkdir -p "$1"
    (cd "$1" && pwd -P)
}
out="$(prepare_folder "$1")"
extra=""
if [[ -n "${MICDOCK_DRIVER_COMPONENTS:-}" ]]; then
    extra="$(prepare_folder "$MICDOCK_DRIVER_COMPONENTS")"
fi
notary_dir="${MICDOCK_NOTARY_DIR:-}"
if [[ -n "$notary_dir" ]]; then
    [[ "$notary_dir" == /* && ! -e "$notary_dir" && ! -L "$notary_dir" ]] ||
        fail "Choose a fresh absolute directory for the driver notary archive."
fi
cd "$(dirname "$0")/.."
mkdir -p .build
work="$(mktemp -d "$PWD/.build/micdock-driver.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
app_id="${MICDOCK_APPLICATION_IDENTITY:-}"
installer_id="${MICDOCK_INSTALLER_IDENTITY:-}"
if [[ -n "$installer_id" && -z "$app_id" ]]; then
    fail "A signed installer requires a Developer ID Application identity for the driver"
fi
if [[ -n "$app_id" && "$app_id" != "Developer ID Application: "* && ! "$app_id" =~ ^[[:xdigit:]]{40}$ ]]; then
    fail "Use a Developer ID Application identity or its fingerprint"
fi
if [[ -n "$installer_id" && "$installer_id" != "Developer ID Installer: "* && ! "$installer_id" =~ ^[[:xdigit:]]{40}$ ]]; then
    fail "Use a Developer ID Installer identity or its fingerprint"
fi

# Keep signing tool output in the private scratch directory. It can contain
# certificate names. Never fall back to ad hoc signing on a signing error.
sign_code() {
    if [[ -n "$app_id" ]]; then
        codesign --force --timestamp --options runtime --sign "$app_id" "$1" >"$work/sign.log" 2>&1 ||
            fail "Developer ID Application signing failed"
        local requirement='anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'
        codesign --verify --strict --all-architectures -R="$requirement" "$1" >"$work/sign.log" 2>&1 ||
            fail "Developer ID Application requirement failed"
    else
        codesign --force --sign - --timestamp=none "$1" >"$work/sign.log" 2>&1
        codesign --verify --strict --all-architectures "$1"
    fi
}
package() {
    local tool="$1" path="$2"
    shift 2
    if [[ -n "$installer_id" ]]; then
        "$tool" "$@" --timestamp --sign "$installer_id" "$path" >"$work/pkg.log" 2>&1 ||
            fail "Could not sign the $tool archive"
        pkgutil --check-signature "$path" >"$work/signature.log" 2>&1 ||
            fail "Package signature did not validate"
        grep -q '1\. Developer ID Installer:' "$work/signature.log" ||
            fail "Unexpected package signer"
    else
        "$tool" "$@" "$path" >"$work/pkg.log" 2>&1 || fail "$tool failed"
    fi
}

bundle="$work/MicDeskInput.driver"
mkdir -p "$bundle/Contents/"{MacOS,Resources} "$work/components"
cp Driver/Info.plist "$bundle/Contents/Info.plist"
cp LICENSE "$bundle/Contents/Resources/LICENSE"
version="$(plutil -extract CFBundleShortVersionString raw Driver/Info.plist)"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "Invalid driver version"
arch="$(uname -m)"
[[ "$arch" == arm64 || "$arch" == x86_64 ]] || fail "Unsupported host architecture"
xcrun clang -std=c11 -Wall -Werror -O2 -mmacosx-version-min=26.0 -IDriver/Pipe -IDriver/Pipe/include \
    -fvisibility=hidden -bundle Driver/MicDeskInput.c Driver/Pipe/MDPipe.c -framework CoreFoundation \
    -o "$bundle/Contents/MacOS/MicDeskInput"
sign_code "$bundle"

# Freeze the four signed files inside the helper. PackageKit should never
# import a mutable tree, an archive's ownership, links, special files or ACLs
# into HAL. The helper rebuilds the exact allowlist before verifying it again.
{
    printf 'import Foundation\nenum DriverPayload {\n    static let files: [String: Data] = [\n'
    for path in Contents/Info.plist Contents/MacOS/MicDeskInput Contents/Resources/LICENSE Contents/_CodeSignature/CodeResources; do
        printf '        "%s": Data(base64Encoded: "' "$path"
        /usr/bin/base64 -i "$bundle/$path" | tr -d '\n'
        printf '")!,\n'
    done
    printf '    ]\n}\n'
} > "$work/DriverPayload.swift"
xcrun swiftc -O -swift-version 6 -warnings-as-errors -target "$arch-apple-macosx26.0" \
    Installer/Driver/{DriverTransaction,main}.swift "$work/DriverPayload.swift" -o "$work/MicDockMaintenance"
sign_code "$work/MicDockMaintenance"

resource() {
    local folder="$resources/$1.lproj" title="$2" introduction="$3" completion="$4"
    mkdir -p "$folder"
    printf '"MICDOCK_TITLE" = "%s";\n' "$title" >"$folder/Localizable.strings"
    printf '<!doctype html><html><meta charset="utf-8"><style>body{font:13px -apple-system}</style><h2>%s</h2><p>%s</p></html>\n' \
        "$title" "$introduction" >"$folder/welcome.html"
    printf '<!doctype html><html><meta charset="utf-8"><style>body{font:13px -apple-system}</style><p>%s</p></html>\n' \
        "$completion" >"$folder/conclusion.html"
}

component() {
    local action="$1" name="$2" identifier="local.micdesk.pkg.$3"
    local files="$work/$action" resources="$work/$action/resources"
    local part="$name-component.pkg"
    mkdir -p "$files/scripts"
    cp "$work/MicDockMaintenance" "$files/scripts/"
    cat >"$files/scripts/postinstall" <<SCRIPT
#!/bin/sh
set -eu
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
[ "\$#" -ge 3 ] && [ "\$3" = "/" ] || exit 64
if /usr/bin/pgrep -x 'MicDock|MicDesk' >/dev/null; then
    echo 'Quit MicDock or MicDesk before changing its audio component.' >&2
    exit 75
elif [ "\$?" -ne 1 ]; then
    exit 69
fi
cd -P "\$(/usr/bin/dirname "\$0")"
exec ./MicDockMaintenance "$action" "\$3"
SCRIPT
    chmod 755 "$files/scripts/"{postinstall,MicDockMaintenance}
    case "$action" in
        install)
            resource en "MicDock Virtual Microphone" \
                "Install or repair the audio input for all users of this Mac. Quit MicDock and close audio apps first. The installer keeps the device identifier and does not restart audio." \
                "Restart your Mac when convenient to load the updated input. Then choose MicDock in your meeting or dictation app."
            resource zh-Hans "MicDock 虚拟麦克风" \
                "为这台 Mac 上的所有用户安装或修复虚拟输入。请先退出 MicDock 和其他音频应用。安装会沿用设备标识，不会主动重启音频服务。" \
                "请在方便时重新启动 Mac 载入新的虚拟输入，然后在会议或听写应用中选择 MicDock。"
            ;;
        remove)
            resource en "Remove MicDock Virtual Microphone" \
                "Remove the virtual input and its driver backup for all users. Quit MicDock and first choose another microphone in Sound, Dictation and your apps. Your recordings and preferences are kept." \
                "Restart your Mac when convenient to unload the input. Local recording in MicDock remains available."
            resource zh-Hans "移除 MicDock 虚拟麦克风" \
                "为所有用户移除虚拟输入和驱动备份。请先退出 MicDock，并在声音、听写和应用中改选其他麦克风。录音和偏好设置会保留。" \
                "请在方便时重新启动 Mac 卸载虚拟输入。仍可在 MicDock 中进行本地录音。"
            ;;
        restore)
            resource en "Restore MicDock Virtual Microphone" \
                "Exchange the installed input driver with its previous version on this Mac. Quit MicDock and close audio apps first. A local driver backup is required." \
                "Restart your Mac when convenient. Older drivers may display the name MicDesk."
            resource zh-Hans "恢复 MicDock 虚拟麦克风" \
                "将已安装的输入驱动与此 Mac 上的上一版互换。需要已有驱动备份。请先退出 MicDock 和其他音频应用。" \
                "请在方便时重新启动 Mac。旧版驱动的输入名称可能显示为 MicDesk。"
            ;;
    esac
    package pkgbuild "$work/components/$part" --scripts "$files/scripts" --nopayload \
        --install-location / --version "$version" --identifier "$identifier"
    cat > "$files/Distribution" <<XML
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="2">
    <title>MICDOCK_TITLE</title>
    <options customize="never" require-scripts="false" hostArchitectures="$arch"/>
    <domains enable_anywhere="false" enable_currentUserHome="false" enable_localSystem="true"/>
    <volume-check><allowed-os-versions><os-version min="26.0"/></allowed-os-versions></volume-check>
    <welcome file="welcome.html" mime-type="text/html"/>
    <conclusion file="conclusion.html" mime-type="text/html"/>
    <choices-outline><line choice="driver"/></choices-outline>
    <choice id="driver" visible="false"><pkg-ref id="$identifier"/></choice>
    <pkg-ref id="$identifier" version="$version" auth="Root" onConclusion="None">#$part</pkg-ref>
</installer-gui-script>
XML
    (cd "$files" && package productbuild "$work/$name.pkg" --distribution Distribution \
        --resources "$resources" --package-path "$work/components")
}

component install MicDock-Input input
component remove MicDock-Remove-Input remove-input
component restore MicDock-Restore-Input restore-input

publish() {
    local source="$1" destination="$2" path="$2/${1##*/}"
    [[ ! -L "$path" ]] && [[ ! -e "$path" || -f "$path" ]] || fail "Unsafe output path"
    local temp
    temp="$(mktemp "$destination/.pkg.XXXXXXXX")"
    if ! cp "$source" "$temp" || ! chmod 644 "$temp" || ! mv -f "$temp" "$path"; then
        rm -f "$temp"
        fail "Cannot stage driver package"
    fi
    printf '%s\n' "$path"
}

# The maintenance executable contains encoded driver bytes. Give the
# notary service an inspectable copy of that same signed bundle, never a rebuild.
if [[ -n "$notary_dir" ]]; then
    archive="$work/MicDock-Input-$version.zip"
    ditto -c -k --keepParent --norsrc "$bundle" "$archive"
    mkdir -m 700 "$notary_dir"
    publish "$archive" "$notary_dir"
fi
if [[ -n "$extra" ]]; then
    publish "$work/components/MicDock-Input-component.pkg" "$extra"
    publish "$work/components/MicDock-Remove-Input-component.pkg" "$extra"
fi
for product in "$work"/MicDock-*.pkg; do publish "$product" "$out"; done
