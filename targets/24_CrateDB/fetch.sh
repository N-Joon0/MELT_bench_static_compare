#!/bin/bash
# Runs after sc.py fetch has extracted CrateDB 5.0.1. The tarball launcher bin/crate starts the bundled JDK 18 (jdk/): the classes are Java 18, so the pinned JDK is the image's 21
# (patched 21L, JDK_HOME of the container). bin/crate_img is a copy of bin/crate that differs only in the line JAVA="$IMG_JAVA_HOME/bin/java".
set -eu
B="/pristine/crate-5.0.1/bin"
[ -f "$B/crate" ] || { echo "fetch.sh: $B/crate missing (run sc.py fetch first)" >&2; exit 1; }
sed 's#^    JAVA="\$CRATE_HOME/jdk/bin/java"#    JAVA="$IMG_JAVA_HOME/bin/java"#' "$B/crate" > "$B/crate_img"
grep -q 'IMG_JAVA_HOME' "$B/crate_img" || { echo "fetch.sh: launcher line not found" >&2; exit 1; }
chmod 755 "$B/crate_img"
echo "wrote $B/crate_img"
