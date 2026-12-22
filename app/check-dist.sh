#!/usr/bin/env bash
# Stop packaging unless dist/src holds exactly the repository's src/ files.
#
# Local files such as settings, saved builds, captures and API dumps must never
# reach a release; v2.68.1-qt.2 shipped a few. Run by deploy-win-standalone.sh,
# installer/build-installer.sh and installer/build-portable.sh.
#
# Usage: bash app/check-dist.sh [dist folder]
set -euo pipefail
export LC_ALL=C

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DIST="${1:-${DIST:-$ROOT/dist}}"

if [ ! -e "$ROOT/.git" ]; then
    echo "[check-dist] not a git checkout, nothing to compare with"
    exit 0
fi
GIT="$(command -v git || true)"
[ -n "$GIT" ] || GIT="/c/Program Files/Git/cmd/git.exe"
[ -x "$GIT" ] || { echo "[check-dist] ERROR: git not found" >&2; exit 1; }

want="$(cd "$ROOT" && "$GIT" -c core.quotepath=false ls-files -- src | tr -d '\r' | sort)"
have="$(cd "$DIST" && find src -type f | grep -vx 'src/installed.cfg' | sort)"   # written by pack-manifest.cmake
[ -n "$want" ] || { echo "[check-dist] ERROR: git lists no files under src/" >&2; exit 1; }
extra="$(comm -13 <(echo "$want") <(echo "$have"))"
missing="$(comm -23 <(echo "$want") <(echo "$have"))"

if [ -n "$extra" ]; then
    echo "[check-dist] ERROR: $DIST holds $(echo "$extra" | wc -l) file(s) that are not in the repository:" >&2
    echo "$extra" | head -20 >&2
    echo "[check-dist] Package into an empty dist folder." >&2
    exit 1
fi
if [ -n "$missing" ]; then
    echo "[check-dist] ERROR: $(echo "$missing" | wc -l) repository file(s) are missing from $DIST:" >&2
    echo "$missing" | head -20 >&2
    exit 1
fi
echo "[check-dist] OK: dist/src holds the repository's $(echo "$want" | wc -l) files and nothing else"
