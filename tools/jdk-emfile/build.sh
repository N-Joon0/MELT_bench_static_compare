#!/bin/bash
# Builds an OpenJDK with the EMFILE note (patches/emfile_note.patch) for one of the JDKs the targets run on: 11, 17, 21, 25.
# The patched JDK is mounted over the image's JDK in the scenario containers (see MOUNT_AT in BUILD_INFO).
#
# Usage: build.sh <11|17|21|25|11L|17L|21L|25L> [step ...]   (L = latest security release of 2026-11-30, see below)     steps: deps fetch extract patch configure make deploy verify   (default: all, in this order)
#        DEST=<dir> build.sh 17 deploy verify  deploy somewhere else (default DEST=<this dir>/jdk/<version>)
#        JOBS=<n>  build.sh 17 make            make jobs (default min(nproc, 96))
#        BOOT_JDK=<dir> build.sh 17            boot JDK (default: the first existing one of the candidates below)
#
# Sources (pinned by sha256):
#   11, 17, 21: the Ubuntu 22.04 source packages of exactly the JDK builds inside the runtime image (hbc-newbench:1:
#               11.0.32.1+1, 17.0.20.1+1, 21.0.12.1+1). Superseded versions are gone from the Ubuntu pool, so Launchpad is tried too.
#   25:         the upstream OpenJDK tag jdk-25.0.2+10 (GitHub openjdk/jdk25u), the build of /root/jdks/jdk25 used in the survey.
# The patch is one hook in libjava (jni_util_md.c, getErrorString): every EMFILE is recorded in a memory-mapped file named by the
# environment variable EMFILE_NOTE_FILE. Nothing is added to the successful open paths.
# deploy refuses to overwrite an existing DEST: running containers have it bind-mounted.
# MELT_bench_static_compare: copied from MELT_bench tools/jdk-emfile (2026-12-24); `sc.py jdk-emfile` runs it inside the build image image/Dockerfile.jdkbuild
# (boot JDKs, conf/ and certificates = the JDKs of sc-runtime:1, build packages installed). Only 11L, 17L, 21L, 25L are used by sc.py.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
V="${1:-}"; [ -n "$V" ] || { sed -n '2,13p' "$0"; exit 2; }
shift || true
LP=https://launchpad.net/ubuntu/+archive/primary/+sourcefiles
SRC_PARENT="$HERE/src/$V"
DL="$HERE/dl/$V"
PATCH_NAME=emfile_note.patch      # 11 and 17; 21 and 25 use emfile_note_jnienv.patch (getLastErrorString(JNIEnv *) there)
DEST="${DEST:-$HERE/jdk/$V}"
JOBS="${JOBS:-$(n=$(nproc); [ "$n" -gt 96 ] && n=96; echo "$n")}"

