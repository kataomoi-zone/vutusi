#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
repo=${ANIMOVI_REPO:-}
if [[ -z $repo ]]; then
  git clone -q --filter=blob:none --no-checkout https://github.com/motoki317/animovi "$tmp/repo"
  repo=$tmp/repo
fi
revision=$(git -C "$repo" rev-parse --verify "${1:?expected commit}^{commit}")
git -C "$repo" archive "$revision" src/lib package-lock.json LICENSE | tar -x -C "$tmp"
cd "$tmp"
url=$(node -p "require('./package-lock.json').packages['node_modules/three'].resolved")
archive=$(npm pack --silent --ignore-scripts "$url")
node - "$archive" <<'JS'
const hash = require('node:crypto').createHash('sha512').update(require('node:fs').readFileSync(process.argv[2])).digest('base64')
if ('sha512-' + hash !== require('./package-lock.json').packages['node_modules/three'].integrity) throw Error('three integrity mismatch')
JS
mkdir -p vendor/three
tar -xf "$archive" -C vendor/three --strip-components=1
esbuild src/lib/{tracking/detection,tracking/tracking-frame,engine/entry}.ts --alias:three=./vendor/three \
  --bundle --platform=neutral --outdir=out --metafile=inputs.json --log-level=warning
mkdir synced
node - <<'JS'
const fs = require('node:fs'), path = require('node:path')
for (const file of [...Object.keys(require('./inputs.json').inputs), 'LICENSE', 'vendor/three/LICENSE']) {
  if (!/^(src\/lib\/|vendor\/three\/|LICENSE$)/.test(file)) throw Error(`Unexpected dependency: ${file}`)
  fs.mkdirSync(path.dirname(`synced/${file}`), { recursive: true })
  fs.copyFileSync(file, `synced/${file}`)
}
JS
echo "$revision" > synced/REVISION
rm -rf "$root/web-src/animovi"
mv synced "$root/web-src/animovi"
cp LICENSE "$root/web/LICENSE-animovi.txt"
cp vendor/three/LICENSE "$root/web/LICENSE-three.txt"
