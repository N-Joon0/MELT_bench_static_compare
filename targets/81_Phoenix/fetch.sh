#!/bin/bash
# Runs after sc.py fetch has extracted apache-phoenix-4.14.1-HBase-1.4-bin (the row of targets.csv). The matching HBase 1.4.8 binary (the pairing of the Phoenix tag v4.14.1-HBase-1.4)
# is downloaded from archive.apache.org (sha512 checked) and extracted next to it; the Phoenix server jar is copied into the HBase lib/ (coprocessors: index, so the RegionServer runs LocalTable).
# Changes the pristine tree under base/ (not tracked).
set -eu
B="/pristine"
C="/cache"
T=hbase-1.4.8-bin.tar.gz
SHA=84473a7a971ae95f407cf9c9ab9024d5802c44d5284814f141805dce67a483526348d075b4958d97b10a808c87c88244f7c69387852cabadce2f86314f0a8eb2
[ -d "$B/apache-phoenix-4.14.1-HBase-1.4-bin" ] || { echo "fetch.sh: Phoenix tree missing (run sc.py fetch 81 first)" >&2; exit 1; }
mkdir -p "$C"
if [ ! -f "$C/$T" ]; then curl -fsSL "https://archive.apache.org/dist/hbase/1.4.8/$T" -o "$C/$T.part"; mv "$C/$T.part" "$C/$T"; fi
[ "$(sha512sum "$C/$T" | cut -d' ' -f1)" = "$SHA" ] || { echo "fetch.sh: sha512 mismatch for $T" >&2; rm -f "$C/$T"; exit 1; }
[ -d "$B/hbase-1.4.8" ] || tar -xzf "$C/$T" -C "$B"
cp -n "$B/apache-phoenix-4.14.1-HBase-1.4-bin/phoenix-4.14.1-HBase-1.4-server.jar" "$B/hbase-1.4.8/lib/"
echo "ok hbase-1.4.8 + phoenix server jar"
