#!/bin/bash
# Arodnap 0.1.0 input for 18_Hadoop_3 (runs in /w, a COPY of src/18_Hadoop_3/hadoop-0.15.3; the dist is source-only, it has no build file).
# Environment fix, not a tool fix: write the build script Arodnap records (javac first on PATH). Arodnap runs it inside its own workspace copy,
# so the script uses paths relative to itself. Dependency jars are put into lib/ by sc.py (recipe arodnap.extract / copy_files).
set -eu
cat > /w/build.sh <<'EOS'
#!/bin/bash
set -e
cd "$(dirname "$0")"
rm -rf out_classes && mkdir -p out_classes
find src/java -name '*.java' > srcs.list
javac --release 11 -nowarn -encoding UTF-8 -d out_classes -cp "lib/*:lib/jetty-ext/*" @srcs.list
EOS
chmod +x /w/build.sh
