#!/bin/bash
# Build an independent Core Audio client. Never change defaults or save PCM.
set -euo pipefail
cd "$(dirname "$0")/.."
seconds=${1:-18}
if [[ $seconds != --build-only ]] && ! [[ $seconds =~ ^[1-9][0-9]{0,3}$ && $seconds -le 1800 ]]; then
    echo "Usage: $0 [seconds from 1 to 1800 | --build-only]" >&2
    exit 2
fi
b=.build/driver-check/MicDeskMeter.app
mkdir -p "$b/Contents/MacOS"
python3 - <<'PY'
import plistlib
with open('.build/driver-check/MicDeskMeter.app/Contents/Info.plist','wb') as f:
 plistlib.dump(dict(CFBundleExecutable='MicDeskMeter',CFBundleIdentifier='local.micdesk.inputmeter',CFBundleName='MicDeskMeter',CFBundlePackageType='APPL',LSUIElement=True,NSMicrophoneUsageDescription='仅检查 MicDesk 虚拟输入的电平和帧数，最长 30 分钟后自动关闭，不保存声音。'),f)
PY
xcrun clang -Wall -Werror -O2 -fobjc-arc -IDriver/Pipe/include Driver/InputMeter.m Driver/Pipe/MDPublisher.c -framework AVFoundation -framework Foundation -framework CoreAudio -o "$b/Contents/MacOS/MicDeskMeter"
codesign -s - --force "$b"
codesign --verify --strict "$b"
if [[ $seconds == --build-only ]]; then exit 0; fi
log="$(mktemp "$PWD/.build/driver-check/meter.XXXXXXXX")"
open -W -n --stdout "$log" --stderr "$log.err" "$b" --args "$seconds"
cat "$log"
cat "$log.err" >&2
grep -q '^Closed$' "$log"
