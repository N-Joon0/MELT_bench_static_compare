# MELT_bench_static_compare

Test bench for static-analysis and automatic-patch tools on real file-descriptor (FD) leaks of server software. Arodnap is the first tool.
Each target is a real server in its buggy version with a leak trigger that drives it to EMFILE ("Too many open files").

**Read [targets/STATUS.md](targets/STATUS.md) first** (what is confirmed per target, known problems, suggested order) and [ARODNAP_DECISIONS.md](ARODNAP_DECISIONS.md) (which Arodnap version, what was changed, what not).

## What you need
Linux, Docker (with buildx), network access (apache.org archives, github.com, repo1.maven.org, ...) and these programs on the host: `git`, `python3` >= 3.8 (standard library only), `rsync`, `patch`, `diff`
(`apt-get install -y git python3 rsync patch diffutils`). Java and Maven are not needed on the host. Disk: about 120 GB for all targets (downloads 22, `pristine` 24, `src` 7, `work` 34, Arodnap copies 8 GB,
up to 4 GB per patched JDK). Memory: 64 GiB per Arodnap run at the same time. Run everything as root: files made by containers are owned by root.
Kernel settings to look at before running many targets at once (values of the host all reference numbers come from): `fs.inotify.max_user_instances` 128, `vm.max_map_count` 1048576 (Ubuntu 22.04 has 65530; 24_CrateDB may need 262144).

## Quick start
On a new server, one command does everything of this block and the downloads of the 61 benchmark targets, independent parts at the same time (logs in `logs/setup/`; run it again after an error, finished parts are skipped):
```
git clone https://github.com/N-Joon0/MELT_bench_static_compare.git && cd MELT_bench_static_compare
./setup.sh                        # ./setup.sh 28 33 = only these targets; --no-fetch = no target downloads
```
With `tools/jdk-emfile/jdk-emfile-L.tar.xz` and its `.sha256` copied from another machine before, it unpacks the patched JDKs instead of building them. The same by hand, once per machine:
```
git clone https://github.com/N-Joon0/MELT_bench_static_compare.git && cd MELT_bench_static_compare
python3 sc.py image               # image sc-runtime:1 (Ubuntu 22.04, JDK 11/17/21/25)
python3 sc.py arodnap-image       # tool image sc-arodnap:1
python3 sc.py jdk-emfile          # EMFILE-note JDKs 11L/17L/21L/25L -> tools/jdk-emfile/jdk/   (network; 11L took 6 min with 96 make jobs, most of it downloads)
docker run --rm -v "$PWD:$PWD" -w "$PWD" sc-arodnap:1 bash third_party/arodnap_ext/build.sh   # Arodnap v0.1.0 (pinned commit) + MELT_ext.diff -> arodnap_ext/   (network)
```
Inside a working container that uses the host's Docker, the left side of `-v` must be the path on the host. Measured on an empty Ubuntu 22.04 (2027-01-01): images 3 min each, 11L 5 min, 21L and 25L 2.5 min each
with 64 jobs, Arodnap 1 min. Keep this order: a target container made before the patched JDKs has the stock JDK.

All targets of the benchmark (61; 8 of them are on hold for Arodnap and `pipeline` leaves them out). Name the targets, because without names `pipeline` also takes targets that are not in the benchmark:
```
T=$(cat targets/BENCHMARK_61.txt)                                     # shortest target first
for t in $T; do python3 sc.py fetch $t || echo "FETCH FAILED $t"; done   # about 7.5 GB for the file targets and 5 GB for the socket targets
python3 sc.py pipeline $T --dry-run
python3 sc.py pipeline $T -j 4 --jobs-arodnap 4
```
A step that ended with an error counts as done; `--redo STEP` runs it again.
The patched JDKs (EMFILE note, required by `baseline` and `evaluate`) go to `tools/jdk-emfile/jdk/<jdk>L` (11L, 17L, 21L, 25L; not tracked, about 330 MB each).
Build them once with `python3 sc.py jdk-emfile` (after `sc.py image`): for each version it downloads the pinned Ubuntu 22.04 OpenJDK source package
(sha256-checked), applies `tools/jdk-emfile/patches/`, builds it in a container of `image/Dockerfile.jdkbuild` (boot JDK, `conf/` and certificates = the
JDKs of sc-runtime:1), deploys it and checks that a real EMFILE writes a note. Needs network and about 4 GB of disk per JDK (`tools/jdk-emfile/dl`, `src`);
an already built JDK is skipped. Instead of building, a copy made on another machine can be unpacked (`tar -C tools/jdk-emfile/jdk -cJf jdk-emfile-L.tar.xz
11L 17L 21L 25L` there, `mkdir -p tools/jdk-emfile/jdk && tar -C tools/jdk-emfile/jdk -xJf jdk-emfile-L.tar.xz` here). `SC_EMFILE_JDK_ROOT` points to another root.
Containers created before the JDK was in place have the stock JDK: `python3 sc.py rm T --yes && python3 sc.py up T`.
Per target (a target is a number, a name or a directory name; `python3 sc.py list` shows all):
```
python3 sc.py fetch 18            # container, checksummed downloads: shipped server + source of the bug version
python3 sc.py baseline 18         # reference runs -> results/18_Hadoop_3/reference.json   (minutes to hours)
python3 sc.py arodnap 18 --ext    # Arodnap on a copy of the source -> results/18_Hadoop_3/arodnap_ext_<time>/ (summary.json, out/patches/)
python3 sc.py evaluate 18 --patch results/18_Hadoop_3/arodnap_ext_<time>/out/patches/arodnap.patch
python3 sc.py stop 18
```
`arodnap 18 --ext --evaluate` does the last two steps in one command. `python3 sc.py -h` and `<command> -h` list all options; `results/INDEX.md` has one row per run.

