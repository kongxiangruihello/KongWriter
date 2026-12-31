#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
export GH_REPO="kongxiangruihello/KongWriter"
tag="${1:?Usage: bash Tools/publish-personal-update.sh v0.1.0-alpha.5}"
if [[ "$tag" == v0.3.23 ]]; then
    build=67
elif [[ "$tag" == v0.3.22 ]]; then
    build=66
elif [[ "$tag" == v0.3.21 ]]; then
    build=65
elif [[ "$tag" == v0.3.20 ]]; then
    build=64
elif [[ "$tag" == v0.3.19 ]]; then
    build=63
elif [[ "$tag" == v0.3.18 ]]; then
    build=62
elif [[ "$tag" == v0.3.17 ]]; then
    build=61
elif [[ "$tag" == v0.3.16 ]]; then
    build=60
elif [[ "$tag" == v0.3.15 ]]; then
    build=59
elif [[ "$tag" == v0.3.14 ]]; then
    build=58
elif [[ "$tag" == v0.3.13 ]]; then
    build=57
elif [[ "$tag" == v0.3.12 ]]; then
    build=56
elif [[ "$tag" == v0.3.11 ]]; then
    build=55
elif [[ "$tag" == v0.3.10 ]]; then
    build=54
elif [[ "$tag" == v0.3.9 ]]; then
    build=53
elif [[ "$tag" == v0.3.8 ]]; then
    build=52
elif [[ "$tag" == v0.3.7 ]]; then
    build=51
elif [[ "$tag" == v0.3.6 ]]; then
    build=50
elif [[ "$tag" == v0.3.5 ]]; then
    build=49
elif [[ "$tag" == v0.3.4 ]]; then
    build=48
elif [[ "$tag" == v0.3.3 ]]; then
    build=47
elif [[ "$tag" == v0.3.2 ]]; then
    build=46
elif [[ "$tag" == v0.3.1 ]]; then
    build=45
elif [[ "$tag" == v0.3.0 ]]; then
    build=44
elif [[ "$tag" == v0.2.3 ]]; then
    build=43
elif [[ "$tag" == v0.2.2 ]]; then
    build=42
elif [[ "$tag" == v0.2.1 ]]; then
    build=41
elif [[ "$tag" == v0.2.0 ]]; then
    build=40
else
    [[ "$tag" =~ ^v0\.1\.0-alpha\.([5-9]|1[0-9]|2[0-9]|3[0-9])$ ]]
    build="${BASH_REMATCH[1]}"
fi
commit="$(git rev-parse HEAD)"
feed_branch="kongwriter-updates"
: "${KONGWRITER_SPARKLE_PRIVATE_KEY:?Missing protected repository signing key}"
umask 077
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
printf '%s' "$KONGWRITER_SPARKLE_PRIVATE_KEY" > "$scratch/key"
unset KONGWRITER_SPARKLE_PRIVATE_KEY
export KONGWRITER_SPARKLE_PRIVATE_KEY_FILE="$scratch/key"
public_key="$(swift -e '
import CryptoKit
import Foundation
let raw = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
guard let seed = Data(base64Encoded: raw.trimmingCharacters(in: .whitespacesAndNewlines)) else {
    throw CocoaError(.fileReadCorruptFile)
}
let key = try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
print(key.publicKey.rawRepresentation.base64EncodedString())
' "$scratch/key")"
export KONGWRITER_SPARKLE_PUBLIC_KEY="$public_key"

if gh release view "$tag" >/dev/null 2>&1; then
    echo "The release tag already exists; inspect it before retrying. Existing assets were not changed." >&2
    exit 1
fi

if [[ "$build" -ge 41 ]]; then
    case "$tag" in
        v0.3.23) previous=v0.3.22 ;;
        v0.3.22) previous=v0.3.21 ;;
        v0.3.21) previous=v0.3.20 ;;
        v0.3.20) previous=v0.3.19 ;;
        v0.3.19) previous=v0.3.18 ;;
        v0.3.18) previous=v0.3.17 ;;
        v0.3.17) previous=v0.3.16 ;;
        v0.3.16) previous=v0.3.15 ;;
        v0.3.15) previous=v0.3.14 ;;
        v0.3.14) previous=v0.3.13 ;;
        v0.3.13) previous=v0.3.12 ;;
        v0.3.12) previous=v0.3.11 ;;
        v0.3.11) previous=v0.3.10 ;;
        v0.3.10) previous=v0.3.9 ;;
        v0.3.9) previous=v0.3.8 ;;
        v0.3.8) previous=v0.3.7 ;;
        v0.3.7) previous=v0.3.6 ;;
        v0.3.6) previous=v0.3.5 ;;
        v0.3.5) previous=v0.3.4 ;;
        v0.3.4) previous=v0.3.3 ;;
        v0.3.3) previous=v0.3.2 ;;
        v0.3.2) previous=v0.3.1 ;;
        v0.3.1) previous=v0.3.0 ;;
        v0.3.0) previous=v0.2.3 ;;
        *) previous="v0.2.$((build - 41))" ;;
    esac
    gh release view "$previous" --json isDraft,isPrerelease,assets | jq -e --arg dmg "KongWriter-$previous-macos-arm64.dmg" '
        .isDraft == false and .isPrerelease == false and
        any(.assets[]; .name == $dmg and .size > 0)'
