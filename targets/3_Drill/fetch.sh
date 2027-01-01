#!/bin/bash
# Runs after sc.py fetch has extracted apache-drill-1.16.0 (DRILL-7290). Port of the MELT_bench fetch.sh. Second system of the survey: Kafka 2.3.1 (broker + the ZooKeeper bundled in its
# distribution; Drill's default distributed mode needs a ZooKeeper), checksummed download extracted next to Drill into /pristine/kafka_2.12-2.3.1.
set -eu
P=/pristine
if [ -d "$P/kafka_2.12-2.3.1/bin" ]; then echo "kafka present"; else
  F="$(python3 -I /sc/fetch_extra.py https://archive.apache.org/dist/kafka/2.3.1/kafka_2.12-2.3.1.tgz sha512 b9fd57de7d9691c89cf668901e5e29728f10249667611a0603c322c8823ec2d5568b51eb1a570d4d9119cd4e44e84b590cab99b33a0355ebac37811a7d453608)"
  tar -xzf "$F" -C "$P"
fi
test -x "$P/kafka_2.12-2.3.1/bin/kafka-server-start.sh"
echo "fetch.sh done"
