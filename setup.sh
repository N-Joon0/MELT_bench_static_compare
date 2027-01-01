#!/bin/bash
# Sets up this repository on a new server with one command, independent parts at the same time. Safe to run again: finished parts are skipped.
#   ./setup.sh                 everything, then the downloads of the 61 benchmark targets (targets/BENCHMARK_61.txt)
#   ./setup.sh 28 33 35        everything, then the downloads of these targets only
#   ./setup.sh --no-fetch      no target downloads
#   FETCH_JOBS=4               target downloads at the same time      JDK_JOBS=64   make jobs per JDK
# Host programs: git python3 rsync patch diff docker (with buildx). Logs: logs/setup/<part>.log. Nothing is started as an experiment.
set -u
cd "$(dirname "$(readlink -f "$0")")" || exit 1
ROOT=$PWD; L=$ROOT/logs/setup; mkdir -p "$L"; export FETCH_JOBS=${FETCH_JOBS:-4} JDK_JOBS=${JDK_JOBS:-64} L
say() { echo "[$(date +%H:%M:%S)] $*"; }
die() { say "ERROR: $*"; exit 1; }
part() { local n=$1 t0; shift; t0=$(date +%s); if "$@" > "$L/$n.log" 2>&1; then say "ok      $n ($(( $(date +%s) - t0 )) s)"; else say "FAILED  $n, see $L/$n.log"; return 1; fi; }
const() { python3 -c "import sc; print(sc.$1)"; }

# 1. host
miss=""; for c in git python3 rsync patch diff docker; do command -v $c > /dev/null || miss="$miss $c"; done
[ -z "$miss" ] || die "missing programs:$miss   (apt-get install -y git python3 rsync patch diffutils)"
docker info > /dev/null 2>&1 || die "docker does not answer (daemon down, or no permission)"
docker buildx version > /dev/null 2>&1 || die "docker buildx is missing"
say "disk free $(df -BG --output=avail . | tail -1 | tr -d ' ') (about 120G for all targets), memory $(awk '/MemTotal/{printf "%d GiB",$2/1048576}' /proc/meminfo), vm.max_map_count $(cat /proc/sys/vm/max_map_count), inotify instances $(cat /proc/sys/fs/inotify/max_user_instances)"
IMAGE=$(const IMAGE); TOOL=$(const TOOL_IMAGE); JB=$(const JDKBUILD_IMAGE); HOSTROOT=$(python3 -c "import sc; print(sc.host_path(sc.ROOT))")
have() { docker image inspect "$1" > /dev/null 2>&1; }

# 2. runtime image, then the patched JDKs (from a copy when tools/jdk-emfile/jdk-emfile-L.tar.xz is there, else built)
jdks() {
  have "$IMAGE" || part image python3 sc.py image || return 1
  local J=tools/jdk-emfile T=tools/jdk-emfile/jdk-emfile-L.tar.xz v p=() rc=0
  if [ -f $T ] && [ ! -d $J/jdk ]; then
    unpack() { sha256sum -c $T.sha256 && mkdir -p $J/jdk && tar -C $J/jdk -xJf $T; }
    part jdk_copy unpack || return 1
  fi
  if [ ! -f $J/jdk/11L/BUILD_INFO ] || [ ! -f $J/jdk/17L/BUILD_INFO ] || [ ! -f $J/jdk/21L/BUILD_INFO ] || [ ! -f $J/jdk/25L/BUILD_INFO ]; then
    have "$JB" || part jdkbuild_image docker build -t "$JB" -f image/Dockerfile.jdkbuild image || return 1
  fi
  for v in 11L 17L 21L 25L; do part jdk_$v python3 sc.py jdk-emfile $v --jobs "$JDK_JOBS" & p+=($!); done
  for v in "${p[@]}"; do wait "$v" || rc=1; done; return $rc
}
# 3. tool image, then Arodnap (built in the tool image: no Java or Maven on the host)
arodnap() {
  have "$TOOL" || part arodnap_image python3 sc.py arodnap-image || return 1
  [ -x arodnap_ext/arodnap-distribution/target/arodnap-0.1.0-bin/arodnap-0.1.0/bin/arodnap ] && { say "ok      arodnap_build (there)"; return 0; }
  part arodnap_build docker run --rm -v "$HOSTROOT:$ROOT" -w "$ROOT" "$TOOL" bash third_party/arodnap_ext/build.sh
}
jdks & a=$!; arodnap & b=$!; rc=0; wait $a || rc=1; wait $b || rc=1
[ $rc = 0 ] || die "setup not complete: fix the failed part and run ./setup.sh again"

# 4. downloads of the targets (the containers need the patched JDKs, so after step 2); a failed one is tried once more at the end
[ "${1:-}" = "--no-fetch" ] && { say "setup done, no target downloads"; exit 0; }
T=("$@"); [ $# -gt 0 ] || read -r -a T < targets/BENCHMARK_61.txt
one() { python3 sc.py fetch "$1" > "$L/fetch_$1.log" 2>&1; local r=$?; python3 sc.py stop "$1" > /dev/null 2>&1; [ $r = 0 ] && echo "[$(date +%H:%M:%S)] ok      fetch $1" || { echo "[$(date +%H:%M:%S)] FAILED  fetch $1, see $L/fetch_$1.log"; return 1; }; }
export -f one
say "fetch ${#T[@]} targets, $FETCH_JOBS at the same time"
: > "$L/fetch_failed.txt"
printf '%s\n' "${T[@]}" | xargs -P "$FETCH_JOBS" -I{} bash -c 'one {} || echo {} >> "$L/fetch_failed.txt"'
bad=(); while read -r n; do say "again: $n"; one "$n" || bad+=("$n"); done < "$L/fetch_failed.txt"
[ ${#bad[@]} = 0 ] || die "fetch failed for: ${bad[*]}"
say "setup done. Next: python3 sc.py pipeline ${T[*]:0:3} ... --dry-run   (see README, Quick start)"
