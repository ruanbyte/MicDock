#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
case "${1:-run}" in
  run|--debug|--verify|--json) ;;
  --installer) exec bash script/build_installers.sh ;;
  --test-p1)
    export MICDESK_SOAK=1
    exec swift test -c release
    ;;
  --dmg|--preview-local|--package-lab|--lab|--package|--app|--package-local|--app-local)
    product=MicDock
    plist=Resources/Desk-Info.plist
    if [[ "$1" == *-lab || "$1" == --lab ]]; then
      product=MicDeskLab
      plist=Resources/Lab-Info.plist
    fi
    if [[ "$1" != --preview-local && "$1" != --dmg ]] && pgrep -x "$product" >/dev/null; then
      echo "请先退出正在运行的 ${product}，保留当前试听和测试结果。" >&2
      exit 1
    fi
    if [[ "$product" == MicDock && -n "${MICDOCK_APPLICATION_IDENTITY:-}" ]]; then
      # Never ship an offline build or an accidental staging channel.
      source script/update_channel.sh
    fi
    swift build -j 4 -c release --product "$product"
    binary="$(swift build -c release --show-bin-path)/$product"
    mkdir -p dist
    temp="$(mktemp -d .build/package.XXXXXXXX)"
    if [[ "$1" == --dmg ]]; then
      trap 'rm -rf "$temp"' EXIT
    fi
    bundle="$temp/$product.app"
    destination="dist"
    if [[ "$1" == --preview-local ]]; then
      version="$(plutil -extract CFBundleShortVersionString raw "$plist")"
      destination="dist/Preview-$version"
      mkdir -p "$destination"
      [[ ! -L "$destination" ]]
      if pgrep -f "$PWD/$destination/$product.app/Contents/MacOS/$product" >/dev/null; then
        echo "Close the preview before rebuilding it." >&2; exit 1
      fi
    fi
    app="$destination/$product.app"
    mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
    cp "$binary" "$bundle/Contents/MacOS/"
    # SwiftPM release builds can retain absolute local paths in debug symbols.
    # Strip the staged copy, never the SwiftPM product or an installed app.
    if [[ "$1" == --dmg || -n "${MICDOCK_APPLICATION_IDENTITY:-}" ]]; then
      executable="$bundle/Contents/MacOS/$product"
      if codesign -d "$executable" >/dev/null 2>&1; then codesign --remove-signature "$executable"; fi
      /usr/bin/strip -S "$executable"
      if LC_ALL=C grep -aq '/Users/' "$executable"; then
        echo "Build contains a home path after stripping symbols" >&2; exit 1
      fi
    fi
    cp "$plist" "$bundle/Contents/Info.plist"
    if [[ "$product" == MicDock ]]; then
      xcrun swift script/app_icon.swift "$temp/MicDock.iconset"
      iconutil -c icns "$temp/MicDock.iconset" -o "$bundle/Contents/Resources/MicDock.icns"
      cp Resources/Brand/MicDock-Menu*.png "$bundle/Contents/Resources/"
      cp -R Resources/{en,zh-Hans}.lproj "$bundle/Contents/Resources/"
      plutil -insert MicDockDriverVersion -string "$(plutil -extract CFBundleShortVersionString raw Driver/Info.plist)" "$bundle/Contents/Info.plist"
      plutil -insert MicDockDriverBuild -string "$(plutil -extract CFBundleVersion raw Driver/Info.plist)" "$bundle/Contents/Info.plist"
      bash script/build_driver_packages.sh "$bundle/Contents/Resources/Installers" >"$temp/drivers.log"
    fi
    cp LICENSE THIRD_PARTY_NOTICES.md "$bundle/Contents/Resources/"
    cp Vendor/liblc3/LICENSE "$bundle/Contents/Resources/liblc3-LICENSE.txt"
    cp Vendor/liblc3/UPSTREAM.md "$bundle/Contents/Resources/liblc3-UPSTREAM.md"
    plutil -lint "$bundle/Contents/Info.plist"
    # Keep the local desktop identity stable across builds. Never substitute
    # an ad hoc signature if the configured development identity is absent.
    identity=-
    if [[ "$product" == MicDock && -n "${MICDOCK_APPLICATION_IDENTITY:-}" ]]; then
      identity="$MICDOCK_APPLICATION_IDENTITY"
      [[ -n "${MICDOCK_INSTALLER_IDENTITY:-}" ]] || { echo "Missing installer signing identity" >&2; exit 1; }
    elif [[ "$product" == MicDock && "$1" != --dmg && -f .local/desktop-signing-id ]]; then
      identity="$(cat .local/desktop-signing-id)"
      [[ "$identity" =~ ^[0-9a-fA-F]{40}$ ]] || { echo "Invalid desktop signing identity" >&2; exit 1; }
    fi
    if [[ "$product" == MicDock ]]; then
      bash script/sparkle_embed.sh "$bundle" "$(dirname "$binary")" "$identity"
    fi
    if [[ "$product" == MicDock && -n "${MICDOCK_APPLICATION_IDENTITY:-}" ]]; then
      codesign --sign "$identity" --timestamp --options runtime --entitlements Resources/MicDock.entitlements "$bundle"
      requirement='anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'
      codesign --verify --strict --all-architectures -R="$requirement" "$bundle"
    else
      codesign --sign "$identity" --timestamp=none "$bundle"
    fi
    codesign --verify --deep --strict "$bundle"
    if [[ "$1" == --dmg ]]; then
      bash script/dmg/build.sh "$PWD/$bundle"
      exit 0
    fi
    if [[ -e "$app" || -L "$app" ]]; then
      [[ ! -L "$app" && "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" == "$(plutil -extract CFBundleIdentifier raw "$plist")" ]]
      mv "$app" "$temp/previous.app"
    fi
    if ! mv "$bundle" "$app"; then
      if [[ -d "$temp/previous.app" ]]; then mv "$temp/previous.app" "$app"; fi
      exit 1
    fi
    # Never leave a second registered copy inside the preview scratch folder.
    if [[ "$1" == --preview-local || ! -d "$temp/previous.app" ]]; then rm -rf "$temp"; fi
    echo "$PWD/$app"
    if [[ "$1" == --lab || "$1" == --app || "$1" == --app-local ]]; then exec /usr/bin/open -n "$app"; fi
    exit 0
    ;;
  *) echo "Usage: $0 [--json|--verify|--debug|--installer|--dmg|--test-p1|--preview-local|--package-lab|--lab|--package|--app|--package-local|--app-local]" >&2; exit 2 ;;
esac
# The original read-only probe remains the default.
swift build --product micdesk-probe >&2
binary="$(swift build --show-bin-path)/micdesk-probe"
case "${1:-run}" in
  --debug) exec lldb -- "$binary" ;;
  --verify) swift test >&2; exec "$binary" ;;
  --json) exec "$binary" --json ;;
  run) exec "$binary" ;;
esac
