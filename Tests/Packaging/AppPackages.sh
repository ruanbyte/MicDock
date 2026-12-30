#!/bin/bash
# Read-only Apple Installer inspection. The package scripts below run ONLY
# after redirecting the target, receipts and process checks to a scratch tree.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
cd "$(dirname "$0")/../.."
[[ "$EUID" != 0 ]] || { echo "Run package checks as a normal user." >&2; exit 1; }
version="$(plutil -extract CFBundleShortVersionString raw Resources/Desk-Info.plist)"
build="$(plutil -extract CFBundleVersion raw Resources/Desk-Info.plist)"
source="$PWD/dist/Installers-$version"
work=$(mktemp -d /private/tmp/micdock-package.XXXXXXXX)
trap 'rm -rf "$work"' EXIT
for kind in "$version" Uninstall Input Restore-Input Remove-Input; do
    archive="$source/MicDock-$kind.pkg"
    dir="$work/$kind"
    pkgutil --expand-full "$archive" "$dir"
    /usr/sbin/installer -showChoicesXML -pkg "$archive" -target / >"$dir/choices.plist"
    plutil -lint "$dir/choices.plist" >/dev/null
    for language in en zh-Hans; do
        resources="$dir/Resources/$language.lproj"
        plutil -lint "$resources/Localizable.strings" >/dev/null
        [[ -s "$resources/welcome.html" && -s "$resources/conclusion.html" ]]
    done
done
main="$work/$version/app.pkg"
app="$main/Payload/MicDock.app"
info="$main/PackageInfo"
[[ "$(plutil -extract CFBundleVersion raw "$app/Contents/Info.plist")" == "$build" ]]
[[ "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" == local.micdesk.desktop ]]
[[ "$(plutil -extract MicDockDriverBuild raw "$app/Contents/Info.plist")" == "$(plutil -extract CFBundleVersion raw Driver/Info.plist)" ]]
[[ "$(plutil -extract MicDockDriverVersion raw "$app/Contents/Info.plist")" == "$(plutil -extract CFBundleShortVersionString raw Driver/Info.plist)" ]]
[[ "$(find "$main/Payload" -mindepth 1 -maxdepth 1 |wc -l)" -eq 1 ]]
grep -q 'relocatable="false"' "$info"
grep -q 'install-location="/Applications"' "$info"
grep -q '<upgrade-bundle>' "$info"
grep -q '<strict-identifier>' "$info"
grep -q 'active="needsInput()"' "$work/$version/Distribution"
codesign --verify --deep --strict "$app"
for file in MicDock-{Input,Remove-Input,Restore-Input}.pkg; do
    cmp "$app/Contents/Resources/Installers/$file" "$source/$file"
done
for pkg in "$work/$version" "$work/Uninstall"; do
    [[ "$(plutil -extract 0.childItems.0.choiceIsEnabled raw "$pkg/choices.plist")" == false ]]
    [[ "$(plutil -extract 0.childItems.0.choiceIsSelected raw "$pkg/choices.plist")" == 1 ]]
done
[[ "$(plutil -extract 0.childItems.1.choiceIsSelected raw "$work/Uninstall/choices.plist")" == 0 ]]
# Use the actual Installer evaluator with a temporary HAL path. These
# invocations only describe choices. No application or driver is installed.
pkgutil --expand "$source/MicDock-$version.pkg" "$work/simulation"
sed -i '' "s|/Library/Audio/Plug-Ins/HAL/MicDeskInput.driver|$work/input.driver|g" "$work/simulation/Distribution"
pkgutil --flatten "$work/simulation" "$work/simulation.pkg"
check_choice() {
    local plist="$work/simulated.plist" field=0.childItems.1
    /usr/sbin/installer -showChoicesXML -pkg "$work/simulation.pkg" -target / >"$plist"
    [[ "$(plutil -extract "$field.choiceIsVisible" raw "$plist")" == "$1" ]]
    [[ "$(plutil -extract "$field.choiceIsEnabled" raw "$plist")" == "$1" ]]
    if [[ "$1" == true ]]; then
        [[ "$(plutil -extract "$field.choiceIsSelected" raw "$plist")" == 1 ]]
        [[ "$(plutil -extract "$field.pathsOfActivePackagesInChoice.0" raw "$plist")" == *MicDock-Input-component.pkg ]]
    else
        [[ "$(plutil -extract "$field.pathsOfActivePackagesInChoice" json -o - "$plist")" == '[]' ]]
    fi
}
check_choice true
mkdir -p "$work/input.driver/Contents"
input="$work/input.driver/Contents/Info.plist"
cp Driver/Info.plist "$input"
current=$(plutil -extract CFBundleVersion raw "$input")
check_choice false
plutil -replace CFBundleVersion -string "$((current+1))" "$input"
check_choice false
plutil -replace CFBundleVersion -string 1 "$input"
check_choice true
plutil -replace CFBundleIdentifier -string other.product "$input"
check_choice false

mkdir "$work/Applications"
target="$work/Applications/MicDock.app"
# Keep all paths and the real receipt database outside of the test process.
make_fixture() {
    local fixture="$work/$2.sh"
    sed -e "s@/Applications@$work/Applications@g" \
        -e "s|/usr/bin/pgrep|$work/simulate-running|g" \
        -e "s|pkgutil --|$work/receipt --|g" "$1" >"$fixture"
    grep -Fxq "target=$target" "$fixture"
    ! grep -qE '(^|[= "])/Applications|pkgutil |/usr/bin/pgrep' "$fixture"
    /bin/sh -n "$fixture"
}
make_fixture "$main/Scripts/preinstall" install
make_fixture "$work/Uninstall/remove-app.pkg/Scripts/postinstall" remove
cat >"$work/simulate-running" <<'SH'
#!/bin/sh
test -e "$(dirname "$0")/running"
SH
cat >"$work/receipt" <<'SH'
#!/bin/sh
file="$(dirname "$0")/has-receipt"
[ "$2" = local.micdesk.pkg.app ] && [ -e "$file" ] || exit 1
if [ "$1" = --forget ]; then rm "$file"; fi
SH
chmod 755 "$work/simulate-running" "$work/receipt"
run_fixture() { /bin/sh "$work/$1.sh" dummy dummy "${2:-/}"; }
reject() {
    if run_fixture "$@" >"$work/negative.log" 2>&1; then echo "Unexpected approval: $*" >&2; exit 1; fi
}
reject install /Volumes/External
reject remove /Volumes/External
touch "$work/running"
reject install
reject remove
rm "$work/running"
run_fixture install
ln -s "$app" "$target"
reject install
reject remove
unlink "$target"
ditto "$app" "$target"
run_fixture install
reject remove
touch "$work/has-receipt"
touch "$work/Applications/keep-me" "$work/user-recording"
plutil -replace CFBundleVersion -string "$((build+1))" "$target/Contents/Info.plist"
reject install
reject remove
plutil -replace CFBundleIdentifier -string other.product "$target/Contents/Info.plist"
reject install
reject remove
rm -rf "$target"
ditto "$app" "$target"
echo 'damaged' >> "$target/Contents/Resources/Installers/MicDock-Input.pkg"
reject install
reject remove
rm -rf "$target"
ditto "$app" "$target"
run_fixture remove
run_fixture remove
[[ ! -e "$target" && ! -e "$work/has-receipt" && -f "$work/Applications/keep-me" && -f "$work/user-recording" ]]
echo "PASS: Installer choices, sealed app + three driver packages, preflight, refusal paths and isolated removal."
