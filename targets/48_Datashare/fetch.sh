#!/bin/bash
# Runs after sc.py fetch has placed datashare-dist-21.15.4-all.jar in base/ (ICIJ/extract#69: EmbeddedDocumentExtractor.extract opens the root file with new FileInputStream and never
# closes it). Second system: Elasticsearch 8.19.8 (linux-x86_64 tarball with its bundled JDK, sha512 of the survey) is unpacked into base/elasticsearch-8.19.8.
set -eu
B="/pristine"
[ -f "$B/datashare-dist-21.15.4-all.jar" ] || { echo "fetch.sh: jar missing in $B (run sc.py fetch 48 first)" >&2; exit 1; }
if [ -d "$B/elasticsearch-8.19.8" ]; then echo "elasticsearch already present"; else
  F="$(python3 -I "/sc/fetch_extra.py" https://artifacts.elastic.co/downloads/elasticsearch/elasticsearch-8.19.8-linux-x86_64.tar.gz sha512 1e75ba6174de88754e55d64fd29dc2f05a9c5993604fc20ce068a8dea54141a29dbaa59d252c613412f7da72b7f113fc474c83f1eb2f200b3072ade0a98f54cf)"
  tar -xzf "$F" -C "$B"
fi
echo "fetch.sh done"
