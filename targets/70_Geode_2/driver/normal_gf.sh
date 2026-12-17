#!/bin/bash
# 70_Geode_2 normal triggers (S8 normal search, 2026-12-15): one gfsh session per trigger (same way as the leak trigger), commands that use files of member s1 and release them again.
# usage: normal_gf.sh <kind> <unique>.  Every trigger creates its own region / disk store names from <unique> and removes what it created (regions, disk stores, files).
set -u
KIND="${1:?kind}"; U="${2:?unique}"
export JAVA_HOME=/usr/lib/jvm/java-11-openjdk-amd64 JAVA_TOOL_OPTIONS=-XX:ActiveProcessorCount=4
W=/work/tmp/nrm
mkdir -p "$W"
D="$W/$KIND$U"; mkdir -p "$D"
OUT="$W/$KIND$U.out"
R="nr$U"; DS="nds$U"
E=(-e 'connect --locator=localhost[10334]')
case "$KIND" in
  export_import_data)
    E+=(-e "create region --name=$R --type=REPLICATE" -e "put --region=$R --key=k1 --value=v1" -e "put --region=$R --key=k2 --value=v2"
        -e "export data --region=$R --member=s1 --file=$D/$R.gfd" -e "import data --region=$R --member=s1 --file=$D/$R.gfd" -e "destroy region --name=$R")
    MARK1='Data successfully exported'; MARK2='Data imported from file' ;;
  disk_store_cycle)
    E+=(-e "create disk-store --name=$DS --dir=$D" -e "create region --name=$R --type=REPLICATE_PERSISTENT --disk-store=$DS" -e "put --region=$R --key=k1 --value=v1"
        -e "destroy region --name=$R" -e "destroy disk-store --name=$DS")
    MARK1='Created disk store'; MARK2="Region '/$R' destroyed successfully" ;;
  disk_store_recover)
    E+=(-e "create disk-store --name=$DS --dir=$D" -e "create region --name=$R --type=REPLICATE_PERSISTENT --disk-store=$DS" -e "put --region=$R --key=k1 --value=v1"
        -e "destroy region --name=$R" -e "create region --name=$R --type=REPLICATE_PERSISTENT --disk-store=$DS" -e "get --region=$R --key=k1" -e "destroy region --name=$R" -e "destroy disk-store --name=$DS")
    MARK1='Created disk store'; MARK2='Value       : v1' ;;
  show_log)
    E+=(-e 'show log --member=s1 --lines=50')
    MARK1='SystemLog:'; MARK2='SystemLog:' ;;
  export_config)
    E+=(-e "export config --member=s1 --dir=$D")
    MARK1='File saved to'; MARK2='File saved to' ;;
  *) echo "unknown kind $KIND" >&2; exit 2 ;;
esac
cd /work/tmp
/work/apache-geode-1.14.4/bin/gfsh "${E[@]}" > "$OUT" 2>&1
RC=$?
OK=0
if [ $RC -eq 0 ] && grep -q -- "$MARK1" "$OUT" && grep -q -- "$MARK2" "$OUT" && { [ "$KIND" = show_log ] || ! grep -qiE 'Exception|ERROR|Could not|failed' "$OUT"; }; then OK=1; fi
if [ $OK -eq 1 ]; then rm -rf "$D" "$OUT"; exit 0; fi
echo "normal_gf $KIND failed rc=$RC, see $OUT" >&2; tail -8 "$OUT" >&2
exit 1
