#!/usr/bin/env python3
# Writes N zip files root0000.zip .. root<N-1>.zip with 3 small text entries each into the directory given as argument (the corpus Datashare indexes before the run; each zip is one root document,
# its entries are the embedded documents whose extraction re-reads the root file). Usage: make_corpus.py <dir> <N>
import os, sys, zipfile
d, n = sys.argv[1], int(sys.argv[2])
os.makedirs(d, exist_ok=True)
for i in range(n):
    p = os.path.join(d, "root%04d.zip" % i)
    if os.path.exists(p):
        continue
    with zipfile.ZipFile(p, "w", zipfile.ZIP_DEFLATED) as z:
        for j in range(3):
            z.writestr("doc%04d_%d.txt" % (i, j), ("melt benchmark document %d part %d. " % (i, j)) * 20 + "unique-token-%d-%d\n" % (i, j))
