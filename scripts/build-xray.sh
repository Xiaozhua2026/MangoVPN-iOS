#!/usr/bin/env bash
# Builds Frameworks/XrayCore.xcframework from xray-core + our mango proof patch.
set -euo pipefail

XRAY_REPO="https://github.com/XTLS/Xray-core.git"
XRAY_COMMIT="cb0b20ee851d7fd68a903756b0c6ae3cd6486349"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD="$ROOT/.build"
WORK="$BUILD/Xray-core"

mkdir -p "$BUILD" "$ROOT/Frameworks"

if [ ! -d "$WORK/.git" ]; then
  git clone --filter=blob:none "$XRAY_REPO" "$WORK"
fi
git -C "$WORK" fetch --depth 1 origin "$XRAY_COMMIT" || true
git -C "$WORK" checkout -f "$XRAY_COMMIT"

mkdir -p "$WORK/mobile"
cp "$ROOT"/patches/xray/mobile/*.go "$WORK/mobile/"
cp "$ROOT/patches/xray/websocket/mango.go" "$WORK/transport/internet/websocket/mango.go"
python3 "$ROOT/scripts/patch_xray.py" "$WORK"

export PATH="$PATH:$(go env GOPATH)/bin"
if ! command -v gomobile >/dev/null 2>&1; then
  echo "installing gomobile..."
  go install golang.org/x/mobile/cmd/gomobile@latest
  go install golang.org/x/mobile/cmd/gobind@latest
fi
gomobile init

cd "$WORK"
# newer gomobile requires golang.org/x/mobile in the module graph
go get -tool golang.org/x/mobile/cmd/gobind@latest
rm -rf "$ROOT/Frameworks/XrayCore.xcframework"
gomobile bind -v -target=ios -o "$ROOT/Frameworks/XrayCore.xcframework" ./mobile

echo "built:"
ls -la "$ROOT/Frameworks"