elif [[ "$build" -gt 5 ]]; then
    gh release view "v0.1.0-alpha.$((build - 1))" --json isDraft,isPrerelease | jq -e '.isDraft == false and .isPrerelease'
fi

export KONGWRITER_RELEASE_TAG="$tag"
bash Tools/package-macos.sh
mkdir "$scratch/assets"
for extension in dmg zip; do
    cp "dist/KongWriter-development.$extension" "$scratch/assets/KongWriter-$tag-macos-arm64.$extension"
done
(cd "$scratch/assets" && shasum -a 256 ./*.dmg ./*.zip > SHA256SUMS)
zip="$scratch/assets/KongWriter-$tag-macos-arm64.zip"
bash Tools/make-sparkle-feed.sh "$tag" "$zip" "$scratch/appcast.xml"

if ! gh api "repos/$GH_REPO/git/ref/heads/$feed_branch" >/dev/null 2>&1; then
    [[ "$build" == 5 ]]
    gh api --method POST "repos/$GH_REPO/git/refs" -f ref="refs/heads/$feed_branch" -f sha="$commit" >/dev/null
fi
old_sha=""
if gh api "repos/$GH_REPO/contents/appcast.xml?ref=$feed_branch" > "$scratch/previous.json" 2>/dev/null; then
    old_sha="$(jq -er '.sha' "$scratch/previous.json")"
    jq -er '.content' "$scratch/previous.json" | base64 -D > "$scratch/old-appcast.xml"
    signer="$(find .build/artifacts -type f -name sign_update -print -quit)"
    "$signer" --verify --ed-key-file "$scratch/key" "$scratch/old-appcast.xml"
    python3 - "$scratch/old-appcast.xml" "$build" <<'PY'
from xml.etree import ElementTree
import sys
ns = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
items = ElementTree.parse(sys.argv[1]).findall("channel/item")
assert items and all(item.findtext(ns + "channel") in (None, "prerelease") for item in items)
assert all(int(item.findtext(ns + "version")) < int(sys.argv[2]) for item in items)
PY
elif [[ "$build" != 5 ]]; then
    echo "The signed previous appcast must be online before publishing this update." >&2
    exit 1
fi

notes=".github/releases/personal-alpha.$build.md"
flags=(--prerelease --latest=false)
if [[ "$build" -ge 40 ]]; then
    notes=".github/releases/$tag.md"
    flags=(--prerelease=false)
fi
gh release create "$tag" "$scratch/assets/"* --draft "${flags[@]}" --target "$commit" \
    --title "KongWriter $tag" --notes-file "$notes"
mkdir "$scratch/readback"
gh release download "$tag" --dir "$scratch/readback"
for asset in "$scratch/assets/"*; do cmp "$asset" "$scratch/readback/${asset##*/}"; done
(cd "$scratch/readback" && shasum -a 256 -c SHA256SUMS)
gh release edit "$tag" --draft=false "${flags[@]}"

python3 - "$scratch/appcast.xml" "$feed_branch" "$old_sha" "$tag" > "$scratch/put.json" <<'PY'
import base64
import json
from pathlib import Path
import sys
path, branch, sha, tag = sys.argv[1:]
data = {"message": f"Publish the signed KongWriter {tag} appcast", "branch": branch,
        "content": base64.b64encode(Path(path).read_bytes()).decode("ascii")}
if sha:
    data["sha"] = sha
print(json.dumps(data))
PY
gh api --method PUT "repos/$GH_REPO/contents/appcast.xml" --input "$scratch/put.json" >/dev/null
gh api "repos/$GH_REPO/contents/appcast.xml?ref=$feed_branch" --jq '.content' | base64 -D > "$scratch/published.xml"
cmp "$scratch/appcast.xml" "$scratch/published.xml"
gh release view "$tag" --json url --jq .url
