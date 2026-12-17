# MELT_bench_static_compare

**Arodnap: read [ARODNAP_DECISIONS.md](ARODNAP_DECISIONS.md) first** (why it is here, which version, what was changed, what was not done).

Test bench for comparing static analysis + automatic patch tools on real file-descriptor (FD) leaks of server software.

For each of 39 targets (a real server in the buggy version) this directory gives you:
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
**Read [targets/STATUS.md](targets/STATUS.md) first**: what the maintainer confirmed for each target (download, boot, leak trigger) and what not, the known problems of single targets, and a suggested order.

First setup on a new machine (once):
```
git clone https://github.com/N-Joon0/MELT_bench_static_compare.git && cd MELT_bench_static_compare
docker run --rm hello-world                       # Docker works?  python3 --version  (>= 3.8)
python3 sc.py image                               # builds image sc-runtime:1 (Ubuntu 22.04, JDK 11/17/21/25, python3)
python3 sc.py arodnap-image                       # builds the tool image sc-arodnap:1 (Arodnap runs there)
bash third_party/arodnap_ext/build.sh             # clones Arodnap v0.1.0 (pinned commit), applies MELT_ext.diff, builds it -> arodnap_ext/  (needs network, JDK 21, Maven; a few minutes)
```
Per target (example: `18`; a target is a number, a name or a directory name; `python3 sc.py list` shows all):
```
python3 sc.py fetch 18                            # container, checksummed downloads, distribution + source of the bug version
python3 sc.py baseline 18                         # reference runs; writes results/18_Hadoop_3/reference.json (needed by `evaluate`; takes minutes to hours)
python3 sc.py arodnap 18 --ext                    # Arodnap on a copy of src/18_Hadoop_3 -> results/18_Hadoop_3/arodnap_ext_<time>/ (summary.json, arodnap.log, out/patches/)
python3 sc.py evaluate 18 --patch results/18_Hadoop_3/arodnap_ext_<time>/out/patches/arodnap.patch    # only if a patch exists: compile, swap, same exhaustion run, verdict
python3 sc.py stop 18                             # stop the target container when done
```
`python3 sc.py arodnap 18 --ext --evaluate` runs the last two steps in one command. Another tool's patch goes into `evaluate --patch FILE` (a unified diff relative to the source root) or `evaluate --patched-dir DIR`.

What to know before you start:
- Which result is which: `results/INDEX.md` has one row per run. A run that ends in `FAIL_TOOL` / `FAIL_NO_PATCH` is a **result** (the tool failed or produced no patch), not a harness error. Do not repair it; write it down (see the Arodnap section and `ARODNAP_DECISIONS.md`).
- Arodnap runs with `-Xmx64g` and has no time limit; a run can take hours. Run only one thing per target at a time (two runs of the same target share one container).
- Files created by the containers are owned by root. Downloads and extracted trees are not in git (`.cache/`, `pristine/`, `src/`, `work/`, `logs/`, `results/`).
- `sc.py arodnap-paper` and the files `lib/sc_paper_*.py` are a reference experiment that exists only on the maintainer's disk; ignore them.
- More targets are added to the repository over time: `git pull`, then `python3 sc.py list`.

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

**baseline** (`sc.py baseline T`). Run 1 uses the shipped (original) jars and must reach EMFILE. Run 2 (control) uses the rebuilt, unpatched jars and must reach EMFILE as well. The two trigger counts are not compared (they differ from run to run with 20 concurrent sessions); the ratio is written to the reference as `rebuilt_over_original`.
Both reach EMFILE -> `results/T/reference.json` with `control_verdict: PASS` and the fixed trigger budget of the target, `budget_triggers` = 1.5 x the larger of the two EMFILE counts, rounded up to 100.
`evaluate` refuses to run without a passing reference (`--force` overrides).

