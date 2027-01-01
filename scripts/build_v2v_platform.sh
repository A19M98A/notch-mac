#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TARGET="${1:-all-desktop}"

# Automatically inherit latest macOS v2v version unless explicitly overridden via VERSION env var.
if [ -z "${VERSION:-}" ]; then
    VERSION="$(grep -E '^VERSION=' "$ROOT_DIR/scripts/build_vpn_app.sh" | sed -E 's/.*:-([0-9A-Za-z._-]+)\}.*/\1/' || true)"
    VERSION="${VERSION:-0.0.0}"
fi

OUT_DIR="$ROOT_DIR/dist/platforms"
mkdir -p "$OUT_DIR"
CORE_DIR="$ROOT_DIR/platforms/v2v-core"

build_go() {
    local GOOS="$1"
    local GOARCH="$2"
    local EXT="$3"
    local NAME="v2v-${VERSION}-${GOOS}-${GOARCH}${EXT}"
    echo "Building $NAME..."
    (
        cd "$CORE_DIR"
        CGO_ENABLED=0 GOOS="$GOOS" GOARCH="$GOARCH" \
            go build -trimpath -ldflags="-s -w -X main.AppVersion=${VERSION}" \
            -o "$OUT_DIR/$NAME" .
    )
}

case "$TARGET" in
    linux)
        build_go linux amd64 ""
        build_go linux arm64 ""
        ;;
    windows)
        build_go windows amd64 ".exe"
        build_go windows arm64 ".exe"
        ;;
    all-desktop)
        build_go linux amd64 ""
        build_go linux arm64 ""
        build_go windows amd64 ".exe"
        build_go windows arm64 ".exe"
        ;;
    *)
        echo "Usage: $0 [linux|windows|all-desktop]" >&2
        exit 1
        ;;
esac

echo "Done! Artifacts in $OUT_DIR"
ls -lh "$OUT_DIR"
