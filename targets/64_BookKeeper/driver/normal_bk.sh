#!/bin/bash
# 64_BookKeeper normal trigger wrapper (S8, 2026-12-15): compiles normal_BkNorm.java once per boot (under flock; prepare.sh only builds BkTrig), then runs it. usage: normal_bk.sh <mode> <ledgers> <entries> <bytes>
set -u
J=/usr/lib/jvm/java-11-openjdk-amd64/bin
CP="/work/bookkeeper-server-4.2.0/lib/*:/work/bookkeeper-server-4.2.0/bookkeeper-server-4.2.0.jar"
OUT=/work/tmp/normcls
mkdir -p /work/tmp
if [ ! -f "$OUT/BkNorm.class" ]; then
  (
    flock 9
    if [ ! -f "$OUT/BkNorm.class" ]; then
      rm -rf "$OUT.build"; mkdir -p "$OUT.build" "$OUT"
      "$J/javac" -d "$OUT.build" -cp "$CP" /scenario/driver/normal_BkNorm.java || exit 1
      mv "$OUT.build"/*.class "$OUT"/
    fi
  ) 9>/work/tmp/.normcls.lock || exit 1
fi
exec "$J/java" -Dlog4j.configuration=file:/work/conf/log4j.shell.properties -cp "$OUT:$CP" BkNorm "$@"
