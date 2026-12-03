#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
tool="$(find "$root/.build/artifacts" -type f -name sign_update -print -quit)"
[[ -n "$tool" && -x "$tool" ]]
ditto -x -k "$root/dist/KongWriter-development.zip" "$scratch"
app="$scratch/KongWriter.app"
plist="$app/Contents/Info.plist"

# This key exists only in the runner's isolated test directory.
umask 077
cat > "$scratch/key.swift" <<'SWIFT'
import CryptoKit
import Foundation

let key = Curve25519.Signing.PrivateKey()
try key.rawRepresentation.base64EncodedData().write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
print(key.publicKey.rawRepresentation.base64EncodedString())
SWIFT
pub="$(swift "$scratch/key.swift" "$scratch/ed-key")"
/usr/libexec/PlistBuddy     -c "Add :SUPublicEDKey string $pub"     -c "Add :SUFeedURL string https://raw.githubusercontent.com/kongxiangruihello/KongWriter/kongwriter-updates/appcast.xml"     -c "Add :SURequireSignedFeed bool true"     -c "Add :SUVerifyUpdateBeforeExtraction bool true" "$plist"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
"$app/Contents/MacOS/KongWriter" --smoke-inline-updater

cat > "$scratch/appcast.xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel>
<title>KongWriter update test</title>
</channel></rss>
XML
"$tool" --ed-key-file "$scratch/ed-key" "$scratch/appcast.xml"
"$tool" --verify --ed-key-file "$scratch/ed-key" "$scratch/appcast.xml"
printf '\n<!-- Changed after signing. -->\n' >> "$scratch/appcast.xml"
if "$tool" --verify --ed-key-file "$scratch/ed-key" "$scratch/appcast.xml" >/dev/null 2>&1; then
    echo "A modified signed update feed unexpectedly passed verification." >&2
    exit 1
fi
echo "Sparkle framework and updater startup verified; modified signed feed rejected."
