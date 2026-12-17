#!/usr/bin/env bash
# Checks the per-IP limits on the row against per_ip_check.py, with controls that must fail (README.md).
# Usage: MODE=ENFORCE|DRY_RUN per_ip.sh <ceil|rate>
cd "$(dirname "$0")" || exit; source ./common.sh; require_gateway
CASE=$1; export MODE=${MODE:-ENFORCE}; O=out/per-ip/$MODE-$CASE; mkdir -p "$O"; : > "$O/summary.log"
case $CASE in ceil) export CONNECTIONS_PER_IP=5;; rate) export CONNECTION_RATE_PER_IP=2;; *) echo "case must be ceil or rate"; exit 2;; esac
export PROMCFG=one-pod.yml
docker compose stop gateway >/dev/null 2>&1
docker compose up -d --force-recreate -V prometheus >/dev/null 2>&1
docker compose up -d --force-recreate gateway client >/dev/null 2>&1
sleep $GATEWAY_START_S
print_mode | tee "$O/run.log"
start=$(date +%s); echo "$start storm: 30 connections from one IP" | tee -a "$O/run.log"
docker compose exec -T -d client bash -c 'for i in $(seq 1 30); do (exec 3<>/dev/tcp/gateway/6969; sleep 120) & done; wait'
sleep 40   # the checks run while the connections are still open (120 s)

check(){ python3 -I per_ip_check.py "$1" "$2" "$CASE" "$start" > "$3" 2>&1; }
check out/gateway-head.json "$MODE" "$O/head.log"; say "head: $(tail -1 "$O/head.log")"
check out/gateway-base.json "$MODE" "$O/control-base.log"; say "control base dashboard: $(red "$O/control-base.log")"
other=$([ "$MODE" = ENFORCE ] && echo DRY_RUN || echo ENFORCE)
check out/gateway-head.json "$other" "$O/control-mode-swap.log"; say "control data checked as $other: $(red "$O/control-mode-swap.log")"
stop_load
controls_ok; finish $?
