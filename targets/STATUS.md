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
| 2_Artemis | 20 | PASS; EMFILE at 894 / 900 | 1400 | 2026-12-17 |  |
| 6_Jena | 20 | PASS; EMFILE at 21 / 21 | 100 | 2026-12-17 | EMFILE after only 21 triggers; budget_triggers is 100. |
| 7_Artemis_2 | 1 | PASS; EMFILE at 766 / 766 | 1200 | 2026-12-21 | Settings aligned with MELT_bench 2026-12-21: the broker keeps the shipped heap of etc/artemis.profile (-Xms512M -Xmx1024M in 1.4.0; before, -Xms/-Xmx were removed). Same EMFILE count as before (2026-12-07: 766 / 766). |
| 8_NiFi | 20 | PASS; EMFILE at 734 / 854 | 1300 | 2026-12-17 | EMFILE counts of the two reference runs differ by up to 40 % between runs (586/410 and 445/345 seen). Control was not valid before 2026-12-17: the classes are in a .nar, which sc_build.py did not open, so the rebuilt classes went into an unused jar. Fixed (sc_build.py reads .nar); the rerun swaps into nifi-standard-nar!/nifi-standard-processors and the class in work/nar/ is the rebuilt one. |
| 11_Wookie | 20 | PASS; EMFILE at 1175 / 1174 | 1800 | 2026-12-16 | Every leak trigger answers HTTP 500 (same in MELT_bench, the leak happens before the error). fd growth in a 60-trigger check was 6.8/trigger, MELT_bench noted 0.57. |
| 12_Cassandra | 20 | PASS; EMFILE at 241 / 240 | 400 | 2026-12-17 |  |
| 13_ActiveMQ | 20 | not run | - | - | MELT_bench needed 18820 triggers to EMFILE (max_triggers 57000); the run is long. Needs SYS_PTRACE (scenario.json docker.cap_add), see 60_Hadoop_12: before commit 0809098 the slave never kept a lock fd. |
| 14_Solr | 20 | PASS; EMFILE at 742 / 728 | 1200 | 2026-12-17 |  |
| 16_ActiveMQ_2 | 20 | PASS; EMFILE at 1786 / 1498 | 2700 | 2026-12-17 | gc_reclaim possible: the fd curve drops at GCs, so the EMFILE count varies a lot between runs (920/1272 before, 1786/1498 on 2026-12-17). |
| 18_Hadoop_3 | 8 | PASS; EMFILE at 768 / 846 | 1300 | 2026-12-21 | Settings aligned with MELT_bench 2026-12-21: no -XX:ActiveProcessorCount (it boots without it). Before (with ActiveProcessorCount=4, 2026-12-07): 630 / 565, budget 1000. |
| 19_ActiveMQ_3 | 20 | not run | - | - | MELT_bench needed 19060 triggers to EMFILE (max_triggers 58000); the leak file is in activeio-core, source is the activeio tag. |
| 20_Flume_2 | 20 | not run | - | - | MELT_bench needed 28644 triggers to EMFILE (max_triggers 86000); the run is long. |
| 21_Metacat | 20 | PASS; EMFILE at 653 / 658 | 1000 | 2026-12-17 | boot.sh configures Metacat again after every `reset` and recreates its database; the shipped metacat.war contains six corrupted jars (skipped on the compile classpath). The server runs from the exploded webapp (`swap_dirs`). |
| 22_Jenkins | 20 | PASS; EMFILE at 861 / 843 | 1300 | 2026-12-17 | The server runs from jenkins.war (a single file). The war is signed: the swap drops META-INF signature files. |
| 24_CrateDB | 1 | PASS; EMFILE at 215 / 215 | 400 | 2026-12-07 |  |
| 25_Artemis_3 | 8 | PASS; EMFILE at 745 / 745 | 1200 | 2026-12-21 | Settings aligned with MELT_bench 2026-12-21: the broker keeps the shipped heap of etc/artemis.profile (-Xms512M -Xmx2G; before, -Xms/-Xmx were removed). Same EMFILE count as before (2026-12-07: 745 / 745). |
| 27_IoTDB | 20 | PASS; EMFILE at 1137 / 1138 | 1800 | 2026-12-17 | Long run: the original run needed about 2.9 h and 1136 triggers on 2026-12-16. A run takes about 3.1 h. |
| 38_HBase_2 | 20 | PASS; EMFILE at 10105 / 12403 | 18700 | 2026-12-17 | Needs the Maven compile classpath for the rebuilt control (recipe `evaluate_deps: maven`, `-Dhadoop.profile=3.0`); this step had not been confirmed when this file was written. Rebuilt control with the Maven compile classpath works (2026-12-17). fd growth about 0.03/trigger: a run takes about 25 min. |
| 45_Hadoop_7 | 20 | not run (after the boot.sh change) | - | - | boot.sh switches the DataNode DirectoryScanner off (2026-12-21, from MELT_bench): the scanner marks the block with the deliberately missing meta file corrupt at a random time, after which the leak path is not reached. The old reference runs (FAIL; EMFILE at 11399 / 5307, 2026-12-16) were made without this setting and are void. |
| 48_Datashare | 20 | not run | - | - | The indexer sometimes drops a child document (2398 of 2400). boot.sh indexes again up to 3 times. MELT_bench needed about 3.1 million triggers (max_triggers 9445000): the baseline can take a day. |
| 49_MapFish | 20 | PASS; EMFILE at 2384 / 2360 | 3600 | 2026-12-17 | JSON POST trigger (`content_type` header). |
| 50_Defold | 20 | PASS; EMFILE at 4140 / 4181 | 6300 | 2026-12-17 | Needs JDK 25 (in the image); the server runs from extender-2.12.1.jar (single file, swap into BOOT-INF/classes). |
| 56_Cassandra_2 | 20 | not run | - | - | The original run needed 18001 triggers and 15.5 h (2026-12-16); the control run did not start because `docker restart` of the container failed. No reference yet. 60-trigger check (2026-12-17): 33 % failed (`node2 did not come back up`); every trigger flaps the gossip of the same node2 and counts the same log lines. One trigger alone takes 35 s to 2.8 min; 2 keystore/truststore fds leak per reconnect. Scenario not changed (held back). |
| 60_Hadoop_12 | 20 | PASS; EMFILE at 1836 / 1413 | 2800 | 2026-12-17 | Needs SYS_PTRACE (scenario.json docker.cap_add): sc.py ignored the key before commit 0809098, strace could not attach and nothing leaked. A container made before that commit must be removed (`sc.py rm 60 --yes`). gc_reclaim possible (sawtooth fd curve). A run takes about 1.5 h. |
| 63_Derby | 20 | PASS; EMFILE at 1139 / 1494 | 2300 | 2026-12-17 | leak_files path adjusted to the source root (db-derby-10.8.1.2-src/); compile-and-swap not tried yet. Compile-and-swap works (derbynet.jar). gc_reclaim possible: EMFILE counts vary. |
| 64_BookKeeper | 20 | not run | - | - | 60-trigger check (2026-12-17): EMFILE before the first trigger completed (20 sessions x 100 ledgers per trigger open about 2000 fds in the first wave), so a baseline gives no usable trigger count. Scenario not changed (held back). |
| 65_ServiceMix | 20 | PASS; EMFILE at 228 / 203 | 400 | 2026-12-17 | leak_files path adjusted to the source root (src/); compile-and-swap not tried yet. Compile-and-swap works (servicemix-core). |
| 68_Derby_2 | 20 | PASS; EMFILE at 154 / 166 | 300 | 2026-12-21 | Added 2026-12-21 in place of 10_Zeppelin. Leak trigger: one client session calls Clob.setString 20 times (MELT_bench baseline s20: EMFILE at 177 to 199 triggers started). The Cleaner closes leaked fds at GC, so the EMFILE count varies a lot (a first original run reached EMFILE only at 998). The compile needs recipe `evaluate_sourcepath` (Derby source dirs): LOBStreamControl uses the constants-only interface SQLState, which the shipped derby.jar does not contain. |
| 69_Derby_3 | 20 | PASS; EMFILE at 1607 / 1601 | 2500 | 2026-12-17 |  |
| 70_Geode_2 | 20 | PASS; EMFILE at 223 / 223 | 400 | 2026-12-21 | Trigger changed 2026-12-21 (also in MELT_bench 5c12f57): Geode runs one log export at a time (`Cannot open more than one file at once` from ExportLogsCacheWriter.startFile), so the gfsh session now holds flock /work/tmp/export_logs.lock and the 20 sessions queue on it; before, 70 to 88 % of the triggers failed. 60-trigger check: 0 failed, 240 directory fds of /work/data/s1 (4 per export). A baseline run takes about 7 min; the 20 failed triggers of each run are the ones in flight at EMFILE. |
| 72_IoTDB_2 | 8 | PASS; EMFILE at 885 / 886 | 1400 | 2026-12-21 | Settings aligned with MELT_bench 2026-12-21: no -XX:ActiveProcessorCount (it boots without it). Before (with ActiveProcessorCount=4, 2026-12-07): 884 / 888. |
| 73_NiFi_3 | 20 | PASS; EMFILE at 778 / 764 | 1200 | 2026-12-17 | Leak file is in a .nar (needs the .nar support of sc_build.py, 2026-12-17; before, the rebuilt control failed with compile errors: BouncyCastle jars of the .nar missing). |
| 74_Hive | 20 | PASS; EMFILE at 498 / 502 | 800 | 2026-12-15 | 60-trigger check (2026-12-17): 70 % failed (`submitWork REJECTED`; LLAP has 8 executors, the trigger runs 20 sessions). Scenario not changed (held back). |
| 75_Storm | 20 | not run | - | - | Every trigger answers HTTP 500 (same in MELT_bench). MELT_bench needed about 20 million triggers (max_triggers 62801000): the baseline can take a day. |
| 80_Artemis_4 | 20 | PASS; EMFILE at 422 / 342 | 700 | 2026-12-15 |  |
| 81_Phoenix | 20 | PASS; EMFILE at 167 / 167 | 300 | 2026-12-17 |  |
| 82_HBase_6 | 8 | PASS; EMFILE at 307 / 313 | 500 | 2026-12-07 |  |
| 83_HBase_7 | 20 | not run | - | - | About 95 % of the triggers fail (Exit1), also in MELT_bench; MELT_bench needed about 179000 triggers. 60-trigger check (2026-12-17): 97 % failed; every trigger disables / corrupts / enables / restores the same table t1 without a lock, so concurrent triggers undo each other. Scenario not changed (held back). |
| 86_Ozone | 20 | PASS; EMFILE at 180 / 182 | 300 | 2026-12-17 |  |

