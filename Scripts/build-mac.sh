#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ ! -s Vendor/lib/macosx/libarivelnatd.a ]]; then
    ./Scripts/build-tdlib.sh macosx
fi
build=Build/MacDistribution
xcodebuild -project Arivelna.xcodeproj -scheme Arivelna -configuration Release \
    -destination 'platform=macOS,arch=arm64' -derivedDataPath "$build" build
app="$build/Build/Products/Release/Arivelna.app"
codesign --verify --deep --strict "$app"
output=Build/Arivelna-macOS
mkdir -p "$output"
ditto "$app" "$output/Arivelna.app"
cp Vendor/{OpenSSL,TDLib}-LICENSE.txt MAC.md "$output/"
codesign --verify --deep --strict "$output/Arivelna.app"
printf 'Готово — %s/%s/Arivelna.app\n' "$PWD" "$output"
