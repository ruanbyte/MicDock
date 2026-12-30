#!/bin/bash
# This local host never uses HAL client APIs. No installation or launchctl.
set -euo pipefail
cd "$(dirname "$0")/.."
out="$PWD/.build/driver-check"
bundle="$out/MicDeskInput.driver"
binary="$bundle/Contents/MacOS/MicDeskInput"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
cp Driver/Info.plist "$bundle/Contents/"
cp LICENSE "$bundle/Contents/Resources/"
plutil -lint "$bundle/Contents/Info.plist"

flags=(-std=c11 -Wall -Werror -O2 -mmacosx-version-min=26.0 -IDriver/Pipe -IDriver/Pipe/include)
xcrun clang "${flags[@]}" -fvisibility=hidden -bundle Driver/MicDeskInput.c Driver/Pipe/MDPipe.c \
    -framework CoreFoundation -o "$binary"
codesign --force --sign - --timestamp=none "$bundle"
codesign --verify --strict "$bundle"

# Resolve the real application's three HAL calls to the in-process host only.
xcrun clang "${flags[@]}" -DAudioObjectGetPropertyData=TestGet -DAudioObjectSetPropertyData=TestSet \
    -DAudioObjectIsPropertySettable=TestWritable -c Driver/Pipe/MDPublisher.c -o "$out/Publisher.o"
xcrun clang "${flags[@]}" Driver/OfflineHost.c "$out/Publisher.o" -framework CoreFoundation -o "$out/OfflineHost"
if nm -u "$binary" "$out/OfflineHost" | grep '_AudioObject'; then
    echo "Unexpected system HAL import" >&2
    exit 1
fi
"$out/OfflineHost" "$bundle"
