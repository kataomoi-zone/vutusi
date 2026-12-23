#!/usr/bin/env bash
# Fetch the Sparkle release pinned in Vendor/sparkle-version into .sparkle/: the
# XCFramework the app links and the signing tools (bin/sign_update) the release uses.
#
# Taken with curl instead of as a Swift package: SwiftPM's binary artifact download has
# hung on CI for half an hour with no timeout or retry to set.
#
# Does nothing when the pinned version is already there.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$REPO_ROOT"

pin() { perl -ne "print \$1 if /^$1=(\\S+)/" Vendor/sparkle-version; }
version="$(pin version)"
sha256="$(pin sha256)"
dest=.sparkle

[[ "$(cat "$dest/.version" 2> /dev/null)" == "$version" ]] && exit 0

archive="$(mktemp "${TMPDIR:-/tmp}/sparkle.XXXXXX")"
trap 'rm -f "$archive"' EXIT
echo "fetch-sparkle.sh: downloading Sparkle $version"
curl -fsSL --retry 3 --retry-all-errors --max-time 300 -o "$archive" \
  "https://github.com/sparkle-project/Sparkle/releases/download/$version/Sparkle-for-Swift-Package-Manager.zip"
echo "$sha256  $archive" | shasum -a 256 --check --quiet

rm -rf "$dest"
mkdir -p "$dest"
unzip -q "$archive" 'Sparkle.xcframework/*' 'bin/*' -d "$dest"
printf '%s' "$version" > "$dest/.version"
