# MELT_bench_static_compare

Test bench for comparing static analysis + automatic patch tools on real file-descriptor (FD) leaks of server software.

For each of 6 targets (a real server in the buggy version) this directory gives you:
1. a container of its own (`sc_<number>_<name>`) with the right JDK,
2. the shipped distribution and the **source code of the same version** (checksummed downloads),
3. a **compile-and-swap** step: compile Java files of the source tree (original or patched) and put the classes into the shipped jars,
4. an **exhaustion run**: boot the server with `nofile 1024`, send the leak trigger over and over until the server hits EMFILE ("Too many open files"),
5. a **verdict** for a patched source tree: the same run must no longer reach EMFILE, and the fd count must no longer grow.

What you attach (not part of this directory): the static analysis tool and the patch generator. They read the source tree (`sc.py src-path`),
write a patched copy, and `sc.py evaluate` tells you whether the patch removed the leak. Patch time is measured by your tool; the compile, run and verdict times are in the result files.

This benchmark is independent of the MELT / ResourceManager experiments. It uses no MELT, no RM, no AspectJ. Target definitions come from the
`MELT_bench` repository (commit 8d37e4f); this directory never modifies it and needs nothing from it at run time.

## What you need
- Linux, Docker (CLI + daemon, you may run it as root or in the docker group), python3 >= 3.8 on the host (only the standard library), `rsync` is inside the image.
- About 30 GB of disk (downloads about 2 GB, every target has a pristine tree and a run tree), network access to archive.apache.org, github.com, cdn.crate.io, repo1.maven.org.
- Files created by the containers are owned by root.

## Quick start
```
python3 sc.py image                     # once: builds image sc-runtime:1 (Ubuntu 22.04, JDK 11/17/21, python3)
python3 sc.py fetch 7                   # per target: downloads + checksums, extracts distribution and source, applies the target's setup (fetch.sh)
python3 sc.py baseline 7                # reference runs (see below), writes results/7_Artemis_2/reference.json
python3 sc.py evaluate 7 --patched-dir /path/to/patched/files     # one patched tree: compile, swap, run, verdict
python3 sc.py list                      # all targets, container state, reference numbers
```
A target is given by number (`7`), name (`Artemis_2`) or directory name (`7_Artemis_2`). `python3 sc.py -h` and `python3 sc.py <command> -h` show all options.

## The steps in detail
**fetch** (`sc.py fetch T`). Creates the container, downloads the shipped server distribution (sha pinned in `targets/T/recipe.json`) into `.cache/`, extracts it
into `pristine/T/`, downloads the source archive of the same version into `src/T/` (apache.org archives are checked against the checksum file published next to them;
GitHub tag archives are pinned by sha256 on first download), then runs the target's `fetch.sh` (extra jars, config files the survey needed). `pristine/` is never run.

**reset** (`sc.py reset T`). Restarts the container (kills every process in it) and recreates the run tree `work/T/` (mounted at `/work`) from `pristine/T/`.
Every run starts with a reset, so unpatched and patched runs start from the same state.

**build** (`sc.py build T --variant rebuilt|patched [--patched-dir D]`). No Maven, no Ant, no dependency download:
`javac -proc:none --release R -cp <all jars of the distribution>` compiles only the changed `.java` files, then every produced class replaces the same entry in every jar of the
run tree that contains it (nested classes that the new build no longer produces are removed, new classes go into the jar of the original class; signature files of a changed jar are dropped).
`R` is the class-file version of the original class (never below 8). Compile errors end the evaluation with verdict `COMPILE_ERROR`.
- `rebuilt` = recompile the unmodified leak files from `src/T`. This is the **control**: it proves that our compile-and-swap path reproduces the original behaviour.
- `patched` = compile the files of `--patched-dir` that differ from `src/T`.

