#!/usr/bin/env bash
# Print the overload protection series straight from Prometheus, summed over the labels the row groups by. Usage: prom_dump.sh
P="http://localhost:19090/api/v1/query"
for q in \
 'sum by (reason, dry_run) (gateway_downstream_connections_rejected_total)' \
 'sum by (dry_run) (gateway_downstream_connection_accept_throttle_seconds_count)' \
 'sum by (reason) (gateway_downstream_connections_accept_paused_seconds_count)' \
 'sum by (reason) (gateway_downstream_connections_accept_paused_seconds_sum)' \
 'sum by (reason) (rate(gateway_downstream_connections_accept_paused_seconds_sum[1m]))' \
 'sum by (scope, dry_run) (rate(gateway_request_rate_limit_seconds_count[1m]))' \
 'sum by (scope, dry_run) (rate(gateway_request_rate_limit_seconds_sum[1m]))' \
 'sum by (reason) (gateway_downstream_connections_muted)' \
 'sum by (scope) (gateway_downstream_connections_throttled)' \
 'max(max_over_time(gateway_downstream_connections_tracked_ips[5m]))' \
 'sum by (listener) (rate(gateway_downstream_connections_total[1m]))' \
 'sum by (listener) (gateway_downstream_connections_total)' \
 'sum(rate(gateway_thread_request_received_total[1m]))' \
 'jvm_gc_live_data_size_bytes / jvm_gc_max_data_size_bytes' \
 'sum(jvm_memory_used_bytes{area="heap"}) / sum(jvm_memory_max_bytes{area="heap"})' \
 'process_cpu_usage' ; do
 r=$(curl -s --retry 3 --retry-all-errors --max-time 10 -G $P --data-urlencode "query=$q" | jq -c '[.data.result[]|((.metric|del(.__name__,.job,.instance,.pod)|to_entries|map(.value)|join(","))+"="+(.value[1]|.[0:7]))]' 2>/dev/null)
 printf '%-95s -> %s\n' "$q" "${r:-QUERY FAILED}"
done
