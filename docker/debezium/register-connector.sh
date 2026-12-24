#!/usr/bin/env bash
# PUT creates the connector or updates it, so this script can run on every start.
set -euo pipefail
curl -fsS -o /dev/null -X PUT -H 'Content-Type: application/json' \
  --data-binary @/init/outbox-connector.json \
  http://connect:8083/connectors/vinbnb-outbox/config
for _ in $(seq 1 30); do
  status=$(curl -fsS http://connect:8083/connectors/vinbnb-outbox/status || true)
  if [ "$(grep -o '"state":"RUNNING"' <<<"$status" | wc -l)" -ge 2 ]; then
    echo "vinbnb-outbox is running"; exit 0
  fi
  sleep 2
done
echo "vinbnb-outbox did not start: $status" >&2
exit 1
