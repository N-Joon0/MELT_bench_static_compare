#!/bin/bash
# 33_AKHQ prepare (once after the health check, inside the container): topic t1 with 3 partitions and 200 messages (the survey's setup; keys added 2026-12-31).
set -eu
export JAVA_HOME=/usr/lib/jvm/java-11-openjdk-amd64 JAVA_TOOL_OPTIONS=-XX:ActiveProcessorCount=4 KAFKA_HEAP_OPTS="-Xmx256m"
K=/work/kafka_2.12-2.2.0
$K/bin/kafka-topics.sh --create --topic t1 --zookeeper localhost:2181 --partitions 3 --replication-factor 1
# keyed messages (2026-12-31, docs/S29): key k<i> fixes the partition of every message (murmur2 of the key), so the topic data page the trigger reads is the same
# in every boot and leg. Before, the keys were null and the producer started its round robin at a random partition: which messages a partition held changed per boot.
for i in $(seq 1 200); do echo "k$i:message $i"; done | $K/bin/kafka-console-producer.sh --broker-list localhost:9092 --topic t1 --property parse.key=true --property key.separator=:
