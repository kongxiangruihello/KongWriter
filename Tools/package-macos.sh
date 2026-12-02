#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
destination="$root/dist"
mkdir -p "$destination"

staging="$(mktemp -d)"
trap 'rm -rf "$staging"' EXIT
swift build -c release --product KongWriter
binary_directory="$(swift build -c release --show-bin-path)"
app="$staging/KongWriter.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
iconset="$staging/KongWriter.iconset"
mkdir -p "$iconset"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" Assets/KongWriterIcon.png --out "$iconset/icon_${size}x${size}.png" >/dev/null
    twice=$((size * 2))
    sips -z "$twice" "$twice" Assets/KongWriterIcon.png --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$app/Contents/Resources/KongWriter.icns"
rm -r "$iconset"
cp "$binary_directory/KongWriter" "$app/Contents/MacOS/KongWriter"
cp Tools/Info.plist "$app/Contents/Info.plist"
plutil -lint "$app/Contents/Info.plist"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
"$app/Contents/MacOS/KongWriter" --smoke-test

ditto -c -k --keepParent "$app" "$destination/KongWriter-development.zip"
hdiutil create -ov -format UDZO -volname KongWriter -srcfolder "$staging" "$destination/KongWriter-development.dmg"
hdiutil verify "$destination/KongWriter-development.dmg"
unzip -tq "$destination/KongWriter-development.zip"

cd "$destination"
shasum -a 256 KongWriter-development.zip KongWriter-development.dmg > SHA256SUMS
shasum -a 256 -c SHA256SUMS
