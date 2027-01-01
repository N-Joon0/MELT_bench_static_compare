#!/bin/bash
# 3_Drill prepare (runs once after the health check, inside the container, before any trigger): topic t1 with 5 JSON messages, Drill Kafka storage plugin enabled (the survey's setup).
set -eu
export JAVA_HOME=/usr/lib/jvm/java-11-openjdk-amd64 JAVA_TOOL_OPTIONS=-XX:ActiveProcessorCount=4 KAFKA_HEAP_OPTS="-Xmx256m"
K=/work/kafka_2.12-2.3.1
$K/bin/kafka-topics.sh --create --topic t1 --bootstrap-server 127.0.0.1:9092 --partitions 1 --replication-factor 1
for i in 1 2 3 4 5; do echo "{\"id\": $i, \"name\": \"row$i\"}"; done | $K/bin/kafka-console-producer.sh --broker-list 127.0.0.1:9092 --topic t1
curl -sf -X POST -H "Content-Type: application/json" -d '{"name":"kafka","config":{"type":"kafka","kafkaConsumerProps":{"bootstrap.servers":"127.0.0.1:9092","group.id":"drill-query-consumer-1"},"enabled":true}}' http://127.0.0.1:8047/storage/kafka.json
echo
