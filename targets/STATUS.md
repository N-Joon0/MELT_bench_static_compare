# Target status

Reference numbers of the maintainer's host (512 CPUs, other experiments running at the same time, so the EMFILE counts vary from run to run).
`EMFILE at a / b` = leak triggers until EMFILE of the original / of the rebuilt unpatched build. `budget_triggers` is the fixed budget `evaluate` sends (1.5 x the larger count, rounded up to 100).
Your own `baseline` writes `results/<target>/reference.json`; compare it with this table. `FAIL` or `not run` here means: not confirmed yet, not that the target is wrong.

**What the maintainer confirmed (and nothing more):** for every target below the download works, the server boots with our settings (`prepare.sh` included), and the leak trigger runs with the target's sessions (60 triggers, few failures, growing fd count).
**Everything after that is yours:** `baseline` -> `arodnap` -> `evaluate`, including the errors you meet on the way (build, swap, boot after a swap, Maven dependencies, tool failures). Fix harness or definition problems and write them down; a failure INSIDE the tool is a result, not an error (see `ARODNAP_DECISIONS.md`).
The numbers in the table are what the maintainer's host happened to produce while the checks were made; use them to see whether your own run is in the same range, not as a target to hit. `FAIL`, `not run` or a note means: not confirmed yet, not that the target is wrong.
Arodnap build preparation (`arodnap_prepare.sh`, recipe key `arodnap`) exists only for the first six targets (7, 18, 24, 25, 72, 82); for the others you create it, applied to the copy only and listed in the Arodnap table of the README.
Suggested order: start with targets whose baseline is short (6, 12, 14, 74, 8, 11, 16, 22, 21, 49, 50, 2 ...), leave the very long ones (48, 56, 75, 83, 27, 13, 19, 20, 38, 45) for the end.

