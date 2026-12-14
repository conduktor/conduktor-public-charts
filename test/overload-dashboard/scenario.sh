#!/usr/bin/env bash
# The load of query_check.sh: small limits, 3 producers with no throughput cap, then 20 raw TCP connections at once.
# Usage: MODE=DRY_RUN|ENFORCE [THROTTLE=1] scenario.sh <label>; the limits can be overridden with the variables of compose.yaml.
cd "$(dirname "$0")" || exit; source ./common.sh; require_gateway
MAX_CONNECTIONS=${MAX_CONNECTIONS:-4} CONNECTION_RATE=${CONNECTION_RATE:-2} REQUEST_RATE=${REQUEST_RATE:-500} \
  REQUEST_RATE_PER_CONNECTION=${REQUEST_RATE_PER_CONNECTION:-200} ADVISORY_THROTTLE=true MAX_THROTTLED=${MAX_THROTTLED:-1} \
  THROTTLE_MS=5000 docker compose up -d --force-recreate gateway >/dev/null 2>&1
sleep $GATEWAY_START_S
# THROTTLE=1: a producer rate limit, so produce responses carry a throttleTimeMs (advisory-throttle panels); otherwise no interceptor
if [ "${THROTTLE:-0}" = 1 ]; then
  admin_api -w "interceptor %{http_code}\n" -X PUT http://gateway:8888/gateway/v2/interceptor -H 'Content-Type: application/json' \
    -d '{"kind":"Interceptor","apiVersion":"gateway/v2","metadata":{"name":"produce-rate"},"spec":{"pluginClass":"io.conduktor.gateway.interceptor.safeguard.ProducerRateLimitingPolicyPlugin","priority":100,"config":{"maximumBytesPerSecond":100000}}}'
else
  admin_api -w "interceptor delete %{http_code}\n" -X DELETE http://gateway:8888/gateway/v2/interceptor/produce-rate
fi
print_mode
for p in 1 2 3; do
  (docker compose exec -T client /opt/kafka/bin/kafka-producer-perf-test.sh --topic load --num-records 100000000 --record-size 200 \
    --throughput -1 --producer-props bootstrap.servers=gateway:6969 linger.ms=0 batch.size=1024 acks=1 > "out/perf-$1-$p.log" 2>&1 &)
done
sleep 20   # the producers reach the request rate limits before the raw connections
docker compose exec -T -d client bash -c 'for i in $(seq 1 20); do (exec 3<>/dev/tcp/gateway/6969; sleep 90) & done; wait'
sleep 40   # with the 70 s of query_check.sh, the raw connections (open 90 s) have closed before the checks