# per-version settings: FILES = "name|sha256" lines (Ubuntu) or the one tarball (25); CONF_FROM = JDK whose conf/ and lib/security are copied
case "$V" in
  11)
    KIND=ubuntu; PKG=openjdk-lts; UVER="11.0.32.1+1-1ubuntu1~22.04"; OVER="11.0.32.1+1"; EXPECT=11.0.32.1
    MIRRORS=("http://security.ubuntu.com/ubuntu/pool/main/o/$PKG" "http://archive.ubuntu.com/ubuntu/pool/main/o/$PKG" "$LP/$PKG/$UVER")
    FILES=("${PKG}_${OVER}.orig.tar.xz|f5e6c486965bebbd9fae86ac8dae66c2c58f00e9dc861ef06ab3c6b9f3cc0176"
           "${PKG}_${UVER}.debian.tar.xz|7d3c5ab05d1812cc79c881451979e8093eacc15c9cf1532a548d7277360029ea"
           "${PKG}_${UVER}.dsc|c388165a9003e99cbe5f50f5bd2275ff52895bd2f226426552010046f6ad2b99")
    BOOT_CANDIDATES=(/usr/lib/jvm/java-11-openjdk-amd64)
    CONF_FROM=/usr/lib/jvm/java-11-openjdk-amd64; MOUNT_AT=/usr/lib/jvm/java-11-openjdk-amd64
    VERSION_ARGS=(--with-version-pre= --with-version-build=1 --with-version-opt=post-1ubuntu1-22.04-Ubuntu --with-pcsclite=system)
    ;;
  17)
    KIND=ubuntu; PKG=openjdk-17; UVER="17.0.20.1+1-1~22.04"; OVER="17.0.20.1+1"; EXPECT=17.0.20.1
    MIRRORS=("$LP/$PKG/$UVER")
    FILES=("@17")        # filled from FILES_17 below
    BOOT_CANDIDATES=(/usr/lib/jvm/java-17-openjdk-amd64 /root/jdks/jdk17_h/java-17-openjdk-amd64)
    CONF_FROM=""; MOUNT_AT=/usr/lib/jvm/java-17-openjdk-amd64
    VERSION_ARGS=(--with-version-pre= --with-version-build=1 --with-version-opt=ubuntu-22.04 --with-pcsclite=system)
    ;;
  21)
    KIND=ubuntu; PKG=openjdk-21; UVER="21.0.12.1+1-1~22.04.4"; OVER="21.0.12.1+1"; EXPECT=21.0.12.1
    MIRRORS=("$LP/$PKG/$UVER")
    FILES=("@21")
    BOOT_CANDIDATES=(/usr/lib/jvm/java-21-openjdk-amd64)
    CONF_FROM=/usr/lib/jvm/java-21-openjdk-amd64; MOUNT_AT=/usr/lib/jvm/java-21-openjdk-amd64
    VERSION_ARGS=(--with-version-pre= --with-version-build=1 --with-version-opt=ubuntu-22.04 --with-pcsclite=system)
    PATCH_NAME=emfile_note_jnienv.patch
    ;;
  25)
    KIND=github; EXPECT=25.0.2
    TARBALL="jdk25u-jdk-25.0.2+10.tar.gz"
    TAR_URL="https://github.com/openjdk/jdk25u/archive/refs/tags/jdk-25.0.2%2B10.tar.gz"
    TAR_SHA="@25"
    BOOT_CANDIDATES=(/usr/lib/jvm/java-25-openjdk-amd64 /root/jdks/jdk25)
    CONF_FROM=""; MOUNT_AT=/jdks/jdk25; PATCH_NAME=emfile_note_jnienv.patch
    VERSION_ARGS=(--with-version-pre= --with-version-build=10 --with-version-opt=)
    ;;
  11L|17L|21L|25L)
    # latest Ubuntu 22.04 (jammy-updates) builds as of 2026-11-30, user decision: run the experiments on the newest security releases.
    # The exact survey builds (11, 17, 21, 25 above) are kept as a fallback to tell JDK-version effects from target effects.
    KIND=ubuntu; PINNED=1; V0="${V%L}"
    case "$V0" in
      11) PKG=openjdk-lts; UVER="11.0.33.1+1-1ubuntu1~22.04.1"; OVER="11.0.33.1+1"; EXPECT=11.0.33.1; POOL=main; B=1
          SHAS=(688050d1f548a84796569d77f1be780aeed4871adbbbfe4ab935c3dbf4037aaf e43a9aa19298df660b666d75afa12dc65d200927197c2561daf2702054fc82aa 39602ca3d06353572f36466e7b2b6e6106802126a2971cd874363d429006fd7e 0)
          BOOT_CANDIDATES=(/usr/lib/jvm/java-11-openjdk-amd64); CONF_FROM=/usr/lib/jvm/java-11-openjdk-amd64 ;;
      17) PKG=openjdk-17; UVER="17.0.21.1+2-1~22.04.1"; OVER="17.0.21.1+2"; EXPECT=17.0.21.1; POOL=universe; B=2
          SHAS=(40c1bb4cfdfd3b3f476a60b66b01317d5c772c8f9e903cad7158a8fa8da0b712 2ba6b38f209bb28786a42c2c24e1027d9f85ef65bbe03fa8a220b061f28cc078 8cced03377e1be97613ef0fe2f46e3c88399099bf3b776dff04daab50e8ab3e4 3fb8083be7e0062b97d78eaff64e886d2b8d353565c68de518deeb4e23468da2)
          BOOT_CANDIDATES=(/usr/lib/jvm/java-17-openjdk-amd64 /root/jdks/jdk17_h/java-17-openjdk-amd64); CONF_FROM="" ;;
      21) PKG=openjdk-21; UVER="21.0.13.1+2-1~22.04.1"; OVER="21.0.13.1+2"; EXPECT=21.0.13.1; POOL=universe; B=2
          SHAS=(a92fb3c8db108ba36471f441ee61c829cfb22c03999dfd26977c88132eeb6349 f778e852a4de9dbc8a823a503ed776c40b4bfb5098019459f89983056d840a7d 1f898f555f8f114f5455f0d9d13ae6441356d9b8c5214b98da27ca235c47d594 3fb8083be7e0062b97d78eaff64e886d2b8d353565c68de518deeb4e23468da2)
          BOOT_CANDIDATES=(/usr/lib/jvm/java-21-openjdk-amd64); CONF_FROM=/usr/lib/jvm/java-21-openjdk-amd64 ;;
      25) PKG=openjdk-25; UVER="25.0.5.1+2-1~22.04.1"; OVER="25.0.5.1+2"; EXPECT=25.0.5; POOL=universe; B=2
          SHAS=(a2c962c5270baaace9bc214f69d98dd0125b69ccd475d0ecb2364d887b284409 4eca0ddb237c1602588551dc87a338b48fed6e1ff27f6617831f06c6a68c927d ab8bbc79732d4d51cf931b9639cc010911b88ec8bf7c77659d49ca85471e7cb2 3fb8083be7e0062b97d78eaff64e886d2b8d353565c68de518deeb4e23468da2)
          BOOT_CANDIDATES=(/usr/lib/jvm/java-25-openjdk-amd64 /root/jdks/jdk25); CONF_FROM="" ;;
    esac
    MIRRORS=("http://security.ubuntu.com/ubuntu/pool/$POOL/o/$PKG" "http://archive.ubuntu.com/ubuntu/pool/$POOL/o/$PKG" "$LP/$PKG/$UVER")
    FILES=("${PKG}_${OVER}.orig.tar.xz|${SHAS[0]}" "${PKG}_${UVER}.debian.tar.xz|${SHAS[1]}" "${PKG}_${UVER}.dsc|${SHAS[2]}")
    [ "${SHAS[3]}" = 0 ] || FILES+=("${PKG}_${OVER}.orig-googletest.tar.xz|${SHAS[3]}")
    MOUNT_AT=/usr/lib/jvm/java-$V0-openjdk-amd64; [ "$V0" = 25 ] && MOUNT_AT=/jdks/jdk25
    VERSION_ARGS=(--with-version-pre= --with-version-build=$B --with-version-opt=ubuntu-22.04)
    [ "$V0" = 11 ] && VERSION_ARGS+=(--with-pcsclite=system) || VERSION_ARGS+=(--with-pcsclite=system)
    case "$V0" in 21|25) PATCH_NAME=emfile_note_jnienv.patch ;; esac
    ;;
  *) echo "unknown JDK version $V (11, 17, 21, 25 = survey builds; 11L, 17L, 21L, 25L = latest)" >&2; exit 2 ;;
