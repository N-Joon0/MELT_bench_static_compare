# Runtime and build image of MELT_bench_static_compare (copied from MELT_bench/image/Dockerfile, commit 8d37e4f). No server code inside:
# the target trees are bind-mounted by sc.py at /work (run tree), /pristine, /src, /cache, /logs, /scenario, /sc.
# Same Ubuntu release as the working container so the JDK paths match
# (/usr/lib/jvm/java-{11,17,21,25}-openjdk-amd64; JDK 25 added 2026-12-15 for 50_Defold, jammy-updates/universe). Optional EMFILE-note JDKs can be mounted over these paths by sc.py (--emfile-jdk-root).
FROM ubuntu:22.04

ENV DEBIAN_FRONTEND=noninteractive LANG=C.UTF-8 LC_ALL=C.UTF-8

# archive.ubuntu.com ran at about 50 KB/s from this server (2026-10-06), kr mirror about 1.3 MB/s.
ARG APT_MIRROR=http://kr.archive.ubuntu.com/ubuntu
RUN sed -i -E "s#https?://(archive|security)\.ubuntu\.com/ubuntu/?#${APT_MIRROR}/#g" /etc/apt/sources.list

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      openjdk-11-jdk-headless openjdk-17-jdk-headless openjdk-21-jdk-headless openjdk-25-jdk-headless \
      python3 curl ca-certificates bash procps iproute2 lsof strace util-linux \
      unzip zip jq rsync \
 && rm -rf /var/lib/apt/lists/*

# `java` on PATH = JDK 11 (like the working container); scripts use explicit JAVA_HOME paths anyway.
RUN update-alternatives --set java /usr/lib/jvm/java-11-openjdk-amd64/bin/java \
 && update-alternatives --set javac /usr/lib/jvm/java-11-openjdk-amd64/bin/javac

WORKDIR /work
CMD ["sleep", "infinity"]
