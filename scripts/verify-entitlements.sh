#!/bin/bash
set -euo pipefail
app="$1"
for name in VideoRepairOffline ffmpeg ffprobe untrunc; do
  path="$app/Contents/MacOS/$name"
  codesign --verify --strict "$path"
  t=$(mktemp)
  codesign -d --entitlements :- "$path" > "$t" 2>/dev/null
  python3 - "$t" "$name" <<'PY'
import plistlib,sys
with open(sys.argv[1],'rb') as f: p=plistlib.load(f)
expected={"com.apple.security.app-sandbox", "com.apple.security.files.user-selected.read-write" if sys.argv[2]=="VideoRepairOffline" else "com.apple.security.inherit"}
assert set(p)==expected and all(p.values()), p
PY
  rm "$t"
done
