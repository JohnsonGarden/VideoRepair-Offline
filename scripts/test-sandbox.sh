#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
app="$t/SandboxTest.app"
mkdir -p "$app/Contents/MacOS"
# Use a separate test-only bundle with the same shipping entitlements.
cp Info.plist "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleExecutable probe' "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier com.johnsongarden.videorepair-offline.security-test' "$app/Contents/Info.plist"
xcrun clang -Wall -Wextra -O2 Tests/network_probe.c -o "$t/control"
cp "$t/control" "$app/Contents/MacOS/probe"
cp "$t/control" "$app/Contents/MacOS/helper"
codesign --force --sign - --entitlements Helper.entitlements "$app/Contents/MacOS/helper"
codesign --force --sign - --entitlements App.entitlements "$app"
codesign --verify --deep --strict "$app"
python3 - "$t/control" "$app/Contents/MacOS/probe" "$app/Contents/MacOS/helper" <<'PY'
import socket, subprocess, sys
with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
    s.bind(("127.0.0.1", 0))
    s.listen(8)
    port = str(s.getsockname()[1])
    subprocess.run([sys.argv[1], "allow", port], check=True, timeout=15)
    subprocess.run([sys.argv[2], "parent", port, sys.argv[3]], check=True, timeout=15)
print("PASS: positive control connected; signed parent and inherited child denied")
PY
