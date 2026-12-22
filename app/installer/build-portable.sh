#!/usr/bin/env bash
# Build the portable ZIP from a standalone dist/ directory.
#
# Usage:
#   bash app/installer/build-portable.sh [--version X.Y.Z] [--out path.zip]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
DIST="${DIST:-$ROOT/dist}"
OUT_DIR="${OUT_DIR:-$ROOT/dist-installer}"
APP_VERSION="${APP_VERSION:-}"
OUT_FILE=""

while [ $# -gt 0 ]; do
    case "$1" in
        --version) APP_VERSION="$2"; shift 2 ;;
        --out) OUT_FILE="$2"; shift 2 ;;
        -h|--help) echo "Usage: bash app/installer/build-portable.sh [--version X.Y.Z] [--out path.zip]"; exit 0 ;;
        *) echo "[portable] ERROR: unknown argument: $1" >&2; exit 2 ;;
    esac
done

[ -f "$DIST/pob-qt.exe" ] || { echo "[portable] ERROR: $DIST/pob-qt.exe not found; run app/deploy-win-standalone.sh first." >&2; exit 1; }
bash "$ROOT/app/check-dist.sh" "$DIST"

if [ -z "$APP_VERSION" ]; then
    APP_VERSION="$(sed -n 's/.*<Version number="\([^"]*\)".*/\1/p' "$ROOT/manifest.xml" | head -n1)"
fi
[ -n "$APP_VERSION" ] || { echo "[portable] ERROR: no version in $ROOT/manifest.xml" >&2; exit 1; }
[ -n "$OUT_FILE" ] || OUT_FILE="$OUT_DIR/PathOfBuilding-Qt-Portable-$APP_VERSION.zip"
mkdir -p "$(dirname "$OUT_FILE")"

PYTHON="$(command -v python3 || command -v python || true)"
[ -n "$PYTHON" ] || { echo "[portable] ERROR: python not found" >&2; exit 1; }

echo "[portable] Building $OUT_FILE"
"$PYTHON" - "$DIST" "PathOfBuilding-Qt-$APP_VERSION" "$OUT_FILE" <<'EOF'
import os, sys, zipfile

dist, folder, out = sys.argv[1:]
files = sorted(os.path.join(root, name) for root, _, names in os.walk(dist) for name in names)
with zipfile.ZipFile(out + ".part", "w", zipfile.ZIP_DEFLATED) as z:
    for path in files:
        z.write(path, folder + "/" + os.path.relpath(path, dist).replace(os.sep, "/"))
os.replace(out + ".part", out)
print("[portable] OK: %d files, %.0f MB" % (len(files), os.path.getsize(out) / 1e6))
EOF