## The pipeline
1. **fetch**: downloads the shipped server and the source of the same version into `.cache/`, `pristine/T/` (never run) and `src/T/`.
2. **baseline**: boots the server with `nofile 1024`, sends the leak trigger (with the target's sessions) until EMFILE. Run 1 uses the original jars, run 2 (control) the rebuilt, unpatched leak files swapped into the jars; both must reach EMFILE.
   Writes `results/T/reference.json` with `control_verdict` and the fixed trigger budget `budget_triggers` (1.5 x the larger EMFILE count, rounded up to 100).
   `reference.json` names the EMFILE rule it was made under (`"criterion": "real"`); `evaluate` refuses any other rule. A new baseline first copies the
   previous file to `results/T/reference_history/<time>_<criterion>.json` (files from before the field existed count as `fd`).

**What counts as EMFILE (since 2026-12-22, user decision; the same rule as MELT_bench `tuned_leak`).** Only a real EMFILE counts: a note of the patched JDK
(`tools/jdk-emfile/jdk/<jdk>L` of this repository, mounted over the image JDK when the container is created; `SC_EMFILE_JDK_ROOT` overrides the root) or a
"Too many open files" line in a server log. The EMFILE count is the number of triggers started before the first EMFILE time (earliest note `first_ns`,
else the time the log line was seen); `result.json` also has `triggers_completed_before_first_emfile` and `onset_source`. A server fd count of
`fd_limit - 3` is recorded as `fd_first_hit` but no longer ends a run. Before 2026-12-22 it did, and 23 of the reference runs then had stopped on it alone,
with no real EMFILE observed; all reference runs were redone under the new rule. `sc.py` refuses to run when the container still has the stock JDK
(older containers: `sc.py rm T --yes && sc.py up T`), and `sc_exhaust.py --criterion real` exits 4 when no measured server JVM uses the patched libjava.
3. **arodnap**: runs outside the target containers (tool container `sc-arodnap:1`), on a copy of `src/T`; result: a patch or `FAIL_TOOL` / `FAIL_NO_PATCH` (see below).
4. **evaluate**: patch -> compile the changed files -> swap the classes into the shipped jars -> boot -> send the leak trigger `budget_triggers` times.

| verdict of evaluate | meaning |
|---|---|
| `PASS` | budget sent, no EMFILE, server alive, fd growth per trigger low, few failed triggers |
| `FAIL_EMFILE` / `FAIL_STILL_LEAKING` / `FAIL_SERVER_DIED` | EMFILE reached / fd count still grows / server died |
| `COMPILE_ERROR` / `BUILD_FAILED` / `BOOT_FAILED` | javac rejected the patch or nothing to compile / the patched server did not start |
| `INCONCLUSIVE_*` | too few triggers completed or too many failed: the verdict means nothing |

`evaluate` takes any tool's patch: `--patch FILE` (unified diff relative to the source root, `python3 sc.py src-path T` prints it) or `--patched-dir DIR`. `--max-triggers N` replaces the budget.

## Running everything: `sc.py pipeline`
`python3 sc.py pipeline [T ...] -j 4 --jobs-arodnap 4` runs, for every target that has an Arodnap input and is not on hold (or the targets named):
baseline (skipped when `reference.json` already uses the current EMFILE rule) -> oracle (upstream fix) -> evaluate of the Arodnap patch, while
`sc.py arodnap T --ext` runs at the same time in its own pool (it does not use the target container). `-j` = targets whose target-side steps run at
the same time (one container per target, its steps in order); `--jobs-arodnap` = Arodnap runs at the same time (64 GiB heap each).
`--arodnap-timeout` (default 12 h; heap 64 GiB per JVM, `DEFAULT_XMX`) stops a run as `FAIL_TOOL` (timeout), `--arodnap-cpus` caps each tool container.
State per target in `results/T/pipeline.json`: a rerun skips finished steps (`--redo STEP` repeats one; a new baseline makes oracle and evaluate stale).
`--steps` limits the steps, `--require-oracle` evaluates only where the oracle passed, `--dry-run` shows the plan. Logs: `logs/pipeline/<run>/T.<step>.log`;
the summary table: `results/pipeline_<run>.md` / `.csv` (again any time: `sc.py pipeline-report`).

## Arodnap
- `--ext` = upstream typetools/arodnap v0.1.0 plus `third_party/arodnap_ext/MELT_ext.diff` (JDK 11/17/21 compatibility only). Heap `-Xmx64g`, no time limit.
- Fixes that only make a project build (JDK, pom edits) are allowed, on the **copy** only: `targets/T/arodnap_prepare.sh` and the recipe key `arodnap` (`jdk`, `args`); write them down in `targets/STATUS.md`.
- Targets whose project build cannot run (old build tools, missing repositories) use a **module build**: recipe key `arodnap.module_build`. `sc.py arodnap`
  then writes `build.sh` into the copy: `javac` of the **whole** module of each leak file (never a narrower scope) against every jar of the shipped
  distribution (`lib_dist/`, jars of `.nar` / `.war` in a subdir each) plus `fetch_jars`, compile-only jars the distribution lacks, pinned by Maven
  coordinate and sha1 and downloaded into `.cache/jars/` (no jar file is in the repository). Optional keys: `modules`, `cp_front`, `cp_back` (classpath
  order, e.g. shaded fat jars last), `nifi_owner` (NiFi class-loader order), `release` (default 11) or `source` (`-source/-target` instead of
  `--release`) with `javac_args` (e.g. `--add-exports=java.base/sun.nio.ch=ALL-UNNAMED` for code that uses JDK internals). `stub_packages` (packages
  that get an empty stub class on the classpath, for an unused on-demand import of a package with no classes; `--stub-package`), `processor_path`
  (annotation processor jars such as Lombok instead of `-proc:none`; `--processor-path`). Jars nested in a Spring Boot jar (`BOOT-INF/lib`, and
  `BOOT-INF/classes` as one jar) go to `<dist>/<jar>_BOOT-INF/`. The module of a leak file is
  its directory minus the path of its `package` declaration. A jar outside Maven Central: `"url"` instead of `"maven"` (`arodnap-input --jar-url`).
  Make and test it with `sc.py arodnap-input T [--jar G:A:V ...] [--front ...] [--back ...] --check` (lists the missing packages of a failed build); `--write`
  puts the key into `recipe.json`.
- `arodnap.hold` (a reason) marks a target Arodnap cannot be run on, e.g. sources that no javac of JDK 17+ compiles (Arodnap needs JDK 17+; JDK 17's lowest `--release` is 7): `sc.py arodnap` stops with that reason.
- A failure **inside** Arodnap (analysis, transformations, memory) is not repaired: it is the result of that target (`summary.json`: `FAIL_TOOL` or `FAIL_NO_PATCH`).
- `sc.py arodnap-paper` is a reference experiment that exists only on the maintainer's disk; ignore it.

## Layout
```
sc.py                  host CLI            lib/    runs inside the containers (sc_fetch.py, sc_build.py, sc_exhaust.py)
image/                 sc-runtime:1        third_party/arodnap_ext/   Arodnap build script + patch
tools/jdk-emfile/      build.sh + patches of the EMFILE-note JDKs (jdk/, src/, dl/ not tracked)
targets/<n>_<name>/    recipe.json, scenario.json, boot.sh, fetch.sh, triggers.json, driver/ ... (tracked)     targets/STATUS.md
.cache/ pristine/ src/ work/ logs/ results/ arodnap_ext/      created on demand, not tracked
```
Target files come from `MELT_bench/scenarios/<t>` (paths adapted to `/pristine`, `/work`, `/logs`, `/scenario`, `/sc`). `sc.py reset T` recreates `work/T` from `pristine/T`.

## Cautions
- One run per target at a time (one server per container); different targets can run in parallel, but a loaded host changes the EMFILE counts.
- Survey settings are kept: nofile 1024, no `-Xmx` unless the target's `boot.sh` sets one.
- 24_CrateDB reads the host cgroup tree; its numbers depend on the cgroup depth of your host.

## Publishing a target (maintainers)
A new `targets/T/` shows up as untracked; commit it alone when `fetch` works, the server boots with `prepare.sh`, and `sc.py reset T` + `sc.py exhaust T --max-triggers 60` shows few failed triggers and a growing fd count; the folder holds only definition files (no binary, no file over 200 KB, no `/root/...` path, every `.sh` passes `bash -n`, every `.json` parses).
Message: `Add target T (issue): download, boot and leak trigger checked (...); baseline ...`. Keep `targets/STATUS.md` up to date.
