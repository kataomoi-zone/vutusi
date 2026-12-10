#!/usr/bin/env bash
# MediaPipe stays on the page; the DOM-free engine runs in a native JSContext.
set -euo pipefail

cd "$(dirname "$0")/.."

MEDIAPIPE_VERSION=1.3.0
# The downloads ship inside the signed app, so one that differs from these stops the
# build. Update them together with the version or the model URL.
checksums="\
3fafd86d571630b39ca04db9b4c86e78b08cee5aade8896f67e6adc806c058f6  vision_bundle.mjs
63ccda62678e13d5070d638e067406717c299a6e72936979d7c6efc4ae9c272d  wasm/vision_wasm_internal.js
c17c385bfc0000852dacf350f92c19a0e4bc353c2e17d96a866259bc9f68fe8e  wasm/vision_wasm_internal.wasm
e2dab61191e2dcd0a15f943d8e3ed1dce13c82dfa597b9dd39f562975a50c3f8  holistic_landmarker.task"
vendor=web/vendor
if [[ "$(cat "$vendor/VERSION" 2> /dev/null)" != "$MEDIAPIPE_VERSION" ]]; then
  rm -rf "$vendor"
  mkdir -p "$vendor/wasm"
  npm_base="https://cdn.jsdelivr.net/npm/@mediapipe/tasks-vision@$MEDIAPIPE_VERSION"
  curl -fsSL -o "$vendor/vision_bundle.mjs" "$npm_base/vision_bundle.mjs"
  # Not the nosimd pair: MediaPipe falls back to it without WebAssembly SIMD, which every
  # WebKit the app runs on has, and the worker loads the SIMD loader by name anyway.
  for f in vision_wasm_internal.js vision_wasm_internal.wasm; do
    curl -fsSL -o "$vendor/wasm/$f" "$npm_base/wasm/$f"
  done
  curl -fsSL -o "$vendor/holistic_landmarker.task" \
    https://storage.googleapis.com/mediapipe-models/holistic_landmarker/holistic_landmarker/float16/1/holistic_landmarker.task
  # Written last, so an interrupted download is fetched again next time.
  echo "$MEDIAPIPE_VERSION" > "$vendor/VERSION"
fi
# Checked on every build, so a copy changed after its download is caught too.
(cd "$vendor" && shasum -a 256 -c - <<< "$checksums" > /dev/null) || {
  echo "build-web.sh: checksum mismatch in $vendor (delete it to download again)" >&2
  exit 1
}

scripts/esbuild.sh web-src/worker.ts --format=esm --external:./vendor/* --outfile=web/worker.js
scripts/esbuild.sh web-src/animovi/src/lib/engine/entry.ts --platform=neutral --format=iife --global-name=Animovi --outfile=web/engine.js
