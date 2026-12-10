#!/usr/bin/env bash
set -euo pipefail
args=(--alias:three=./web-src/animovi/vendor/three --bundle --log-level=warning "$@")
if command -v esbuild >/dev/null; then exec esbuild "${args[@]}"; fi
exec nix shell nixpkgs#esbuild -c esbuild "${args[@]}"
