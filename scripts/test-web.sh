#!/usr/bin/env bash
# Run the tracking page's tests (web-src/**/*.test.ts) with Node's test runner.
# esbuild bundles each test first, as the solvers import without file extensions.
set -euo pipefail

cd "$(dirname "$0")/.."

out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT

mkdir -p "$out/vendor"
cp web-src/test/vision_bundle.mjs "$out/vendor/"

esbuild_args=('web-src/**/*.test.ts' --outbase=web-src --bundle --platform=node --external:./vendor/* --format=esm --outdir="$out" --out-extension:.js=.mjs --log-level=warning)
if command -v esbuild > /dev/null; then
  esbuild "${esbuild_args[@]}"
else
  nix shell nixpkgs#esbuild -c esbuild "${esbuild_args[@]}"
fi
# Quoted globs: esbuild and node expand them.
node --test "$out/**/*.test.mjs"