## Check of 2026-12-17 (fetch, 60-trigger check, baseline)
All 33 new targets fetched and booted; every target ran the 60-trigger check (`reset` + `exhaust --max-triggers 60`, fd types of the server read from `/proc/<pid>/fd`); 21 ran `baseline` with the unchanged scenarios (all control PASS, numbers in the table).
Harness fixes found on the way:
- `sc.py` ignored `docker.cap_add` of `scenario.json` (13_ActiveMQ, 60_Hadoop_12 need SYS_PTRACE for strace): fixed in commit 0809098. Triggers and server looked fine but nothing leaked. Remove containers created before (`sc.py rm T --yes`): capabilities are set only when a container is created.
- `lib/sc_build.py` did not open NiFi `.nar` archives: 73_NiFi_3 failed to compile, 8_NiFi put the rebuilt classes into an unused jar and still reported `swapped`. Now `.nar` files are unpacked, swapped into and written again, and a compiled class that no jar of the distribution holds stops the build (`class_not_in_dist`) instead of being added as a new class (commit 1ddb502). 8_NiFi and 73_NiFi_3 were run again after it; the class in the unpacked work/nar/ jar is the rebuilt one.

Failed-trigger rate of the 60-trigger check (evaluate needs at most 5 % failed triggers for PASS, otherwise INCONCLUSIVE): 70_Geode_2 88 % (Exit1; 0 % with the flock trigger of 2026-12-21), 83_HBase_7 97 % (Exit1), 74_Hive 70 % (`submitWork REJECTED`), 56_Cassandra_2 33 % (`node2 did not come back up`), 80_Artemis_4 95 % (by design, `emfile_only_verdict`). 64_BookKeeper reaches EMFILE before the first trigger completes. Scenario changes for these are held back (the scenarios may still change upstream); the observations are in the rows of the table.
Not run yet (long): 13, 19, 20, 45, 48, 56, 75, 83. 48_Datashare: `prepare.sh` writes only about 660 id pairs and each trigger uses one, while the 60-trigger check grew 2.5 fd/trigger: check whether EMFILE comes before the pairs run out.
19_ActiveMQ_3 and 20_Flume_2 grow about 0.05 fd/trigger, not the "1 fd per trigger" of their triggers.json comments; this matches the MELT_bench trigger counts (one trigger is one 10 s wait or one rotation, 20 sessions).

## Arodnap results of the first six targets
They exist only on the maintainer's disk (`results/`, not in git): several Arodnap builds and settings were tried while the setup was made, so they are not a reference result. Run `python3 sc.py arodnap T --ext` yourself and record what you get.
Seen on the maintainer's disk: most runs ended in `FAIL_TOOL` (whole-program inference or compilation of the captured sources inside Arodnap), a few ran out of memory at the default heap (the harness now fixes `-Xmx64g`), and 72_IoTDB_2 produced a patch that did not stop EMFILE.

## Removed targets
- 10_Zeppelin (removed 2026-12-21, as in MELT_bench): its EMFILE (2418 / 2381 above in older versions of this file) came from orphan Spark interpreter processes left by the old trigger (20 sessions restarting one shared interpreter setting), not from the target leak. With a race-free trigger the leak is freed by GC and does not reach EMFILE at 20 sessions.