**boot / exhaust** (`sc.py exhaust T`). Runs `targets/T/boot.sh baseline 1024` (server with nofile 1024, the shipped heap settings, the survey's settings), then sends the leak trigger
(`targets/T/triggers.json`: http, a command, or a Java client driver, all started inside the container) with the number of sessions of `recipe.json` until EMFILE or `max_triggers`.
EMFILE is recognised by any of: (fd) a measured server process has at least 1021 open fds; (log) a new "Too many open files" line in a log under `/logs` or `/work`;
(note) an EMFILE-note JDK, optional. Every trigger is followed by a read of `/proc/<pid>/fd`, so the number of triggers at EMFILE and the fd growth per trigger are exact.
Results: `results/T/<run>/{result.json, fd_series.csv, failures.log, summary.json}` and a line in `results/INDEX.md`.

**baseline** (`sc.py baseline T`). Run 1 uses the shipped (original) jars and must reach EMFILE. Run 2 (control) uses the rebuilt, unpatched jars and must reach EMFILE after about the same number of
triggers (+-25 %, at least +-30 triggers). Both pass -> `results/T/reference.json` with `control_verdict: PASS`. `evaluate` refuses to run without a passing reference (`--force` overrides).

**evaluate** (`sc.py evaluate T --patched-dir D`). reset -> build patched -> boot -> exhaust with a budget of max(1.5 x reference EMFILE trigger count, reference + 100) -> verdict:

| verdict | meaning |
|---|---|
| `PASS` | budget fully sent, no EMFILE, server alive, fd growth per trigger <= max(10 % of the reference, 0.15 fd/trigger), at most 5 % failed triggers |
| `FAIL_EMFILE` | the patched server still reaches EMFILE (the number of triggers and the growth are in the summary: a partial fix shows a smaller growth) |
| `FAIL_STILL_LEAKING` | no EMFILE within the budget but the fd count still grows (above the PASS limit) |
| `FAIL_SERVER_DIED` | the server process disappeared |
| `COMPILE_ERROR` / `BUILD_FAILED` | javac rejected the patch / nothing to compile (the patch equals the original) / no jar contains the classes |
| `BOOT_FAILED` | the patched server did not start |
| `INCONCLUSIVE_*` | too few triggers completed, or too many triggers failed (the leak was not exercised: the verdict means nothing) |

## Giving a patch to `evaluate`
`python3 sc.py src-path T` prints the host directory of the source root (for 7_Artemis_2: `.../src/7_Artemis_2/apache-artemis-1.4.0`). Run your tool on a **copy** of that tree (or on the files you want to change),
and give `--patched-dir` a directory with the same layout: `<DIR>/<path of the file relative to the source root>`. Only `.java` files that differ from the pristine source are compiled; new files are allowed.
The leak files the survey names are in `targets/T/recipe.json` (`leak_files`). Several files and nested classes are fine; everything must compile against the jars of the shipped distribution.
Do not edit `src/T` itself (it is the reference for the diff).

## Targets
| # | target / issue | JDK | leak file | trigger | sessions | first baseline | upstream fix (calibration) |
|---|---|---|---|---|---|---|---|
| 7 | Artemis_2 ARTEMIS-739 | JDK 11 | `org/apache/activemq/artemis/core/persistence/impl/journal/LargeServerMessageImpl.java` | sidecar_java | 1 | EMFILE at 766 (rebuilt 766), 1.0 fd/trigger, 96 s | PASS |
| 18 | Hadoop_3 HADOOP-2098 | JDK 11 | `org/apache/hadoop/mapred/JobHistory.java` | exec | 8 | EMFILE at 630 (rebuilt 565), 1.529 fd/trigger, 207 s | PASS (hand port) |
| 24 | CrateDB crate/crate#13027 | JDK 21 | `org/elasticsearch/monitor/os/OsProbe.java` | http | 1 | EMFILE at 215 (rebuilt 215), 4.0 fd/trigger, 241 s | PASS |
| 25 | Artemis_3 ARTEMIS-3467 | JDK 11 | `org/apache/activemq/artemis/core/persistence/impl/journal/LargeBody.java` | exec | 8 | EMFILE at 745 (rebuilt 745), 1.0 fd/trigger, 155 s | PASS |
| 72 | IoTDB_2 IOTDB-1574 | JDK 11 | `org/apache/iotdb/db/query/control/FileReaderManager.java` +1 | sidecar_java | 8 | EMFILE at 884 (rebuilt 888), 0.997 fd/trigger, 232 s | PASS |
| 82 | HBase_6 HBASE-26533 | JDK 11 | `org/apache/hadoop/hbase/regionserver/StoreScanner.java` | sidecar_java | 8 | EMFILE at 307 (rebuilt 313), 1.957 fd/trigger, 76 s | PASS |

All numbers are from the first `baseline` run on 2026-12-07 (Ubuntu 22.04 host, 512 CPUs). `EMFILE at` = leak triggers completed when the server reached the limit.

The numbering has gaps on purpose: targets 2, 6 and 74 of the survey are not part of this release, because the tester is not calibrated on them yet (their upstream fix does not apply to the old source).

## Calibration with the upstream fixes (`sc.py oracle T`)
`sc.py oracle T` evaluates the real upstream fix of the target (`targets/T/upstream_fix/fix.patch`, the main-source hunks of the fix commit, applied to a copy of the source with `patch -p1`).
A correct fix must give `PASS`; this is how we checked that the tester does not turn good patches into failures. Results of 2026-12-07 (RM-free, baseline numbers above):

| target | fix | verdict | growth fd/trigger (reference -> patched) | triggers sent |
|---|---|---|---|---|
| 7_Artemis_2 | apache/activemq-artemis PR 806 (ARTEMIS-739) | PASS | 1.0 -> 0.0 | 1149, no EMFILE |
| 18_Hadoop_3 | hand port of HADOOP-2098 (two calls in JobInProgress, see `upstream_fix/SOURCE.txt`) | PASS | 1.53 -> 0.115 | 945, no EMFILE |
| 24_CrateDB | crate/crate PR 13029 | PASS | 4.0 -> 0.0 | 323, no EMFILE |
| 25_Artemis_3 | commit 9ed12b53d6 (ARTEMIS-3467) | PASS | 1.0 -> 0.0 | 1118, no EMFILE |
| 72_IoTDB_2 | commit 45f59521c6 (IOTDB-1574) | PASS | 1.0 -> 0.024 | 1326, no EMFILE |
| 82_HBase_6 | commit 554580f966 (HBASE-26533) | PASS | 1.96 -> -0.03 | 461, no EMFILE |

The noise floor is about 0.1 fd/trigger with 8 sessions (client JVMs of the trigger come and go): that is why `PASS` allows 0.15 fd/trigger.

## Layout
```
sc.py                    host CLI (python3 stdlib + docker CLI)
lib/                     runs inside the containers (mounted at /sc): sc_fetch.py, sc_build.py, sc_exhaust.py, java/ (client sidecar)
image/Dockerfile         sc-runtime:1
targets/<n>_<name>/      tracked: recipe.json, target.json, scenario.json, boot.sh, fetch.sh, triggers.json, driver/, conf/, src/ (test-only helper sources)
.cache/ pristine/ src/ work/ logs/ results/      created on demand, not tracked
```
`targets/T/*` were copied from MELT_bench (commit 8d37e4f) and adapted to this layout: fetch scripts write into `/pristine`, paths are `/work`, `/logs`, `/scenario`, `/sc`.
The unused `aj` / `rm` branches of the copied `boot.sh` files (MELT_bench legs) are dead code here: `sc.py` always calls `boot.sh baseline`.

## Cautions
- One run per target at a time (a target container has one server). Different targets can run in parallel.
- Settings of the survey are kept: nofile 1024, no `-Xmx` unless the target's `boot.sh` sets one, `-XX:ActiveProcessorCount=4`.
- 24_CrateDB reads the host cgroup tree (container `--cgroupns host`); the fds per probe depend on the cgroup depth of your host, so its numbers can differ from ours.
- Some targets start several JVMs (Artemis_3, IoTDB_2, HBase_6); the measured process is the leaking one.
- `sc.py reset` deletes `work/T` and recreates it. `sc.py rm T --yes` removes only the container.
- Optional: `SC_EMFILE_JDK_ROOT=<dir with 11L 17L 21L>` mounts patched JDKs (MELT_bench `tools/jdk-emfile`) that write an EMFILE note file; not needed.
- In a Docker-in-Docker working container set `SC_HOST_ROOT` to the host path of this directory if the automatic detection fails.
