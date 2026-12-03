#!/bin/bash
set -euo pipefail

[[ "$#" -eq 3 ]] || { echo "Usage: bash Tools/make-sparkle-feed.sh TAG UPDATE.zip NEW-appcast.xml" >&2; exit 2; }
root="$(cd "$(dirname "$0")/.." && pwd)"
tag="$1"
archive="$2"
output="$3"
[[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ && -f "$archive" && ! -e "$output" ]]
name="KongWriter-$tag-macos-arm64.zip"
[[ "$(basename "$archive")" == "$name" && "$output" == *.xml ]]

generator="$(find "$root/.build/artifacts" -type f -name generate_appcast -print -quit)"
signer="$(find "$root/.build/artifacts" -type f -name sign_update -print -quit)"
[[ -n "$generator" && -x "$generator" && -n "$signer" && -x "$signer" ]]
prefix="https://github.com/kongxiangruihello/KongWriter/releases/download/$tag"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
mkdir "$scratch/archives"
cp "$archive" "$scratch/archives/$name"
args=(--maximum-deltas 0 --download-url-prefix "$prefix/" -o "$scratch/appcast.xml")
key_file="${KONGWRITER_SPARKLE_PRIVATE_KEY_FILE:-}"
key_args=()
if [[ -n "$key_file" ]]; then
    [[ -f "$key_file" ]]
    key_args=(--ed-key-file "$key_file")
fi
if [[ "$tag" == *-* ]]; then args+=(--channel prerelease); fi

"$generator" "${key_args[@]}" "${args[@]}" "$scratch/archives"
"$signer" --verify "${key_args[@]}" "$scratch/appcast.xml"
python3 - "$scratch/appcast.xml" "$prefix/$name" "$tag" "$output" <<'PY'
from pathlib import Path
import base64
import sys
from xml.etree import ElementTree

feed, expected_url, tag, output = sys.argv[1:]
namespace = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
root = ElementTree.parse(feed).getroot()
item = root.find("channel/item")
assert item is not None, "The appcast is missing its update item"
assert item.findtext(namespace + "channel") == ("prerelease" if "-" in tag else None)
asset = item.find("enclosure")
assert asset is not None and asset.get("url") == expected_url
signature = base64.b64decode(asset.get(namespace + "edSignature", ""), validate=True)
assert len(signature) == 64 and int(asset.get("length", "0")) > 0
with Path(output).open("xb") as stream:
    stream.write(Path(feed).read_bytes())
PY
