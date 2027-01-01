#!/bin/bash
# Runs after sc.py fetch has copied kafkahq.jar (AKHQ 0.5.1) into /pristine and extracted the 0.5.1 source into /src. Port of the MELT_bench fetch.sh: second system Kafka 2.2.0 (broker and its
# bundled ZooKeeper, published .sha512) next to the jar, and the AKHQ config of the survey.
# SC only, source step: RecordRepository and ErrorController (the files of the upstream fix that use Lombok annotations) are replaced in /src by their delombok output (Lombok 1.18.4,
# Maven Central, sha1). sc_build.py runs javac with -proc:none, so the annotated files do not compile. The originals stay next to them as <file>.lombok_original. fix.patch is made against this source.
set -eu
P=/pristine
x() { python3 -I /sc/fetch_extra.py "$@"; }
if [ -d "$P/kafka_2.12-2.2.0/bin" ]; then echo "kafka present"; else
  F="$(x https://archive.apache.org/dist/kafka/2.2.0/kafka_2.12-2.2.0.tgz sha512 63fdcd05b857a096d2e72804253590bd086e4f3046fbfa546f186602e48f54712ed6de2a346a5b05d5335870bf5268fcb2bfd3ef9c4f4bbea379091a79604556)"
  tar -xzf "$F" -C "$P"
fi
test -x "$P/kafka_2.12-2.2.0/bin/kafka-server-start.sh"
cp /scenario/conf/akhq.yml "$P/akhq.yml"
SRC="$(python3 -c 'import json;print(json.load(open("/src/.sc_src.json"))["root"])')/src/main/java/org/kafkahq"
L="$(x https://repo1.maven.org/maven2/org/projectlombok/lombok/1.18.4/lombok-1.18.4.jar sha1 7103ab519b1cdbb0642ad4eaf1db209d905d0f96)"
for f in repositories/RecordRepository controllers/ErrorController; do
  [ -f "$SRC/$f.java.lombok_original" ] && { echo "delombok $f: done before"; continue; }
  W="$(mktemp -d /tmp/sc_33_XXXXXX)"; mkdir -p "$W/in" "$W/o"; cp "$SRC/$f.java" "$W/in/"
  "$JAVA_HOME/bin/java" -jar "$L" delombok -f pretty "--classpath=$P/kafkahq.jar:$L" "$W/in" -d "$W/o"
  n="$(basename $f).java"
  sed -i '/^import lombok\.\*;$/d' "$W/o/$n"          # delombok keeps a wildcard import, now unused
  ! grep -q "lombok" "$W/o/$n" || { echo "delombok of $f left Lombok names" >&2; exit 1; }
  cp "$SRC/$f.java" "$SRC/$f.java.lombok_original"; cp "$W/o/$n" "$SRC/$f.java"
  echo "delombok $f ok"
done
echo "fetch.sh done"
