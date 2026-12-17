#!/usr/bin/env bash
# The load of the screenshots (README.md). Usage: MODE=DRY_RUN|ENFORCE screenshot_load.sh
cd "$(dirname "$0")" || exit; source ./common.sh; require_gateway
MAX_CONNECTIONS=60 CONNECTION_RATE=10 CONNECTION_RATE_PER_IP=20 REQUEST_RATE=6000 REQUEST_RATE_PER_CONNECTION=2500 \
  ADVISORY_THROTTLE=true MAX_THROTTLED=50 THROTTLE_MS=5000 docker compose up -d --force-recreate gateway >/dev/null 2>&1 \
  || { echo "the Gateway did not start"; exit 1; }
sleep $GATEWAY_START_S
admin_api -w "interceptor delete %{http_code}\n" -X DELETE http://gateway:8888/gateway/v2/interceptor/produce-rate
print_mode
# The whole load runs in the client container from one command, so a slow Docker API cannot stop or delay part of it.
LOAD=$(cat <<'EOF'
rm -rf /tmp/shot; mkdir -p /tmp/shot; cd /tmp/shot
producer(){
  /opt/kafka/bin/kafka-producer-perf-test.sh --topic load --num-records 100000000 --record-size 200 --throughput -1 \
    --producer-props bootstrap.servers=gateway:6969 linger.ms=0 batch.size=1024 acks=1 > perf-$1.log 2>&1 &
  echo "$(date +%s) producer $1" >> load.log
}
echo "T0=$(date +%s)" > load.log
producer 1; sleep 60; producer 2; sleep 60; producer 3; sleep 60; producer 4; sleep 30; producer 5; sleep 30
for i in $(seq 1 100); do (exec 3<>/dev/tcp/gateway/6969; sleep 150) & done
echo "$(date +%s) storm 100 connections" >> load.log
wait
EOF
)
docker compose exec -T -d client bash -c "$LOAD" || { echo "the load did not start"; exit 1; }
in_client(){ for _ in 1 2 3; do docker compose exec -T client cat "$1" > "$2" 2>/dev/null && return; sleep 2; done; }
for _ in $(seq 1 60); do sleep 10; in_client /tmp/shot/load.log "out/load-$MODE.log"; grep -q storm "out/load-$MODE.log" && break; done
cat "out/load-$MODE.log"
for i in 1 2 3 4 5; do in_client "/tmp/shot/perf-$i.log" "out/perf-shot-$MODE-$i.log"; done
