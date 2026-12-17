#!/bin/bash
# 19_ActiveMQ_3 copy of the 13_ActiveMQ script. normal_jcmd.sh <kind> <unique>  (normal trigger of the S8 search, 2026-12-15)
# The observed server process of this target is the SLAVE broker JVM (scenario.json process_match "slave.xml"). It is blocked in the lock-retry loop and serves no client protocol, so a
# normal trigger is a diagnostic command sent to that JVM through the JVM attach interface (jcmd of the same JDK 11). Each kind makes the JVM open files / sockets of its own and
# close them again inside the command. No kind runs a GC (GC.run / GC.heap_dump without -all are NOT used: a GC would let the Cleaner close the leaked fds of the leak trigger).
# kinds: heapdump  GC.heap_dump -all <file>            (JVM writes a heap dump file, the script removes it)
#        directives  Compiler.directives_add <file> + directives_clear   (JVM reads a directives file)
#        jmxagent  ManagementAgent.start (port 0) + stop  (JVM opens and closes the JMX listen socket / reads management.properties; serialized by a lock)
#        jfr       JFR.start + JFR.dump + JFR.stop       (flight recorder repository and dump files)
#        vminfo    VM.info                               (JVM reads /etc/os-release and similar)
#        threads   Thread.print                          (NEGATIVE CONTROL: no fd besides the attach connection)
set -u
JC=/usr/lib/jvm/java-11-openjdk-amd64/bin/jcmd
KIND="${1:?kind}"
U="${2:-0}"
D=/work/tmp/nrm
mkdir -p "$D" || exit 3
P=""
for p in $(pgrep -f 'slave\.xml'); do
  case "$(readlink /proc/$p/exe 2>/dev/null)" in */bin/java) P=$p; break ;; esac
done
[ -n "$P" ] || { echo "no slave JVM" >&2; exit 4; }
OUT="$D/out_${KIND}_$U.txt"
jc() { "$JC" "$P" "$@" > "$OUT" 2>&1 || { echo "jcmd $* failed: $(tail -c 300 "$OUT")" >&2; return 1; }; }
case "$KIND" in
  heapdump)
    F="$D/hd_$U.hprof"
    jc GC.heap_dump -all "$F" || exit 1
    [ -s "$F" ] || { echo "no dump" >&2; exit 1; }
    rm -f "$F" ;;
  directives)
    F="$D/dir_$U.json"
    echo '[ { match: "java/lang/String.hashCode", c1: { Exclude: false } } ]' > "$F"
    jc Compiler.directives_add "$F" || exit 1
    grep -q "directives added" "$OUT" || { echo "directive not added: $(cat "$OUT")" >&2; exit 1; }
    jc Compiler.directives_clear || exit 1
    rm -f "$F" ;;
  jmxagent)
    exec 9> "$D/jmx.lock"
    flock -w 60 9 || exit 5
    jc ManagementAgent.start jmxremote.port=0 jmxremote.authenticate=false jmxremote.ssl=false || { "$JC" "$P" ManagementAgent.stop > /dev/null 2>&1; exit 1; }
    jc ManagementAgent.stop || exit 1 ;;
  jfr)
    N="nrm$U"
    jc JFR.start name="$N" settings=default filename="$D/j_$U.jfr" || exit 1
    jc JFR.dump name="$N" filename="$D/jd_$U.jfr" || { "$JC" "$P" JFR.stop name="$N" > /dev/null 2>&1; exit 1; }
    jc JFR.stop name="$N" || exit 1
    rm -f "$D/j_$U.jfr" "$D/jd_$U.jfr" ;;
  vminfo)
    jc VM.info || exit 1 ;;
  threads)
    jc Thread.print || exit 1 ;;
  *) echo "unknown kind $KIND" >&2; exit 2 ;;
esac
rm -f "$OUT"
exit 0
