#!/bin/sh
# Builds the Qt/QML + LuaJIT frontend inside the dev sandbox and runs the
# headless self-test (and an offscreen GUI smoke test). Mount the repo at
# /workdir and run: docker run --rm -it -v "%CD%:/workdir" -w /workdir pob-qt-dev sh docker/run-selftest.sh
# NOTE: in this fork the engine's data dirs (TreeData/, Assets/, Data/) live
# under src/, and the engine opens them relative to the process cwd. So the
# binaries MUST run with cwd = src/ (manifest.xml is found via the engine's
# "../manifest.xml" fallback from there).
set -e

SRC=/workdir
BUILD="$SRC/build"
export PKG_CONFIG_PATH=/usr/local/lib/pkgconfig:$PKG_CONFIG_PATH

rm -rf "$BUILD"
mkdir -p "$BUILD"
cd "$BUILD"

cmake -S "$SRC/app" -B . -G Ninja -DCMAKE_BUILD_TYPE=Release
cmake --build . -j"$(nproc)"

# Run from src/ so relative asset paths (TreeData/, Assets/, Data/) resolve.
# manifest.xml is read via the engine's "../manifest.xml" fallback.
cd "$SRC/src"

echo "=== PACKAGE VERSIONS ==="
apk info -v | sort

# Prints a log, then fails unless enough checks passed, so that a shortened
# list cannot pass. Raise the minimum when checks are added.
require_checks() {
    cat "$1"
    n=$(grep -c ' ok = true ' "$1" || true)
    echo "$2: $n checks passed (minimum 56)"
    [ "$n" -ge 56 ]
}

echo "=== SELFTEST (headless bridge verification) ==="
st_rc=0
timeout 60 "$BUILD"/pob-selftest "$SRC/src" "$SRC/runtime" > "$BUILD/selftest.log" 2>&1 || st_rc=$?
if [ "$st_rc" -ne 0 ]; then
    cat "$BUILD/selftest.log"
    echo "SELFTEST FAILED (exit $st_rc; 124 or 143 means it timed out after 60s)"
    exit 1
fi
require_checks "$BUILD/selftest.log" "pob-selftest"

echo "=== USER DATA MIGRATION (temporary folders only) ==="
"$BUILD"/pob-migration-test

echo "=== CALC PARITY (five sample builds load and calculate) ==="
rc=0
"$BUILD"/pob-selftest "$SRC/src" "$SRC/runtime" "$SRC/tools/qt_calc_parity.lua" > "$BUILD/parity.log" 2>&1 || rc=$?
cat "$BUILD/parity.log"
[ "$rc" -eq 0 ] || exit "$rc"
n=$(grep -c 'loaded+calculated OK' "$BUILD/parity.log" || true)
echo "calc parity: $n of 5 builds loaded"
[ "$n" -eq 5 ]

echo "=== HEADLESS MODE (pob-qt --headless, no display) ==="
rc=0
"$BUILD"/pob-qt --headless --src "$SRC/src" --runtime "$SRC/runtime" > "$BUILD/headless.log" 2>&1 || rc=$?
if [ "$rc" -ne 0 ]; then
    cat "$BUILD/headless.log"
    echo "HEADLESS FAILED"
    exit 1
fi
require_checks "$BUILD/headless.log" "pob-qt --headless"
echo "HEADLESS OK"

echo "=== GUI SMOKE TEST (offscreen, SIGKILL-safe) ==="
# Use SIGKILL (not SIGTERM): the offscreen Qt surface ignores SIGTERM, which
# would leave a zombie that wedges the Docker daemon. SIGKILL guarantees cleanup.
rc=0
QT_QPA_PLATFORM=offscreen timeout -s KILL 12 "$BUILD"/pob-qt --src "$SRC/src" --runtime "$SRC/runtime" || rc=$?
if [ "${rc:-0}" -eq 124 ] || [ "${rc:-0}" -eq 137 ]; then
    echo "GUI ran with no crash (offscreen platform, killed after timeout)"
else
    echo "GUI SMOKE FAILED: exited on its own with code ${rc:-0}"
    exit 1
fi

echo "DONE"
