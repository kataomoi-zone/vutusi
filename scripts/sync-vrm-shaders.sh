#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
package() { node -p 'require("./Vendor/vrmkit-package.json").packages.VRMKit[process.argv[1]]' "$1"; }
rev=$(package revision)
repo=${VRMKIT_REPO:-}
if [[ -z $repo ]]; then
  repo=$tmp/repo
  git init -q "$repo"
  git -C "$repo" fetch -q --depth=1 "$(package url)" "$rev"
fi
src=Sources/VRMRealityKit/Shaders
git -C "$repo" archive "$rev" "$src" LICENSE | tar -x -C "$tmp"
mkdir "$tmp/vendor"
cp "$tmp/$src"/*.h "$tmp/$src"/*.metal "$tmp/LICENSE" "$tmp/vendor/"
mkdir -p Vendor
rm -rf Vendor/VRMKit
mv "$tmp/vendor" Vendor/VRMKit
