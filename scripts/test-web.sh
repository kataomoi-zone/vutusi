#!/usr/bin/env bash
# Run the tracking page's tests (web-src/**/*.test.ts) with Node's test runner.
# esbuild bundles each test first, as the solvers import without file extensions.
set -euo pipefail

cd "$(dirname "$0")/.."

out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT

mkdir -p "$out/vendor"
cp web-src/test/vision_bundle.mjs "$out/vendor/"

scripts/esbuild.sh 'web-src/**/*.test.ts' --outbase=web-src --platform=node --external:./vendor/* --format=esm --outdir="$out" --out-extension:.js=.mjs
# Quoted globs: esbuild and node expand them.
node --test "$out/**/*.test.mjs"
