# Arodnap v0.1.0 + MELT version extension

Main configuration of the Arodnap runs (`sc.py arodnap --ext`): upstream `typetools/arodnap` tag `v0.1.0` (commit `8ed3ffe0edf45ecccfca43ba11f1d3bab255871e`), unmodified except for `MELT_ext.diff` (72 added, 9 removed lines in 5 files).
The diff only lets the tool run on projects of JDK 11 / 17 / 21: with `ARODNAP_SOURCE_TARGET=1` the compiler options are `-source/-target` instead of `--release`, and `ARODNAP_JAVAC_OPTIONS` adds javac options. It changes no analysis or transformation.

```
bash third_party/arodnap_ext/build.sh     # clones the pinned commit into <project>/arodnap_ext, applies MELT_ext.diff, builds with Maven (needs network, JDK 21)
```
The result is `arodnap_ext/arodnap-distribution/target/arodnap-0.1.0-bin/arodnap-0.1.0` (`bin/arodnap`). `ARODNAP_EXT_DIR` and `ARODNAP_REPO` change the clone location and the upstream URL.
