#!/bin/bash
# One trigger of 80_Artemis_4: 20 durable large messages (200000 bytes, above min-large-message-size 102400) to queue q1, then a broker restart (journal load opens the large-message file of every
# stored message: 20 more fds per trigger in the new JVM, all held). Exit 0 when the broker is live again.
set -u
export JAVA_HOME=/usr/lib/jvm/java-11-openjdk-amd64
export JAVA_TOOL_OPTIONS="-XX:+IgnoreUnrecognizedVMOptions -XX:ActiveProcessorCount=2"
/work/run/broker/bin/artemis producer --user a --password a --destination queue://q1 --message-count 20 --message-size 200000 --url tcp://127.0.0.1:61616 > /dev/null 2>&1 || { echo "producer failed" >&2; exit 2; }
exec bash /scenario/driver/restart.sh
