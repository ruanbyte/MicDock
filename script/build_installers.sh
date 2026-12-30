#!/bin/bash
# Build from a fresh signed preview without quitting or replacing a running app.
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
unset CDPATH
fail() { echo "MicDock: $*" >&2; exit 1; }
version=$(plutil -extract CFBundleShortVersionString raw Resources/Desk-Info.plist)
build=$(plutil -extract CFBundleVersion raw Resources/Desk-Info.plist)
driver=$(plutil -extract CFBundleShortVersionString raw Driver/Info.plist)
driver_build=$(plutil -extract CFBundleVersion raw Driver/Info.plist)
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$driver" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ &&
   "$build" =~ ^[1-9][0-9]*$ && "$driver_build" =~ ^[1-9][0-9]*$ ]] || fail "Invalid version."
identity="${MICDOCK_INSTALLER_IDENTITY:-}"
if [[ -n "${MICDOCK_APPLICATION_IDENTITY:-}$identity" ]]; then
    [[ -n "${MICDOCK_APPLICATION_IDENTITY:-}" && -n "$identity" ]] || fail "Both Developer ID identities are required."
fi
mkdir -p .build dist
work=$(mktemp -d "$PWD/.build/installer.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
parts="$work/components"
mkdir -p "$parts" "$work/product" "$work/root/Applications"
MICDOCK_DRIVER_COMPONENTS="$parts" bash script/build_and_run.sh --preview-local
app="$PWD/dist/Preview-$version/MicDock.app"
codesign --verify --deep --strict "$app"
team=$(codesign -dvv "$app" 2>&1 | sed -n 's/^TeamIdentifier=//p')
if [[ "$team" == 'not set' ]]; then team=""; fi
[[ -z "$team" || "$team" =~ ^[A-Z0-9]{10}$ ]] || fail "Unexpected app signing team."
if [[ -n "$identity" && -z "$team" ]]; then fail "Missing app signing team."; fi
arch=$(lipo -archs "$app/Contents/MacOS/MicDock")
[[ "$arch" == arm64 || "$arch" == x86_64 ]] || fail "Expected a native architecture build."
ditto --norsrc --noextattr "$app" "$work/root/Applications/MicDock.app"
codesign --verify --deep --strict "$work/root/Applications/MicDock.app"
# Only the outer bundle is a component. Embedded frameworks and helpers
# are inseparable from the signed app, never relocatable packages.
cat > "$work/app.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><array><dict>
<key>RootRelativeBundlePath</key><string>MicDock.app</string>
<key>BundleIsRelocatable</key><false/>
<key>BundleIsVersionChecked</key><true/>
<key>BundleHasStrictIdentifier</key><true/>
<key>BundleOverwriteAction</key><string>upgrade</string>
</dict></array></plist>
PLIST

package() {
    local cmd="$1" file="$2"
    shift 2
    if [[ -n "$identity" ]]; then
        "$cmd" "$@" --timestamp --sign "$identity" "$file" >"$work/pkg.log" 2>&1 || fail "$cmd signing failed."
        pkgutil --check-signature "$file" >"$work/check.log" 2>&1 || fail "Invalid package signature."
        grep -q '1\. Developer ID Installer:' "$work/check.log" || fail "Unexpected package signer."
    else
        "$cmd" "$@" "$file"
    fi
}
localize() {
    local path="$base/resources/$1.lproj"
    mkdir -p "$path"
    printf '"TITLE" = "%s";\n"APP" = "%s";\n"INPUT" = "%s";\n"DETAIL" = "%s";\n' \
        "$2" "$3" "$4" "$5" >"$path/Localizable.strings"
    printf '<!doctype html><html><meta charset="utf-8"><style>body{font:13px -apple-system;line-height:1.5}</style><h2>%s</h2><p>%s</p></html>\n' \
        "$2" "$6" >"$path/welcome.html"
    printf '<!doctype html><html><meta charset="utf-8"><style>body{font:13px -apple-system;line-height:1.5}</style><p>%s</p></html>\n' \
        "$7" >"$path/conclusion.html"
}

product() {
    local action="$1" base="$work/$1" filename="$2" name="$3" audio="$4"
    local script=preinstall location=/Applications
    local selected=true eligible="needsInput()"
    local -a arguments
    mkdir -p "$base/scripts"
    if [[ "$action" == install ]]; then
        arguments=(--root "$work/root/Applications" --component-plist "$work/app.plist" --ownership recommended)
        localize en "MicDock $version" "MicDock" "Virtual microphone" \
           "Use MicDock in calls and dictation. Local recordings work without it." \
           "Quit MicDock before continuing. This installs MicDock in Applications for all users. Use Customize to skip the virtual microphone if offered. A current or newer driver is left in place." \
           "Open MicDock from Applications. If you installed the virtual microphone, restart your Mac when convenient to load it. Choose MicDock in your app or in Dictation settings."
        localize zh-Hans "MicDock $version" "MicDock" "虚拟麦克风" \
           "让其他应用通过 MicDock 收音。仅在本机录音无需安装此项。" \
           "请先退出 MicDock。应用将安装到「应用程序」供这台 Mac 上的所有用户使用。如需跳过虚拟麦克风，请点「自定义」。当前版本或较新的驱动会保留。" \
           "请从「应用程序」打开 MicDock。如果安装了驱动，请在方便时重启 Mac 使其生效，再到听写或会议应用中选择 MicDock。"
    else
        arguments=(--nopayload)
        selected=false
        eligible=true
        script=postinstall
        location=/
        localize en "Uninstall MicDock" "Remove MicDock" "Remove virtual microphone" \
           "Also remove the audio driver and its backup for all users of this Mac." \
           "Quit MicDock. This removes the copy installed in Applications by the MicDock installer. Recordings and settings are kept. The driver stays installed unless you select it in Customize. Before removing it, select a different microphone in Sound, Dictation and other apps." \
           "Your recordings and settings are unchanged. If you removed the driver, restart your Mac when convenient to unload it."
        localize zh-Hans "卸载 MicDock" "移除 MicDock" "移除虚拟麦克风" \
           "同时移除这台 Mac 上所有用户的驱动和驱动备份。" \
           "请先退出 MicDock。只移除由安装包安装在「应用程序」中的副本，保留录音和偏好设置。驱动默认保留。如需一并移除，请先在声音、听写和其他应用中选择其他麦克风，再勾选「自定义」中的虚拟麦克风。" \
           "录音和偏好设置已保留。如果移除了驱动，请在方便时重启 Mac 使其生效。"
    fi
    sed -e "s/@ACTION@/$action/g" -e "s/@BUILD@/$build/g" -e "s/@TEAM@/$team/g" \
        Installer/App/guard.sh >"$base/scripts/$script"
    chmod 755 "$base/scripts/$script"
    /bin/sh -n "$base/scripts/$script"
    package pkgbuild "$parts/$name.pkg" "${arguments[@]}" --scripts "$base/scripts" \
        --install-location "$location" --identifier "local.micdesk.pkg.$name" --version "$version"
    cat > "$base/Distribution" <<XML
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="2">
    <title>TITLE</title>
    <options customize="allow" require-scripts="true" hostArchitectures="$arch"/>
    <domains enable_anywhere="false" enable_currentUserHome="false" enable_localSystem="true"/>
    <volume-check><allowed-os-versions><os-version min="26.0"/></allowed-os-versions></volume-check>
    <welcome file="welcome.html" mime-type="text/html"/>
    <conclusion file="conclusion.html" mime-type="text/html"/>
    <script><![CDATA[
    function needsInput() {
        var path = "/Library/Audio/Plug-Ins/HAL/MicDeskInput.driver";
        if (!system.files.fileExistsAtPath(path)) return true;
        var info = system.files.plistAtPath(path + "/Contents/Info.plist");
        return !!info && info.CFBundleIdentifier === "local.micdesk.input.driver" &&
               Number(info.CFBundleVersion) > 0 && Number(info.CFBundleVersion) < $driver_build;
    }
    ]]></script>
    <choices-outline><line choice="application"/><line choice="microphone"/></choices-outline>
    <choice id="application" title="APP" enabled="false" selected="true">
        <pkg-ref id="local.micdesk.pkg.$name"/>
    </choice>
    <choice id="microphone" title="INPUT" description="DETAIL" start_selected="$selected" visible="$eligible" enabled="$eligible">
        <pkg-ref id="local.micdesk.pkg.$audio"/>
    </choice>
    <pkg-ref id="local.micdesk.pkg.$name" version="$version" auth="Root">#$name.pkg</pkg-ref>
    <pkg-ref id="local.micdesk.pkg.$audio" version="$driver" auth="Root" active="$eligible">#MicDock-$([[ $action == remove ]] && echo "Remove-")Input-component.pkg</pkg-ref>
</installer-gui-script>
XML
    package productbuild "$work/product/$filename.pkg" --distribution "$base/Distribution" \
        --resources "$base/resources" --package-path "$parts"
}
product install "MicDock-$version" app input
product remove MicDock-Uninstall remove-app remove-input
out="$PWD/dist/Installers-$version"
[[ ! -L "$out" ]] || fail "Invalid output folder."
mkdir -p "$out"
for package in "$work/product/"*.pkg "$app/Contents/Resources/Installers/"*.pkg; do
    dest="$out/${package##*/}"
    [[ ! -L "$dest" && ( ! -e "$dest" || -f "$dest" ) ]] || fail "Invalid destination."
    cp "$package" "$work/distribution.pkg"
    chmod 644 "$work/distribution.pkg"
    mv -f "$work/distribution.pkg" "$dest"
    echo "$dest"
done
if [[ -z "$identity" ]]; then echo "Local test packages only. No Developer ID Installer signature or notarization."; fi
