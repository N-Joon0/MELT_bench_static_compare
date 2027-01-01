# Arodnap in this bench: why, which version, which changes

Read this first before touching anything Arodnap related. It records decisions already made by the user. Do not re-open them without asking.
Last updated: 2026-12-24 (section 8 added).

## 1. Why Arodnap is here

- This directory compares MELT (runtime fix of file-descriptor leaks) with static-analysis plus automatic-patch tools on real FD-leak bugs of server software.
- 6 targets: 7_Artemis_2, 18_Hadoop_3, 24_CrateDB, 25_Artemis_3, 72_IoTDB_2, 82_HBase_6.
- Arodnap (paper: "Repairing Leaks in Resource Wrappers", upstream https://github.com/typetools/arodnap) is the first tool. It runs OUTSIDE the target containers in its own tool container (`sc-arodnap:1`, paper pipeline `sc-arodnap-paper:1`). Only a unified diff goes into `sc.py evaluate T --patch FILE`.
- The question the bench answers: does the patch of the tool survive our FD exhaustion scenario (EMFILE reference point times 1.5, 8 sessions, fd limit 1024)?

## 2. Which version is used (decision of the user)

**Main configuration = upstream Arodnap v0.1.0 as released (tag `8ed3ffe`) + the MELT version-compat extension.** No other option is changed.

Reason: the paper artifact (Zenodo 17211684) runs on JDK 11 only, while the MELT_bench targets run on JDK 11, 17 and 21. The artifact also passes patches that do not compile. v0.1.0 applies and compiles every patch before it emits it, so only verified patches reach our harness.

| Item | Value |
|---|---|
| Upstream repo | `https://github.com/typetools/arodnap`, tag `v0.1.0` = commit `8ed3ffe0edf45ecccfca43ba11f1d3bab255871e` (pinned in `third_party/arodnap_ext/build.sh`) |
| Copy used for runs | `arodnap_ext/` in this project: `bash third_party/arodnap_ext/build.sh` clones the pinned commit, applies `third_party/arodnap_ext/MELT_ext.diff` and builds (location override: `SC_ARODNAP_EXT_HOME`). Our own runs until 2026-12-16 used an identical build in a separate local build of the same sources (its baseline commit `d1fdf7e` = v0.1.0 unmodified) |
| Analysis JDK per target | 7=17, 18=21, 24=21, 25=17, 72=17, 82=17 (set in `targets/T/recipe.json`) |
| Checker Framework | the one bundled with v0.1.0 (4.2.3) |
| Heap | `-Xmx64g` for every JVM of the run (`JAVA_TOOL_OPTIONS`, default of `sc.py arodnap --ext` since 2026-12-15, user decision); no time limit; wall time is recorded as it is. Runs before 2026-12-15 used the JVM default heap (about 30 GiB): their result rows say so |

Reference only (not the main result): the paper artifact pipeline, `sc.py arodnap-paper`, code in `third_party/arodnap_paper/` (local only since 2026-12-16, ignored by git; provenance: `SOURCE.txt`; binaries by `fetch_binaries.py` from the artifact tar of Zenodo record 17211684). Variants: `--fix b71006e` (upstream fix of the multi-declarator field transformation bug) and field transformation switched off. 24_CrateDB is `VERSION_MISMATCH` there (needs JDK 21, artifact is JDK 11).

## 3. What we changed in the tool (MELT extension, 5 files, 72 lines)

Only version compatibility. `MELT_ext.diff` was regenerated on 2026-12-15 (no WPI-continue code in it). The diff is `third_party/arodnap_ext/MELT_ext.diff` against v0.1.0 (`8ed3ffe`); it applies cleanly.

- `Jdk.java` and 3 `CompilerUtils.java`: with env `ARODNAP_SOURCE_TARGET=1` use `-source/-target` instead of `--release`, so JDK 11/17/21 projects work. Env `ARODNAP_JAVAC_OPTIONS` adds javac options.
- `Analyzer.java` is NOT changed. The skip-inference option (`ARODNAP_WPI_CONTINUE_ON_FAILURE`, `sc.py --wpi-continue`) was removed from the code on 2026-12-15 on user instruction (decision: latest release as is, plus JDK version extension only). The one-time probe it allowed (18_Hadoop_3 PASS without inference) stays in `results/` as history only; the tree a local trial copy still exists (deleting needs the user).
- Main runs set only `ARODNAP_SOURCE_TARGET=1`.

## 4. What we did NOT do (on purpose)

- No `--field-transformations all`. No other Arodnap option changed.
- No `arodnap doctor` (user: not needed; it never runs `checker.jar`, so it would not have found the PATH defect either).
- No skip-inference option (removed from code), heap: 64 GiB is now the fixed setting (the `--xmx` flag only overrides it for a trial). Checker Framework: the release as bundled in v0.1.0 (4.2.3), not replaced. CF 4.5.0 (latest) was only a probe (a local trial copy): the same crash, nothing fixed there, so the bundled one is used (user decision 2026-12-15).
- No repair of failures INSIDE the tool. They are recorded as results.

## 5. Environment fixes that ARE allowed (harness side, documented)

A fix is allowed when the tool needs it to run at all. It must be written down.

- Per target build preparation: `targets/T/arodnap_prepare.sh`, `recipe.json`, README of the target.
- `evaluate_deps: "maven"` in recipes of 7 and 25 and `lib/sc_build.py --extra-libs-dir`: the evaluation compile used only distribution jars; this produced wrong `COMPILE_ERROR`s for the artifact patches (found and fixed 2026-12-12).
- `sc.py cmd_arodnap` passes both `JAVA_HOME` and `PATH` of the analysis JDK (found 2026-12-14): the Checker Framework launcher starts a bare `javac` from `PATH`, which was JDK 21 in the tool image. Runs of 7, 25, 72, 82 before the fix are void; reruns with tag `arodnap_ext_pathfix` replace them.

## 6. Status of results (2026-12-15)

Main configuration, all six, none passes:

| Target | Verdict | Reason |
|---|---|---|
| 7 | FAIL_TOOL | owning_field output does not compile (`JDBCJournalImpl.java:184`) |
| 18 | FAIL_TOOL | Checker Framework WPI crash (`AsSuperVisitor`, `byte[]` vs `DataChecksum`) |
| 24 | FAIL_TOOL | WPI OutOfMemoryError |
| 25 | FAIL_TOOL | default heap (30 GiB): WPI OutOfMemoryError. 64 GiB: WPI reaches its fixpoint (9 iterations, 7.2 h), then `close_injector` generates `close()` in `CuratorDistributedLock` that overrides a final method; does not compile, no patch (26193 s) |
| 72 | FAIL_EMFILE | tool finished, 37 files patched, leak file not patched, growth 0.996 vs 0.997 |
| 82 | FAIL_TOOL | Checker Framework WPI crash (`AsSuperVisitor`, `Boolean` vs `AtomicBoolean`) |

Details and evidence: `results/INDEX.md` (one row per run) and `results/FAILURE_CLASSIFICATION.md` (causes, CF issue links #5526, #6923, PR #8142, #5825).

## 7. Open points

- Result classification (proposal, user not yet confirmed): level 1 Patch Success / Patch Fail / Not Evaluable; level 2 of Patch Fail = Tool Fail (sub reason: CF crash, OOM, transformed code does not compile, unsupported input) or Cannot Fix (patch compiles, leak remains). `COMPILE_ERROR` exists only in the artifact tables, never in main results.
- 72: confirm in the warning list that the leak file was not reported (then it is a detection miss).
- Final table split: main (v0.1.0 + ext) and reference (paper artifact).

## 8. Targets Arodnap cannot be run on (first-stage blockers, 2026-12-24)

These targets stop before any Arodnap result exists: the tool cannot even get a compiled module. Each has `"arodnap": {"hold": "<reason>"}` in its
`recipe.json`; `sc.py arodnap` stops with that reason. They are not tool results (no `FAIL_TOOL`), and nothing on the harness side is left to try
with the current Arodnap version.

**Root cause shared by all of them.** Arodnap 0.1.0 runs only on JDK 17 or newer, and its checker recompiles the project with the javac of that JDK.
The lowest `--release` of JDK 17 is 7 (JDK 21 and 25: 8). Java 5/6-era code that only older javac accepts, or code that uses JDK internals removed or hidden since Java 9,
cannot be compiled there. The leak module is always compiled whole (no narrower scope).

| target | module | what was tried | why it fails |
|---|---|---|---|
| 83_HBase_7 | HBase 0.94 `src/main/java` | `--release 11`, `8`, `7` | `sun.misc.Unsafe` is not visible with `--release`; `InputSampler` fails the stricter generic inference of modern javac. (`PoolMap` vs Java 8 `Map.remove(K,V)` goes away with `--release 7`.) |
| 67_ActiveMQ_6 | ActiveMQ 5.3 `activemq-core` | `--release 11`, `7`, + derby 10.1.3.1, xalan 2.6.0 | javac 7+ language rules: private member access through a type variable (`Usage`), erasure clashes of `MapContainer` with `Map`. |
| 60_Hadoop_12 | Hadoop 2.x `hadoop-common` | `--release 11`, `8`, `7`; `-source 11` + `--add-exports`; + ant 1.8.1 | Uses `sun.misc.Cleaner` and `sun.nio.ch.DirectBuffer.cleaner()` (removed in Java 9), `sun.net.dns`, `sun.net.util`: `--release` hides `sun.*`, and `Cleaner` no longer exists for `--add-exports`. |
| 63_Derby | Derby 10.8 `java/drda` | leak module + `java/engine` + `java/shared`, `tools/java/*.jar`, `--release 8` | Engine classes implement `java.sql` at the JDBC level Derby builds them against (JDBC 3 stubs, old JDKs); javac of JDK 17+ sees JDBC 4.1+ (`getObject(String,Class)`, `getParentLogger()`, `setNClob`...) and `--release` does not let the classpath replace `java.sql`. (osgi, xalan, generated `derbyPreBuild` would be solvable; this is not.) |
| 68_Derby_2 | Derby 10.4 `java/engine` | same as 63 | same as 63 |
| 69_Derby_3 | Derby 10.2 `java/engine` | same as 63 | same as 63 |
| 21_Metacat | Metacat 2.13 `src` | default module build; `--release 8` | One error, `util/SystemUtil.java` imports `com.sun.net.ssl.HttpsURLConnection` (removed in Java 9); `--release 8` hides `com.sun.*` as well. (Not yet a recipe hold: no `arodnap` key.) |
| 74_Hive | Hive 3.1.2 `llap-server/src/java` | default module build; `--release 8` + Guava 19 first | `sun.misc.Cleaner` (removed in Java 9) in `SimpleAllocator`; `--release 8` also hides `com.sun.jdi`. Guava `Stopwatch.createUnstarted()` is only a class-path order issue. (No `arodnap` key.) |

**Related, but not holds:**
- 34_SirixDB: the module compiles (JDK 25, `--release 25`, tool image has JDK 25 since 2026-12-24), so Arodnap runs; it fails at once in WPI iteration 1
  (`FAIL_TOOL`): the JavaParser inside the Checker Framework's ajava inference rejects Java 22 syntax (`'_' is a reserved keyword`). Running the plain
  Resource Leak Checker there also ends with internal errors on `MethodHandle.invokeExact` (signature-polymorphic call seen as varargs). A tool result, not a hold.
- 13_ActiveMQ, 15_Flume, 20_Flume_2: the default module build compiles (44 / 288 / 289 sources); recipe keys added 2026-12-24. (15's dangling
  `webapps` symlink only broke the earlier project-build run.)
- 12_Cassandra: the distribution lacks the optional Hadoop / Pig / JNA jars (versions pinned from its `build.xml`), and
  `cql3/statements/SchemaAlteringStatement.java` has an unused `import org.apache.cassandra.db.migration.*;` of a package that has no classes left
  in 1.1.4 (only the generated subpackage `avro`): javac 9+ rejects that, the javac of the original build did not. `module_build.stub_packages`
  puts an empty package-private interface of that package on the classpath (class file written by sc.py, never compiled, so Arodnap does not see
  it); the 547 sources compile unchanged.
- 50_Defold: the distribution is a Spring Boot jar (dependency jars in `BOOT-INF/lib`, generated `Version` class in `BOOT-INF/classes`, Java 25
  class files); sc.py now unpacks both, JDK 25 `--release 25`. One class (`DefoldSdkServiceConfiguration`, not the leak file) uses Lombok, so the
  build runs the Lombok processor (`module_build.processor_path`) and compiles. Arodnap then stops at once: "The build uses Lombok ... Lombok
  projects are not supported yet" (`FAIL_TOOL`, a tool limitation; recorded as the result). Delombok of that file would be the only way around
  it, and it changes the analysed source: not done.

- 33_AKHQ (input made 2027-01-01, Arodnap not run yet): most classes use Lombok, so the same `FAIL_TOOL` as for 50_Defold is expected. The module compiles with the Lombok processor
  (`module_build.processor_path`). `fetch.sh` replaces two source files by their delombok output for the compile swap of the baseline, so the analysed source differs from upstream in these two files.

**Input side of the 18 socket targets (2027-01-01):** all use `arodnap.module_build`, and each compile test gave BUILD_OK. No source file was changed for it. 1_HBase needs `-sourcepath hbase-server/src/main/java`:
the Hadoop distribution holds `*-sources.jar` files, and javac would compile classes out of them. 46_Jenkins_2 analyses `mcp-core` of the MCP Java SDK, where the leak is, not the Jenkins plugin.

**Input side, for the targets that do run** (see README, section Arodnap): targets whose project build cannot run use `arodnap.module_build`
(26 targets on 2026-12-24); 8 targets use their project build (`arodnap.args` / `arodnap_prepare.sh`). Jars the distribution lacks are pinned by Maven
coordinate and sha1 (`fetch_jars`), never stored in the repository. `sc.py arodnap-input T --check` makes and tests the key.

