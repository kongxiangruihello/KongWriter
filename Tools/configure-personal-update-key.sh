#!/bin/bash
set -euo pipefail

[[ "$(uname -s)" == Darwin ]] || { echo "Run this on the maintainer's Mac so the key stays in Keychain." >&2; exit 1; }
root="$(cd "$(dirname "$0")/.." && pwd)"
repo="kongxiangruihello/KongWriter"
secret="KONGWRITER_SPARKLE_PRIVATE_KEY"
cd "$root"
gh auth status --hostname github.com
keys="$(gh secret list --repo "$repo" --json name --jq '.[].name')"
if printf '%s\n' "$keys" | grep -Fxq "$secret"; then
    echo "The repository already has an update signing key. Leaving it unchanged." >&2
    exit 1
fi
swift package resolve
generator="$(find .build/artifacts -type f -name generate_keys -print -quit)"
if [[ -z "$generator" ]]; then
    swift build --product KongWriter
    generator="$(find .build/artifacts -type f -name generate_keys -print -quit)"
fi
[[ -n "$generator" && -x "$generator" ]]
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
umask 077
"$generator" --account kongwriter-personal
"$generator" --account kongwriter-personal -x "$scratch/key"
gh secret set "$secret" --repo "$repo" < "$scratch/key"
echo "Update key retained in macOS Keychain and registered as a protected repository secret."
