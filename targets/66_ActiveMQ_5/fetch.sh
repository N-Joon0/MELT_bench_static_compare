#!/bin/bash
# Runs after sc.py fetch has extracted apache-activemq-5.3.0 (AMQ-2440). Port of the MELT_bench fetch.sh: the one configuration change of the survey on the pristine tree: conf/activemq.xml
# gets the transport connector stomp+nio on port 61613 (off by default; the leak is in the NIO transport's SelectorWorker). Idempotent.
set -eu
D=/pristine/apache-activemq-5.3.0
[ -f "$D/conf/activemq.xml" ] || { echo "fetch.sh: $D missing" >&2; exit 1; }
if ! grep -q 'stomp+nio' "$D/conf/activemq.xml"; then
  sed -i 's#^\( *\)<transportConnector name="openwire" uri="tcp://0.0.0.0:61616"/>#&\n\1<transportConnector name="stomp+nio" uri="stomp+nio://0.0.0.0:61613"/>#' "$D/conf/activemq.xml"
fi
grep -q 'stomp+nio://0.0.0.0:61613' "$D/conf/activemq.xml"
grep -n 'transportConnector name' "$D/conf/activemq.xml"
echo "fetch.sh done"
