#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -f "$tmp/check_chat"; rmdir "$tmp"' EXIT
swiftc -swift-version 6 -parse-as-library \
  Sources/MicDeskApp/Services/{AppDictation,ComposerAccess,ConfirmedSend,Dictation,ReviewAction,ReviewTiming,TelegramComposer}.swift \
  Sources/MicDeskApp/Views/SendHUD.swift script/check_chat.swift -o "$tmp/check_chat"
"$tmp/check_chat" "$@"