**evaluate** (`sc.py evaluate T --patched-dir D`). reset -> build patched -> boot -> exhaust with the fixed budget `budget_triggers` of the target (the same number for every tool and every re-run; `recipe.json` `run.min_budget_triggers` can raise it, `--max-triggers N` replaces it, `--factor F` replaces it by max(F x original EMFILE count, original + 100)) -> verdict:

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
| 2 | Artemis ARTEMIS-3105 | JDK 11 | `org/apache/activemq/artemis/core/persistence/impl/journal/LargeBody.java` | exec | 20 | EMFILE at 890 (rebuilt 897), 0.998 fd/trigger, 71 s (2026-12-15) | not checked |
| 6 | Jena JENA-1586 | JDK 11 | `org/apache/jena/fuseki/mgt/ActionDatasets.java` | http | 20 | EMFILE at 21 (rebuilt 21), 4.015 fd/trigger, 10 s (2026-12-15) | not checked |
| 7 | Artemis_2 ARTEMIS-739 | JDK 11 | `org/apache/activemq/artemis/core/persistence/impl/journal/LargeServerMessageImpl.java` | sidecar_java | 1 | EMFILE at 766 (rebuilt 766), 1.0 fd/trigger, 96 s | PASS |
| 10 | Zeppelin ZEPPELIN-6256 | JDK 11 | `org/apache/zeppelin/interpreter/launcher/SparkInterpreterLauncher.java` | exec | 20 | EMFILE at 2418 (rebuilt 2381), 0.272 fd/trigger, 877 s (2026-12-15) | not checked |
| 12 | Cassandra CASSANDRA-4571 | JDK 11 | `org/apache/cassandra/db/CollationController.java` | exec | 20 | EMFILE at 241 (rebuilt 240), 2.312 fd/trigger, 21 s (2026-12-15) | not checked |
| 14 | Solr Solr 3.5.0 admin page keeps admin-extra.html open | JDK 11 | `org/apache/solr/handler/admin/ShowFileRequestHandler.java` | http | 20 | EMFILE at 742 (rebuilt 754), 1.032 fd/trigger, 14 s (2026-12-15) | not checked |
| 18 | Hadoop_3 HADOOP-2098 | JDK 11 | `org/apache/hadoop/mapred/JobHistory.java` | exec | 8 | EMFILE at 630 (rebuilt 565), 1.529 fd/trigger, 207 s | PASS (hand port) |
| 24 | CrateDB crate/crate#13027 | JDK 21 | `org/elasticsearch/monitor/os/OsProbe.java` | http | 1 | EMFILE at 215 (rebuilt 215), 4.0 fd/trigger, 241 s | PASS |
| 25 | Artemis_3 ARTEMIS-3467 | JDK 11 | `org/apache/activemq/artemis/core/persistence/impl/journal/LargeBody.java` | exec | 8 | EMFILE at 745 (rebuilt 745), 1.0 fd/trigger, 155 s | PASS |
| 72 | IoTDB_2 IOTDB-1574 | JDK 11 | `org/apache/iotdb/db/query/control/FileReaderManager.java` +1 | sidecar_java | 8 | EMFILE at 884 (rebuilt 888), 0.997 fd/trigger, 232 s | PASS |
| 74 | Hive HIVE-24569 | JDK 11 | `org/apache/hadoop/hive/llap/log/LlapWrappedAppender.java` | sidecar_java | 20 | EMFILE at 498 (rebuilt 502), 0.986 fd/trigger, 13 s (2026-12-15) | not checked |
| 80 | Artemis_4 Artemis 2.5.0 journal load: getPersistentSize opens the large-message file of every stored message and keeps it open | JDK 11 | `org/apache/activemq/artemis/core/persistence/impl/journal/LargeServerMessageImpl.java` | exec | 20 | EMFILE at 422 (rebuilt 342), 0.137 fd/trigger, 366 s (2026-12-15) | not checked |
| 82 | HBase_6 HBASE-26533 | JDK 11 | `org/apache/hadoop/hbase/regionserver/StoreScanner.java` | sidecar_java | 8 | EMFILE at 307 (rebuilt 313), 1.957 fd/trigger, 76 s | PASS |

The numbers of the first six targets are from the first `baseline` run on 2026-12-07, the others from 2026-12-15 (Ubuntu 22.04 host, 512 CPUs). `EMFILE at` = leak triggers completed when the server reached the limit.

The numbering has gaps: the table above shows the first thirteen targets (the first six have an upstream-fix calibration and Arodnap runs; the others are file-leak targets of `MELT_bench` with baseline numbers from 2026-12-15). All 39 targets are in `targets/`, each added by its own commit; `targets/STATUS.md` lists every one with its state (see also "Publishing a target"). Definition files of a target are copied from `MELT_bench/scenarios/<t>`; `fetch.sh` paths are adapted to `/pristine`, `/cache`, `/sc`; the downloads of `recipe.json` come from `MELT_bench/targets.csv`. `scenario.json` may carry `"prepare"` (a script run once inside the container after the health check and before the first trigger, `prepare_timeout` seconds; a failure is BOOT_FAILED). `recipe.json` `run` may carry `ignore_server_died`, `emfile_only_verdict`, `min_budget_triggers` (for a trigger that restarts the server, where 20 concurrent sessions make most triggers fail and only "EMFILE reached or not" counts).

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

## Detector + patch generator: Arodnap (`sc.py arodnap`)
Arodnap (typetools/arodnap 0.1.0: Checker Framework Resource Leak Checker, then fixes of the leaks it finds) needs the **whole project source**, not only the leak file, and it runs the project's own build.
It therefore runs **outside the target containers**, in its own tool container (`sc-arodnap:1`: JDK 11/17/21, Maven, Ant; it never starts a server). Only its patch goes into the normal container flow:
```
bash third_party/arodnap_ext/build.sh        # once: Arodnap v0.1.0 (pinned commit) + MELT_ext.diff -> arodnap_ext/ (needs network, JDK 21, Maven)
python3 sc.py arodnap-image                  # once: builds sc-arodnap:1
python3 sc.py arodnap 72 --ext               # phase 1: copy of src/T -> `arodnap repair` (JDK 17) -> results/T/arodnap_<run>/{arodnap.log, out/patches/arodnap.patch, out/report.json, summary.json}
python3 sc.py evaluate 72 --patch results/72_IoTDB_2/arodnap_<run>/out/patches/arodnap.patch    # phase 2: unchanged compile-swap-exhaust flow
python3 sc.py arodnap 72 --ext --evaluate    # both phases in one command
```
`--ext` is the main configuration: upstream `typetools/arodnap` v0.1.0 (`8ed3ffe`) plus `third_party/arodnap_ext/MELT_ext.diff` (JDK 11/17/21 compatibility only, see its README); the build is found in `arodnap_ext/` or in `SC_ARODNAP_EXT_HOME`. The heap is fixed at `-Xmx64g`.
The command `sc.py arodnap-paper` belongs to a reference experiment with the tool of the paper artifact that exists only on the maintainer's disk: its files (`lib/sc_paper_*.py`, `image/Dockerfile.arodnap_paper`, `third_party/arodnap_paper*/`) and work dirs are not in this repository, so the command does not work here. `src/T` is never changed: Arodnap works on a copy in `arodnap_work/T/`. `evaluate --patch FILE` applies any unified diff
(relative to the source root) to a copy of `src/T`, so the same call works for the patch of any other tool.

