#!/usr/bin/env bash
# Creates the topics once. Same key (booking or payment id) = same partition = same order.
set -euo pipefail
create() { /opt/kafka/bin/kafka-topics.sh --bootstrap-server kafka:9092 --create --if-not-exists --replication-factor 1 "$@"; }
create --topic vinbnb.booking.events --partitions 3
create --topic vinbnb.payment.events --partitions 3
create --topic vinbnb.events.dlq --partitions 1
create --topic vinbnb.schema-history --partitions 1 --config retention.ms=-1
create --topic vinbnb.connect.configs --partitions 1 --config cleanup.policy=compact
create --topic vinbnb.connect.offsets --partitions 3 --config cleanup.policy=compact
create --topic vinbnb.connect.status --partitions 3 --config cleanup.policy=compact
