#!/bin/sh
# Template expanded by build_installers.sh. No untrusted argument selects a
# path. Do not launch the app, restart Core Audio or change user preferences.
set -eu
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
unset CDPATH
target=/Applications/MicDock.app
action=@ACTION@
incoming=@BUILD@
team='@TEAM@'
refuse() { echo "MicDock: $*" >&2; exit 1; }
[ "$#" -ge 3 ] && [ "$3" = "/" ] || refuse "Choose the startup disk."
if /usr/bin/pgrep -x 'MicDock|MicDesk' >/dev/null; then
    refuse "Quit MicDock before continuing."
elif [ "$?" -ne 1 ]; then
    refuse "Unable to check for a running MicDock app."
fi
[ -d /Applications ] && [ ! -L /Applications ] || refuse "Unsafe Applications folder."
[ ! -L "$target" ] || refuse "The target is a link."
[ -e "$target" ] || exit 0
validate() {
    app="$1"
    info="$app/Contents/Info.plist"
    [ -d "$app" ] && [ ! -L "$app" ] && [ ! -L "$app/Contents" ] &&
        [ -f "$info" ] && [ ! -L "$info" ] &&
        [ ! -L "$app/Contents/MacOS" ] && [ ! -L "$app/Contents/MacOS/MicDock" ] &&
        [ -x "$app/Contents/MacOS/MicDock" ] || return 1
    [ "$(plutil -extract CFBundleIdentifier raw "$info")" = local.micdesk.desktop ] &&
        [ "$(plutil -extract CFBundleExecutable raw "$info")" = MicDock ] &&
        [ "$(plutil -extract CFBundlePackageType raw "$info")" = APPL ] || return 1
    old="$(plutil -extract CFBundleVersion raw "$info")" || return 1
    case "$old" in ''|*[!0-9]*) return 1;; esac
    [ "$old" -gt 0 ] && [ "$old" -le "$incoming" ] || return 1
    requirement='identifier "local.micdesk.desktop"'
    if [ -n "$team" ]; then
        requirement="$requirement and anchor apple generic and certificate leaf[subject.OU] = \"$team\""
    fi
    codesign --verify --deep --strict --all-architectures -R="$requirement" "$app"
}
validate "$target" || refuse "Existing app is unrecognized, damaged, or newer than this installer."
[ "$action" = install ] && exit 0
[ "$action" = remove ] || refuse "Unknown operation."
# Never remove an app the user placed here by hand.
pkgutil --pkg-info local.micdesk.pkg.app >/dev/null 2>&1 || refuse "Missing installation receipt."
# Validate a second time *after* moving into a private directory, so a
# substitution at the public location can never lead to recursive deletion.
umask 077
stage="$(mktemp -d /Applications/.micdock-uninstall.XXXXXXXX)"
moved="$stage/MicDock.app"
if ! mv "$target" "$moved"; then rmdir "$stage"; exit 1; fi
if ! validate "$moved"; then
    if [ ! -e "$target" ] && [ ! -L "$target" ]; then mv "$moved" "$target" && rmdir "$stage"; fi
    refuse "The app changed during removal."
fi
rm -rf "$moved"
rmdir "$stage"
pkgutil --forget local.micdesk.pkg.app >/dev/null
