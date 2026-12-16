#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $(uname -s) == Darwin && $(uname -m) == arm64 ]]
[[ -f Engines/SHA256SUMS && -d .build/notices ]]
awk 'NF!=2 || length($1)!=64 || $1 ~ /[^0-9a-fA-F]/ || $2 !~ /^(ffmpeg|ffprobe|untrunc)$/ || seen[$2]++ {exit 1} END {if(NR!=3) exit 1}' Engines/SHA256SUMS
(cd Engines; shasum -a 256 -c SHA256SUMS)
mkdir -p dist
app="dist/VideoRepairOffline.app"
[[ ! -e "$app" && ! -e dist/VideoRepairOffline-arm64.dmg ]]
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/ThirdParty"
cp Info.plist "$app/Contents/Info.plist"
cp .build/notices/* "$app/Contents/Resources/ThirdParty/"
cp LICENSE "$app/Contents/Resources/ThirdParty/App-LICENSE.txt"
cp Engines/SHA256SUMS "$app/Contents/Resources/ThirdParty/unsigned-engine-SHA256SUMS"
for engine in ffmpeg ffprobe untrunc; do
    [[ -f Engines/$engine && ! -L Engines/$engine ]]
    lipo "Engines/$engine" -verify_arch arm64
    otool -L "Engines/$engine" | awk 'NR>1 && $1 !~ /^\/usr\/lib\// && $1 !~ /^\/System\/Library\// {bad=1} END {exit bad}'
    cp "Engines/$engine" "$app/Contents/MacOS/$engine"
    chmod 755 "$app/Contents/MacOS/$engine"
    codesign --force --sign - --entitlements Helper.entitlements "$app/Contents/MacOS/$engine"
done
xcrun swiftc -swift-version 5 -target arm64-apple-macos13.0 -O Sources/*.swift -o "$app/Contents/MacOS/VideoRepairOffline"
codesign --force --sign - --entitlements App.entitlements "$app"
codesign --verify --deep --strict --verbose=2 "$app"
"$app/Contents/MacOS/VideoRepairOffline" --self-test
bash scripts/verify-entitlements.sh "$app"
# Include corresponding source and build scripts alongside binaries.
mkdir -p .build/source-package
git -C .build/upstream/ffmpeg archive --format=tar.gz --prefix=ffmpeg/ HEAD > .build/source-package/ffmpeg-source.tar.gz
git -C .build/upstream/untrunc archive --format=tar.gz --prefix=untrunc/ HEAD > .build/source-package/untrunc-source.tar.gz
git archive --format=tar.gz --prefix=VideoRepairOffline/ HEAD > .build/source-package/app-source.tar.gz
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
ditto "$app" "$stage/VideoRepairOffline.app"
ln -s /Applications "$stage/Applications"
mkdir "$stage/Corresponding Source"
cp .build/source-package/* "$stage/Corresponding Source/"
cp README.md "$stage/Read Me.txt"
hdiutil create -volname "VideoRepair Offline" -srcfolder "$stage" -format UDZO -ov dist/VideoRepairOffline-arm64.dmg
hdiutil verify dist/VideoRepairOffline-arm64.dmg
(cd dist; shasum -a 256 VideoRepairOffline-arm64.dmg > SHA256SUMS)
