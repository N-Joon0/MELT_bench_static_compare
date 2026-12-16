# Arodnap in this bench: why, which version, which changes

Read this first before touching anything Arodnap related. It records decisions already made by the user. Do not re-open them without asking.
Last updated: 2026-12-15.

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