**Environment fixes versus tool failures.** Arodnap needs JDK 17+, and the older projects do not all build with JDK 17 as they are. Fixes that only make the project build are kept per target and are applied to the **copy** only:
`targets/T/arodnap_prepare.sh` (edits of pom files) and the key `arodnap` of `targets/T/recipe.json` (`jdk`, `args`: extra Arodnap/Maven arguments). They are listed in the table below.
A failure **inside** the tool (its analysis, its transformations, its memory use) is not repaired: `summary.json` gets `verdict: FAIL_TOOL` (exit code not 0) or `FAIL_NO_PATCH` (exit 0, empty patch) and the first lines of the log in `tool_failure`.
This failure counts as the result of that target ("the tool produced no patch"). If a patch exists, `evaluate --patch` gives the usual verdict.
The Arodnap setting is its default (`--field-transformations resources`); a run with `off` or another setting is reported as an extra result, with the setting named.

Arodnap runs have no time limit; the wall time of every run is recorded as it was (`wall_s` in `summary.json`).

Runs of 2026-12-09 (512-CPU host; wall time depends on the machine and on the Maven cache, the first run of a target also downloads dependencies):

| target | environment fixes (copy only) | Arodnap result | wall time |
|---|---|---|---|
| 7_Artemis_2 | `-proc:none` instead of the Error Prone flags, jaxb-api dependency in artemis-dto, modules `tests` and `examples` removed, `-Djavac-compiler-id=javac -Dmaven.antrun.skip=true -Dmaven.compiler.fork=true` | **FAIL_TOOL** with the default setting and with `--field-transformations off`: the code Arodnap itself transformed does not compile together (`cannot assign a value to final variable`, `connection has private access`, 11 errors in files that have nothing to do with the leak) | 5573 s (default), 5630 s (off) |
| 25_Artemis_3 | modules `tests` and `examples` removed (prepare script), `-Dmaven.compiler.source=11 -Dmaven.compiler.target=11` | **FAIL_TOOL**: whole-program inference (WPI) ran out of memory (`OutOfMemoryError`, max memory 32 GB) | 2177 s |
| 72_IoTDB_2 | spotless skipped, modules without a downloadable dependency removed (hive-connector, flink, spark, hadoop, cluster, ...) | patch for 37 files (25 of 723 reported leaks fixed), but **neither leak file is changed**; `evaluate --patch`: **FAIL_EMFILE** (growth 0.995 vs 0.997 fd/trigger, EMFILE at trigger 892 of 1326) | 34023 s (about 9.5 h) |
| 82_HBase_6 | `-Dhadoop.profile=3.0` | **not runnable** yet: the Maven build needs `sun.nio.ch` / `sun.misc`, which `--release 8` and JDK 17 do not expose; not tried with `--add-exports` | build stops after 11 to 166 s |
| 18_Hadoop_3, 24_CrateDB | not tried yet (Ant / Gradle) | | |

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

## Publishing a target (maintainers)
`.gitignore` lists only generated, downloaded and local-only paths. A new `targets/T/` shows up as untracked in `git status`; commit it only when
1. `sc.py fetch T` worked, the server boots with our settings (`prepare.sh` included) and the leak trigger works: `sc.py reset T` then `sc.py exhaust T --max-triggers 60` shows few failed triggers and a growing fd count. `sc.py baseline T` (EMFILE reached by the original jars, reproduced by the rebuilt unpatched jars) writes `results/T/reference.json` and is not needed for a target to be published; its result goes into `targets/STATUS.md`;
2. `targets/T/` holds only definition files (no binaries, no file over 200 KB, no absolute `/root/...` path, every `.sh` passes `bash -n`, every `.json` parses);
3. it is committed alone, with the issue id in the message and, when known, the two EMFILE numbers (`Add target T (issue): download, boot and leak trigger checked (20 sessions, 60 triggers); baseline control PASS, EMFILE at N (original) / M (rebuilt)`).
Keep `targets/STATUS.md` up to date (`reference.json` numbers, known problems). Downloads, extracted servers, `results/`, logs and the clone in `arodnap_ext/` are never tracked.
