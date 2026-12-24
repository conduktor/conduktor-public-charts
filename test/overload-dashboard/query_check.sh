#!/usr/bin/env bash
# Checks every target of the row against the expected values in query_check.py, with controls that must fail (README.md).
# Usage: query_check.sh <DRY_RUN|ENFORCE|ENFORCE_REJECT|DRY_RUN_THROTTLE|ENFORCE_THROTTLE> [run label]
cd "$(dirname "$0")" || exit; source ./common.sh; require_gateway
MODE=$1; N=${2:-1}; O=out/query-check/$MODE-$N; mkdir -p "$O"; : > "$O/summary.log"
GATEWAY_MODE=$MODE; MAX_THROTTLED=1; THROTTLE=0; LIMITS_OFF=""
case $MODE in
  ENFORCE_REJECT) GATEWAY_MODE=ENFORCE; MAX_THROTTLED=0;;
  *_THROTTLE) GATEWAY_MODE=${MODE%_THROTTLE}; THROTTLE=1
    LIMITS_OFF="MAX_CONNECTIONS=2147483647 CONNECTION_RATE=2147483647 REQUEST_RATE=2147483647 REQUEST_RATE_PER_CONNECTION=2147483647";;
esac
export PROMCFG=two-pods.yml
fresh_stack grafana9 grafana13
start=$(date +%s)
env $LIMITS_OFF MODE=$GATEWAY_MODE MAX_THROTTLED=$MAX_THROTTLED THROTTLE=$THROTTLE ./scenario.sh "$MODE-$N" > "$O/scenario.log" 2>&1
sleep 70   # let a running ENFORCE pause end after the raw connections close
./prom_dump.sh > "$O/prometheus.log" 2>&1
for port in 13009 13013; do
  echo "grafana :$port loads: $(curl -s "localhost:$port/api/dashboards/uid/overload-test" \
    | jq -r '.dashboard.panels | "\(length) panels, row: \(any(.title == "Overload protection"))"')"
done > "$O/grafana-load.log"
cat "$O/grafana-load.log"

check(){ python3 -I query_check.py "$1" "$2" "$start" > "$3" 2>&1; }
check out/gateway-head.json "$MODE" "$O/head.log"; say "head: $(tail -1 "$O/head.log")"
check out/gateway-base.json "$MODE" "$O/control-base.log"; say "control base dashboard: $(red "$O/control-base.log")"
other=$(case $MODE in (DRY_RUN) echo ENFORCE;; (ENFORCE|ENFORCE_REJECT) echo DRY_RUN;; (DRY_RUN_THROTTLE) echo ENFORCE_THROTTLE;; (*) echo DRY_RUN_THROTTLE;; esac)
check out/gateway-head.json "$other" "$O/control-mode-swap.log"; say "control data checked as $other: $(red "$O/control-mode-swap.log")"
M=$(mktemp -d); python3 -I mutants.py out/gateway-head.json "$M"
run_mutant(){ check "$M/$1.json" "$MODE" "$O/control-$1.log"; say "control $2: $(red "$O/control-$1.log")"; }
case $MODE in ENFORCE|DRY_RUN) run_mutant name "metric renamed"; run_mutant sumpods "connections summed over pods";; esac
[ "$MODE" = ENFORCE ] && run_mutant increase "longest pause read as an increase per interval"
[ "$MODE" = DRY_RUN_THROTTLE ] && run_mutant holdfilter "average hold without the dry_run filter"
[ "$MODE" != ENFORCE_REJECT ] && run_mutant limitsall "Limits active without > 0"
stop_load
[ "$(grep -c "row: true" "$O/grafana-load.log")" -eq 2 ] && controls_ok; finish $?
