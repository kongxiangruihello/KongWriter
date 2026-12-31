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
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Frameworks"
sparkle_framework="$(find "$root/.build/artifacts" -type d -name Sparkle.framework -print -quit)"
[[ -n "$sparkle_framework" ]] || { echo "Sparkle framework was not resolved." >&2; exit 1; }
ditto "$sparkle_framework" "$app/Contents/Frameworks/Sparkle.framework"
otool -l "$binary_directory/KongWriter" | grep -F '@executable_path/../Frameworks' >/dev/null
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
if [[ "${KONGWRITER_RELEASE_TAG:-}" == v0.3.23 ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion 67" -c "Set :CFBundleShortVersionString 0.3.23" \
        -c "Set :KongWriterReleaseTag v0.3.23" "$app/Contents/Info.plist"
elif [[ "${KONGWRITER_RELEASE_TAG:-}" == v0.3.22 ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion 66" -c "Set :CFBundleShortVersionString 0.3.22" \
        -c "Set :KongWriterReleaseTag v0.3.22" "$app/Contents/Info.plist"
elif [[ "${KONGWRITER_RELEASE_TAG:-}" == v0.3.21 ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion 65" -c "Set :CFBundleShortVersionString 0.3.21" \
        -c "Set :KongWriterReleaseTag v0.3.21" "$app/Contents/Info.plist"
elif [[ "${KONGWRITER_RELEASE_TAG:-}" == v0.3.20 ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion 64" -c "Set :CFBundleShortVersionString 0.3.20" \
        -c "Set :KongWriterReleaseTag v0.3.20" "$app/Contents/Info.plist"
elif [[ "${KONGWRITER_RELEASE_TAG:-}" == v0.3.19 ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion 63" -c "Set :CFBundleShortVersionString 0.3.19" \
        -c "Set :KongWriterReleaseTag v0.3.19" "$app/Contents/Info.plist"
elif [[ "${KONGWRITER_RELEASE_TAG:-}" == v0.3.18 ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion 62" -c "Set :CFBundleShortVersionString 0.3.18" \
        -c "Set :KongWriterReleaseTag v0.3.18" "$app/Contents/Info.plist"
elif [[ "${KONGWRITER_RELEASE_TAG:-}" == v0.3.17 ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion 61" -c "Set :CFBundleShortVersionString 0.3.17" \
        -c "Set :KongWriterReleaseTag v0.3.17" "$app/Contents/Info.plist"
elif [[ "${KONGWRITER_RELEASE_TAG:-}" == v0.3.16 ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion 60" -c "Set :CFBundleShortVersionString 0.3.16" \
        -c "Set :KongWriterReleaseTag v0.3.16" "$app/Contents/Info.plist"
elif [[ "${KONGWRITER_RELEASE_TAG:-}" == v0.3.15 ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion 59" -c "Set :CFBundleShortVersionString 0.3.15" \
        -c "Set :KongWriterReleaseTag v0.3.15" "$app/Contents/Info.plist"
elif [[ "${KONGWRITER_RELEASE_TAG:-}" == v0.3.14 ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion 58" -c "Set :CFBundleShortVersionString 0.3.14" \
        -c "Set :KongWriterReleaseTag v0.3.14" "$app/Contents/Info.plist"
elif [[ "${KONGWRITER_RELEASE_TAG:-}" == v0.3.13 ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion 57" -c "Set :CFBundleShortVersionString 0.3.13" \
        -c "Set :KongWriterReleaseTag v0.3.13" "$app/Contents/Info.plist"
elif [[ "${KONGWRITER_RELEASE_TAG:-}" == v0.3.12 ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion 56" -c "Set :CFBundleShortVersionString 0.3.12" \
        -c "Set :KongWriterReleaseTag v0.3.12" "$app/Contents/Info.plist"
elif [[ "${KONGWRITER_RELEASE_TAG:-}" == v0.3.11 ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion 55" -c "Set :CFBundleShortVersionString 0.3.11" \
        -c "Set :KongWriterReleaseTag v0.3.11" "$app/Contents/Info.plist"
elif [[ "${KONGWRITER_RELEASE_TAG:-}" == v0.3.10 ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion 54" -c "Set :CFBundleShortVersionString 0.3.10" \
        -c "Set :KongWriterReleaseTag v0.3.10" "$app/Contents/Info.plist"
elif [[ "${KONGWRITER_RELEASE_TAG:-}" == v0.3.9 ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion 53" -c "Set :CFBundleShortVersionString 0.3.9" \
        -c "Set :KongWriterReleaseTag v0.3.9" "$app/Contents/Info.plist"
elif [[ "${KONGWRITER_RELEASE_TAG:-}" == v0.3.8 ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion 52" -c "Set :CFBundleShortVersionString 0.3.8" \
        -c "Set :KongWriterReleaseTag v0.3.8" "$app/Contents/Info.plist"
elif [[ "${KONGWRITER_RELEASE_TAG:-}" == v0.3.7 ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion 51" -c "Set :CFBundleShortVersionString 0.3.7" \
        -c "Set :KongWriterReleaseTag v0.3.7" "$app/Contents/Info.plist"
elif [[ "${KONGWRITER_RELEASE_TAG:-}" == v0.3.6 ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion 50" -c "Set :CFBundleShortVersionString 0.3.6" \
        -c "Set :KongWriterReleaseTag v0.3.6" "$app/Contents/Info.plist"
elif [[ "${KONGWRITER_RELEASE_TAG:-}" == v0.3.5 ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion 49" -c "Set :CFBundleShortVersionString 0.3.5" \
        -c "Set :KongWriterReleaseTag v0.3.5" "$app/Contents/Info.plist"
elif [[ "${KONGWRITER_RELEASE_TAG:-}" == v0.3.4 ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion 48" -c "Set :CFBundleShortVersionString 0.3.4" \
        -c "Set :KongWriterReleaseTag v0.3.4" "$app/Contents/Info.plist"
elif [[ "${KONGWRITER_RELEASE_TAG:-}" == v0.3.3 ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion 47" -c "Set :CFBundleShortVersionString 0.3.3" \
        -c "Set :KongWriterReleaseTag v0.3.3" "$app/Contents/Info.plist"
elif [[ "${KONGWRITER_RELEASE_TAG:-}" == v0.3.2 ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion 46" -c "Set :CFBundleShortVersionString 0.3.2" \
        -c "Set :KongWriterReleaseTag v0.3.2" "$app/Contents/Info.plist"
elif [[ "${KONGWRITER_RELEASE_TAG:-}" == v0.3.1 ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion 45" -c "Set :CFBundleShortVersionString 0.3.1" \
        -c "Set :KongWriterReleaseTag v0.3.1" "$app/Contents/Info.plist"
elif [[ "${KONGWRITER_RELEASE_TAG:-}" == v0.3.0 ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion 44" -c "Set :CFBundleShortVersionString 0.3.0" \
        -c "Set :KongWriterReleaseTag v0.3.0" "$app/Contents/Info.plist"
elif [[ "${KONGWRITER_RELEASE_TAG:-}" == v0.2.3 ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion 43" -c "Set :CFBundleShortVersionString 0.2.3" \
        -c "Set :KongWriterReleaseTag v0.2.3" "$app/Contents/Info.plist"
elif [[ "${KONGWRITER_RELEASE_TAG:-}" == v0.2.2 ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion 42" -c "Set :CFBundleShortVersionString 0.2.2" \
        -c "Set :KongWriterReleaseTag v0.2.2" "$app/Contents/Info.plist"
elif [[ "${KONGWRITER_RELEASE_TAG:-}" == v0.2.1 ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion 41" -c "Set :CFBundleShortVersionString 0.2.1" \
        -c "Set :KongWriterReleaseTag v0.2.1" "$app/Contents/Info.plist"
elif [[ "${KONGWRITER_RELEASE_TAG:-}" == v0.2.0 ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion 40" -c "Set :CFBundleShortVersionString 0.2.0" \
        -c "Set :KongWriterReleaseTag v0.2.0" "$app/Contents/Info.plist"
elif [[ -n "${KONGWRITER_RELEASE_TAG:-}" ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString 0.1.0" "$app/Contents/Info.plist"
    [[ "$KONGWRITER_RELEASE_TAG" =~ ^v0\.1\.0-alpha\.([5-9]|1[0-9]|2[0-9]|3[0-9])$ ]]
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${BASH_REMATCH[1]}" \
        -c "Set :KongWriterReleaseTag $KONGWRITER_RELEASE_TAG" "$app/Contents/Info.plist"
fi
plutil -lint "$app/Contents/Info.plist"
public_key="${KONGWRITER_SPARKLE_PUBLIC_KEY:-}"
identity="${KONGWRITER_SIGN_IDENTITY:-}"
profile="${KONGWRITER_NOTARY_PROFILE:-}"
if [[ -n "$identity$profile" && ( -z "$identity" || -z "$profile" || "$identity" == "-" ) ]]; then
    echo "Developer ID signing and notarization must be configured together." >&2
    exit 1
fi
if [[ -n "$public_key" ]]; then
    python3 - "$public_key" <<'PYKEY'
import base64
import sys
key = base64.b64decode(sys.argv[1], validate=True)
assert len(key) == 32 and any(key), "Invalid Sparkle public key"
PYKEY
    /usr/libexec/PlistBuddy         -c "Add :SUPublicEDKey string $public_key"         -c "Add :SUFeedURL string https://raw.githubusercontent.com/kongxiangruihello/KongWriter/kongwriter-updates/appcast.xml"         -c "Add :SURequireSignedFeed bool true"         -c "Add :SUVerifyUpdateBeforeExtraction bool true" "$app/Contents/Info.plist"

fi

if [[ -n "$identity" ]]; then
    framework="$app/Contents/Frameworks/Sparkle.framework"
    while IFS= read -r -d '' helper; do
        codesign --force --timestamp --options runtime --sign "$identity" "$helper"
    done < <(find "$framework/Versions" -depth \( -type d \( -name '*.xpc' -o -name '*.app' \) -o -type f -name Autoupdate \) -print0)
    codesign --force --timestamp --options runtime --sign "$identity" "$framework"
    codesign --force --timestamp --options runtime --sign "$identity" "$app"

    notarization_zip="$(mktemp -d)"
    trap 'rm -rf "$staging" "$notarization_zip"' EXIT
    ditto -c -k --sequesterRsrc --keepParent "$app" "$notarization_zip/KongWriter.zip"
    xcrun notarytool submit "$notarization_zip/KongWriter.zip" --keychain-profile "$profile" --wait
    xcrun stapler staple "$app"
    xcrun stapler validate "$app"
else
    codesign --force --sign - "$app"
fi

if [[ -n "$public_key" ]]; then
    "$app/Contents/MacOS/KongWriter" --smoke-inline-updater
fi
plutil -lint "$app/Contents/Info.plist"
codesign --verify --deep --strict "$app"
"$app/Contents/MacOS/KongWriter" --smoke-test

ditto -c -k --sequesterRsrc --keepParent "$app" "$destination/KongWriter-development.zip"
hdiutil create -ov -format UDZO -volname KongWriter -srcfolder "$staging" "$destination/KongWriter-development.dmg"
# diskimages-helper can keep the freshly created inode locked for minutes.
# Verify a byte-for-byte copy in our private temporary directory. Never
# publish an image if its contents differ from the verified bytes.
image="$destination/KongWriter-development.dmg"
check_image="$staging/check.dmg"
cat "$image" > "$check_image"
cmp "$image" "$check_image"
for delay in 1 2 4 8 16 30 0; do
    if verification=$(LC_ALL=C hdiutil verify "$check_image" 2>&1); then
        printf '%s\n' "$verification"
        break
    fi
    printf '%s\n' "$verification" >&2
    if [[ "$delay" == 0 || "$verification" != *"Resource temporarily unavailable"* ]]; then
        exit 1
    fi
    sleep "$delay"
done
cmp "$image" "$check_image"
unzip -tq "$destination/KongWriter-development.zip"

cd "$destination"
shasum -a 256 KongWriter-development.zip KongWriter-development.dmg > SHA256SUMS
shasum -a 256 -c SHA256SUMS