esac
PATCH="$HERE/patches/$PATCH_NAME"
# sha256 of the downloaded files of 17, 21 and 25 (taken from the .dsc checksums / computed at the first fetch, 2026-11-30)
FILES_SHA_FILE="$HERE/sources.sha256"

BOOT=""
if [ -n "${BOOT_JDK:-}" ]; then BOOT="$BOOT_JDK"; else for c in "${BOOT_CANDIDATES[@]}"; do [ -x "$c/bin/java" ] && { BOOT="$c"; break; }; done; fi
[ -z "$CONF_FROM" ] && CONF_FROM="$BOOT"

log() { echo "[jdk-emfile $V $(date +%H:%M:%S)] $*"; }
die() { echo "[jdk-emfile $V] ERROR: $*" >&2; exit 1; }
sha_of() { sha256sum "$1" | cut -d' ' -f1; }
want_sha() { grep -F "  $1" "$FILES_SHA_FILE" 2>/dev/null | cut -d' ' -f1 || true; }   # "<sha256>  <version>/<file>"

# the file list of one version: name|sha256 (sha empty when the first fetch has not pinned it yet)
file_list() {
  if [ "$V" = 11 ] || [ "${PINNED:-0}" = 1 ]; then printf '%s\n' "${FILES[@]}"; return; fi
  if [ "$KIND" = github ]; then echo "$TARBALL|$(want_sha "$V/$TARBALL")"; return; fi
  for f in "${PKG}_${UVER}.dsc" "${PKG}_${UVER}.debian.tar.xz" "${PKG}_${OVER}.orig.tar.xz" "${PKG}_${OVER}.orig-googletest.tar.xz"; do
    echo "$f|$(want_sha "$V/$f")"
  done
}