| target | sessions | baseline control (our host) | budget_triggers | date | notes |
|---|---|---|---|---|---|
| 2_Artemis | 20 | PASS; EMFILE at 890 / 897 | 1400 | 2026-12-15 |  |
| 6_Jena | 20 | PASS; EMFILE at 21 / 21 | 100 | 2026-12-15 | EMFILE after only 21 triggers; budget_triggers is 100. |
| 7_Artemis_2 | 1 | PASS; EMFILE at 766 / 766 | 1200 | 2026-12-07 |  |
| 8_NiFi | 20 | PASS; EMFILE at 445 / 345 | 700 | 2026-12-16 | EMFILE counts of the two reference runs differ by up to 40 % between runs (586/410 and 445/345 seen). |
| 11_Wookie | 20 | PASS; EMFILE at 1175 / 1174 | 1800 | 2026-12-16 | Every leak trigger answers HTTP 500 (same in MELT_bench, the leak happens before the error). fd growth in a 60-trigger check was 6.8/trigger, MELT_bench noted 0.57. |
| 12_Cassandra | 20 | PASS; EMFILE at 241 / 240 | 400 | 2026-12-15 |  |
| 13_ActiveMQ | 20 | not run | - | - | MELT_bench needed 18820 triggers to EMFILE (max_triggers 57000); the run is long. |
| 14_Solr | 20 | PASS; EMFILE at 742 / 754 | 1200 | 2026-12-15 |  |
| 16_ActiveMQ_2 | 20 | PASS; EMFILE at 920 / 1272 | 2000 | 2026-12-17 |  |
| 18_Hadoop_3 | 8 | PASS; EMFILE at 630 / 565 | 1000 | 2026-12-07 |  |
| 19_ActiveMQ_3 | 20 | not run | - | - | MELT_bench needed 19060 triggers to EMFILE (max_triggers 58000); the leak file is in activeio-core, source is the activeio tag. |
| 20_Flume_2 | 20 | not run | - | - | MELT_bench needed 28644 triggers to EMFILE (max_triggers 86000); the run is long. |
| 21_Metacat | 20 | PASS; EMFILE at 651 / 708 | 1100 | 2026-12-17 | boot.sh configures Metacat again after every `reset` and recreates its database; the shipped metacat.war contains six corrupted jars (skipped on the compile classpath). The server runs from the exploded webapp (`swap_dirs`). |
| 22_Jenkins | 20 | PASS; EMFILE at 844 / 844 | 1300 | 2026-12-17 | The server runs from jenkins.war (a single file). The war is signed: the swap drops META-INF signature files. |
| 24_CrateDB | 1 | PASS; EMFILE at 215 / 215 | 400 | 2026-12-07 |  |
| 25_Artemis_3 | 8 | PASS; EMFILE at 745 / 745 | 1200 | 2026-12-07 |  |
| 27_IoTDB | 20 | not run | - | - | Long run: the original run needed about 2.9 h and 1136 triggers on 2026-12-16. |
| 38_HBase_2 | 20 | FAIL; EMFILE at 7754 / None | - | 2026-12-16 | Needs the Maven compile classpath for the rebuilt control (recipe `evaluate_deps: maven`, `-Dhadoop.profile=3.0`); this step had not been confirmed when this file was written. |
| 45_Hadoop_7 | 20 | not run (after the boot.sh change) | - | - | boot.sh switches the DataNode DirectoryScanner off (2026-12-21, from MELT_bench): the scanner marks the block with the deliberately missing meta file corrupt at a random time, after which the leak path is not reached. The old reference runs (FAIL; EMFILE at 11399 / 5307, 2026-12-16) were made without this setting and are void. |
| 48_Datashare | 20 | not run | - | - | The indexer sometimes drops a child document (2398 of 2400). boot.sh indexes again up to 3 times. MELT_bench needed about 3.1 million triggers (max_triggers 9445000): the baseline can take a day. |
| 49_MapFish | 20 | PASS; EMFILE at 2868 / 3245 | 4900 | 2026-12-17 | JSON POST trigger (`content_type` header). |
| 50_Defold | 20 | PASS; EMFILE at 4321 / 4301 | 6500 | 2026-12-17 | Needs JDK 25 (in the image); the server runs from extender-2.12.1.jar (single file, swap into BOOT-INF/classes). |
| 56_Cassandra_2 | 20 | not run | - | - | The original run needed 18001 triggers and 15.5 h (2026-12-16); the control run did not start because `docker restart` of the container failed. No reference yet. |
| 60_Hadoop_12 | 20 | not run | - | - |  |
| 63_Derby | 20 | not run | - | - | leak_files path adjusted to the source root (db-derby-10.8.1.2-src/); compile-and-swap not tried yet. |
| 64_BookKeeper | 20 | not run | - | - |  |
| 65_ServiceMix | 20 | not run | - | - | leak_files path adjusted to the source root (src/); compile-and-swap not tried yet. |
| 68_Derby_2 | 20 | FAIL; EMFILE at 998 / None | - | 2026-12-21 | Added 2026-12-21 in place of 10_Zeppelin. Leak trigger: one client session calls Clob.setString 20 times (MELT_bench baseline s20: EMFILE at 177 to 199 triggers started). The rebuilt control does not compile: LOBStreamControl uses org.apache.derby.iapi.reference.SQLState, a constants-only interface that the shipped derby.jar does not contain (Derby inlines the constants); the evaluate compile needs the Derby source tree on the source path (63 and 69 likely have the same problem). |
| 69_Derby_3 | 20 | not run | - | - |  |
| 70_Geode_2 | 20 | not run | - | - | About 70 % of the 60 test triggers fail (Exit1); the same happens in MELT_bench. |
| 72_IoTDB_2 | 8 | PASS; EMFILE at 884 / 888 | 1400 | 2026-12-07 |  |
| 73_NiFi_3 | 20 | not run | - | - |  |
| 74_Hive | 20 | PASS; EMFILE at 498 / 502 | 800 | 2026-12-15 |  |
| 75_Storm | 20 | not run | - | - | Every trigger answers HTTP 500 (same in MELT_bench). MELT_bench needed about 20 million triggers (max_triggers 62801000): the baseline can take a day. |
| 80_Artemis_4 | 20 | PASS; EMFILE at 422 / 342 | 700 | 2026-12-15 |  |
| 81_Phoenix | 20 | not run | - | - |  |
| 82_HBase_6 | 8 | PASS; EMFILE at 307 / 313 | 500 | 2026-12-07 |  |
| 83_HBase_7 | 20 | not run | - | - | About 95 % of the triggers fail (Exit1), also in MELT_bench; MELT_bench needed about 179000 triggers. |
| 86_Ozone | 20 | not run | - | - |  |

## Arodnap results of the first six targets
They exist only on the maintainer's disk (`results/`, not in git): several Arodnap builds and settings were tried while the setup was made, so they are not a reference result. Run `python3 sc.py arodnap T --ext` yourself and record what you get.
Seen on the maintainer's disk: most runs ended in `FAIL_TOOL` (whole-program inference or compilation of the captured sources inside Arodnap), a few ran out of memory at the default heap (the harness now fixes `-Xmx64g`), and 72_IoTDB_2 produced a patch that did not stop EMFILE.

## Removed targets
- 10_Zeppelin (removed 2026-12-21, as in MELT_bench): its EMFILE (2418 / 2381 above in older versions of this file) came from orphan Spark interpreter processes left by the old trigger (20 sessions restarting one shared interpreter setting), not from the target leak. With a race-free trigger the leak is freed by GC and does not reach EMFILE at 20 sessions.
