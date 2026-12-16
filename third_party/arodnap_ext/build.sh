#!/bin/bash
# Builds "Arodnap v0.1.0 + MELT version extension" inside this project: clone the pinned upstream commit, apply MELT_ext.diff, build with Maven.
# Usage: bash third_party/arodnap_ext/build.sh [--no-build]
#   ARODNAP_EXT_DIR  where to clone and build (default: <project>/arodnap_ext)
#   ARODNAP_REPO     upstream repository (default: https://github.com/typetools/arodnap.git)
#   JAVA_HOME        JDK for Maven (default: /usr/lib/jvm/java-21-openjdk-amd64)
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
PIN=8ed3ffe0edf45ecccfca43ba11f1d3bab255871e        # typetools/arodnap tag v0.1.0
DEST="${ARODNAP_EXT_DIR:-$ROOT/arodnap_ext}"
REPO="${ARODNAP_REPO:-https://github.com/typetools/arodnap.git}"
if [ ! -d "$DEST/.git" ]; then
  git clone -q "$REPO" "$DEST"
fi
git -C "$DEST" cat-file -e "$PIN^{commit}" 2>/dev/null || git -C "$DEST" fetch -q origin "$PIN" || git -C "$DEST" fetch -q --tags origin
if [ ! -f "$DEST/.melt_ext_applied" ]; then
  git -C "$DEST" checkout -q --detach "$PIN"
  [ -z "$(git -C "$DEST" status --porcelain)" ] || { echo "build.sh: $DEST has local changes, use an empty ARODNAP_EXT_DIR" >&2; exit 1; }
  git -C "$DEST" apply --check "$HERE/MELT_ext.diff"
  git -C "$DEST" apply "$HERE/MELT_ext.diff"
  echo "$PIN" > "$DEST/.melt_ext_applied"
fi
[ "$(git -C "$DEST" rev-parse HEAD)" = "$PIN" ] || { echo "build.sh: $DEST is not at $PIN" >&2; exit 1; }
echo "arodnap $PIN + MELT_ext.diff in $DEST"
[ "${1:-}" = "--no-build" ] && exit 0
export JAVA_HOME="${JAVA_HOME:-/usr/lib/jvm/java-21-openjdk-amd64}"
export PATH="$JAVA_HOME/bin:$PATH"
cd "$DEST"
mvn -B -Dmaven.repo.local="$DEST/.m2repo" install -DskipTests
echo "built: $DEST/arodnap-distribution/target/arodnap-0.1.0-bin/arodnap-0.1.0"