step_deps() {
  [ -n "$BOOT" ] || die "no boot JDK found among: ${BOOT_CANDIDATES[*]} (set BOOT_JDK=, or apt-get install openjdk-$V-jdk-headless)"
  local P=(autoconf build-essential dpkg-dev file patch unzip zip xz-utils ca-certificates-java libasound2-dev libcups2-dev libfontconfig-dev
           libfreetype-dev libgif-dev libharfbuzz-dev libjpeg-dev liblcms2-dev libpcsclite-dev libpng-dev libx11-dev libxext-dev libxrandr-dev
           libxrender-dev libxt-dev libxtst-dev zlib1g-dev)
  local missing=()
  for p in "${P[@]}"; do dpkg -s "$p" >/dev/null 2>&1 || missing+=("$p"); done
  [ ${#missing[@]} -eq 0 ] || die "missing packages: ${missing[*]}  (apt-get install -y ${missing[*]})"
  log "build dependencies present; boot JDK $BOOT ($("$BOOT/bin/java" -version 2>&1 | head -1))"
}

step_fetch() {
  mkdir -p "$DL"
  local entry f want got m ok
  while IFS= read -r entry; do
    f="${entry%%|*}"; want="${entry##*|}"
    if [ -f "$DL/$f" ] && { [ -z "$want" ] || [ "$(sha_of "$DL/$f")" = "$want" ]; }; then log "have $f"; continue; fi
    ok=no
    if [ "$KIND" = github ]; then MIRRORS=("$TAR_URL"); fi
    for m in "${MIRRORS[@]}"; do
      local url="$m/$f"; [ "$KIND" = github ] && url="$m"
      log "download $url"
      if curl -fL --retry 8 --retry-all-errors --retry-delay 5 -sS -o "$DL/$f.part" "$url"; then
        got="$(sha_of "$DL/$f.part")"
        if [ -z "$want" ] || [ "$got" = "$want" ]; then
          mv "$DL/$f.part" "$DL/$f"; ok=yes
          [ -n "$want" ] || echo "$got  $V/$f" >> "$FILES_SHA_FILE" && log "sha256 ok $got"
          break
        fi
        log "sha256 mismatch from $m (got $got)"
      fi
      rm -f "$DL/$f.part"
    done
    [ "$ok" = yes ] || die "could not fetch $f with the expected sha256"
  done < <(file_list)
}

SRC=""
src_dir() {
  if [ "$KIND" = ubuntu ]; then SRC="$SRC_PARENT/${PKG}-${OVER}"; else SRC="$SRC_PARENT/jdk25u-jdk-25.0.2-10"; fi
}

step_extract() {
  src_dir
  [ -d "$SRC" ] && { log "source tree exists: $SRC"; return; }
  mkdir -p "$SRC_PARENT"
  if [ "$KIND" = ubuntu ]; then
    local entry f
    while IFS= read -r entry; do f="${entry%%|*}"; [ -e "$SRC_PARENT/$f" ] || cp "$DL/$f" "$SRC_PARENT/$f"; done < <(file_list)   # dpkg-source looks next to the .dsc
    (cd "$SRC_PARENT" && dpkg-source -x "${PKG}_${UVER}.dsc" "$SRC")      # verifies the checksums in the .dsc and applies debian/patches
  else
    mkdir -p "$SRC.part" && tar -xzf "$DL/$TARBALL" -C "$SRC.part" --strip-components=1 && mv "$SRC.part" "$SRC"
  fi
  [ -f "$SRC/src/java.base/unix/native/libjava/jni_util_md.c" ] || die "unexpected source layout: jni_util_md.c missing"
}

step_patch() {
  src_dir
  [ -f "$PATCH" ] || die "missing $PATCH"
  if (cd "$SRC/src/java.base" && patch -p1 -R --dry-run -s < "$PATCH" >/dev/null 2>&1); then log "patch already applied"; return; fi
  log "jni_util_md.c before the patch: sha256 $(sha_of "$SRC/src/java.base/unix/native/libjava/jni_util_md.c")"
  (cd "$SRC/src/java.base" && patch -p1 --no-backup-if-mismatch < "$PATCH")
  grep -q EMFILE_NOTE_FILE "$SRC/src/java.base/unix/native/libjava/jni_util_md.c" || die "patch applied but EMFILE_NOTE_FILE not found"
}

step_configure() {
  src_dir
  [ -n "$BOOT" ] || die "no boot JDK"
  local args=(--with-boot-jdk="$BOOT" --with-debug-level=release --with-native-debug-symbols=none --enable-unlimited-crypto
              --with-zlib=system --with-giflib=system --with-libpng=system --with-libjpeg=system --with-lcms=system --with-harfbuzz=system
              --disable-warnings-as-errors --disable-javac-server --with-stdc++lib=dynamic --with-jvm-variants=server
              "${VERSION_ARGS[@]}")
  [ "$KIND" = ubuntu ] && args+=(--with-vendor-name=Ubuntu)
  (cd "$SRC" && bash configure "${args[@]}" --with-jobs="$JOBS")
}

step_make() {
  src_dir
  (cd "$SRC" && DEBIAN_JDK_BASE_DIR="$BOOT" make images)
  local img; img="$(ls -d "$SRC"/build/*/images/jdk | head -1)"
  [ -x "$img/bin/java" ] || die "no image after make"
}

# deployed JDK = built image + conf/ and lib/security (cacerts) of a reference JDK, so that config and certificates equal the image JDK
step_deploy() {
  src_dir
  local img; img="$(ls -d "$SRC"/build/*/images/jdk 2>/dev/null | head -1)"
  [ -n "$img" ] && [ -x "$img/bin/java" ] || die "build the JDK first (no image under $SRC/build)"
  [ ! -e "$DEST" ] || die "$DEST exists; remove it first (containers that mount it must be recreated afterwards)"
  [ -d "$CONF_FROM/conf" ] || die "reference JDK for conf/ missing: $CONF_FROM"
  local tmp="$DEST.part"
  rm -rf "$tmp"; mkdir -p "$(dirname "$DEST")" "$tmp"
  cp -a "$img/." "$tmp/"
  rm -rf "$tmp/demo" "$tmp/man" "$tmp/legal" "$tmp/conf" "$tmp/lib/security"
  cp -a "$CONF_FROM/conf" "$tmp/conf"
  cp -a "$CONF_FROM/lib/security" "$tmp/lib/security"
  [ ! -f "$CONF_FROM/lib/jvm.cfg" ] || { rm -f "$tmp/lib/jvm.cfg"; cp -a "$CONF_FROM/lib/jvm.cfg" "$tmp/lib/jvm.cfg"; }
  {
    echo "built_at=$(date -u +%FT%TZ)"
    echo "jdk=$V"
    echo "mount_at=$MOUNT_AT"
    echo "source=${PKG:-jdk25u}_${UVER:-jdk-25.0.2+10}"
    echo "patch_sha256=$(sha_of "$PATCH")"
    echo "libjava_sha256=$(sha_of "$tmp/lib/libjava.so")"
    echo "boot_jdk=$BOOT"
    echo "conf_from=$CONF_FROM"
  } > "$tmp/BUILD_INFO"
  mv "$tmp" "$DEST"
  if ! "$DEST/bin/java" -Xshare:dump >/dev/null 2>&1; then log "warning: java -Xshare:dump failed (no CDS archive)"; fi
  log "deployed to $DEST (see $DEST/BUILD_INFO)"
}

# Checks: version string, the note code is in libjava.so, a real EMFILE (ulimit -n 64) produces a note (file, socket, accept paths)
step_verify() {
  [ -x "$DEST/bin/java" ] || die "no $DEST/bin/java"
  local ver; ver="$("$DEST/bin/java" -version 2>&1)"
  echo "$ver" | head -2
  echo "$ver" | grep -q "$EXPECT" || die "unexpected java version (want $EXPECT)"
  grep -q EMFILE_NOTE_FILE "$DEST/lib/libjava.so" || die "libjava.so has no EMFILE note code"
  local t; t="$(mktemp -d)"
  cat > "$t/T.java" <<'EOF'
import java.io.*;
import java.net.*;
import java.nio.channels.*;
import java.nio.file.*;
public class T { public static void main(String[] a) throws Exception {
  new ServerSocket(0).close(); SocketChannel.open().close(); Files.newDirectoryStream(Paths.get("/etc")).close();   // load libnet/libnio before fds run out
  java.util.List<Object> keep = new java.util.ArrayList<>(); int f1 = 0, f2 = 0, f3 = 0;
  for (int i = 0; i < 200; i++) { try { keep.add(new FileInputStream("/etc/hostname")); } catch (IOException e) { f1++; } }
  for (int i = 0; i < 20; i++) { try { keep.add(new ServerSocket(0)); } catch (IOException e) { f2++; } }
  for (int i = 0; i < 20; i++) { try { keep.add(SocketChannel.open()); } catch (IOException e) { f3++; } }
  int f4 = 0; for (int i = 0; i < 20; i++) { try { keep.add(Files.newDirectoryStream(Paths.get("/etc"))); } catch (IOException e) { f4++; } }
  System.out.println("failed opens: file=" + f1 + " server-socket=" + f2 + " nio-socket=" + f3 + " dirstream=" + f4); } }
EOF
  "$DEST/bin/javac" -d "$t" "$t/T.java"
  local out; out="$(cd "$t" && ulimit -n 64 && EMFILE_NOTE_FILE="$t/note" "$DEST/bin/java" -cp "$t" T)"
  echo "$out"
  local res; res="$(python3 -I "${NOTE_READER:-$HERE/../../lib/sc_emfile_note.py}" "$t/note")"
  echo "$res"
  echo "$res" | grep -Eq 'total=[1-9]' || die "no EMFILE recorded in the note file"
  rm -rf "$t"
  log "verify OK"
}

STEPS=("$@")
[ ${#STEPS[@]} -gt 0 ] || STEPS=(deps fetch extract patch configure make deploy verify)
for s in "${STEPS[@]}"; do
  case "$s" in
    deps|fetch|extract|patch|configure|make|deploy|verify) log "step $s"; "step_$s" ;;
    *) die "unknown step $s" ;;
  esac
done
