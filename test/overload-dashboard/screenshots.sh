#!/usr/bin/env bash
# Takes the screenshots in Grafana 13.3 while screenshot_load.sh runs: full.png, row.png and one PNG per panel of the row.
# Usage: screenshots.sh <DRY_RUN|ENFORCE>; CHROME may point to a Chrome or Chromium binary.
cd "$(dirname "$0")" || exit; source ./common.sh; require_gateway
MODE=$1; O=out/screenshots/$MODE; rm -rf "$O"; mkdir -p "$O"
CHROME=${CHROME:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}
fail(){ echo "$1"; stop_load; exit 1; }
export PROMCFG=one-pod.yml
fresh_stack grafana13
MODE=$MODE ./screenshot_load.sh > "$O/scenario.log" 2>&1
T0=$(sed -n "s/^T0=//p" "$O/scenario.log"); STORM=$(awk '/storm/{print $1}' "$O/scenario.log")
# a Docker hiccup can leave the old Gateway, stop a producer or delay the storm: then the shots do not show this load
grep -qx "overloadProtectionMode=$MODE" "$O/scenario.log" || fail "the Gateway is not in $MODE, see $O/scenario.log"
[ "$(grep -l 'records sent' out/perf-shot-"$MODE"-*.log | wc -l)" -eq 5 ] || fail "a producer did not run, see out/perf-shot-$MODE-*.log"
[ -n "$STORM" ] && [ $((STORM - T0)) -le 250 ] || fail "the storm did not start at 4 min, see $O/scenario.log"
END=$((STORM + 30))
while [ "$(date +%s)" -lt $END ]; do sleep 5; done
WINDOW="from=$(((T0 - 30) * 1000))&to=$((END * 1000))"
./prom_dump.sh > "$O/prometheus.log" 2>&1

shot(){ # <width,height> <virtual time budget ms> <png> <url>; headless Chrome can hang, so it is stopped after 90 s
  rm -f "$O/$3"
  "$CHROME" --headless=new --disable-gpu --hide-scrollbars --window-size="$1" --virtual-time-budget="$2" --screenshot="$O/$3" "$4" >/dev/null 2>&1 &
  local pid=$!
  for _ in $(seq 1 90); do kill -0 $pid 2>/dev/null || return 0; sleep 1; done
  kill $pid; wait $pid 2>/dev/null
}
size(){ cat "$O/$1" 2>/dev/null | wc -c; }
# Grafana can show "failed to load its application files" when its assets are slow to load: load the page once first,
# then retake the dashboard while the PNG is too small to hold it (the error page is about 80 KB, the dashboard over 300 KB)
DASHBOARD="http://localhost:13013/d/overload-test?orgId=1&$WINDOW&kiosk&theme=light"
shot 1600,3000 25000 warmup.png "$DASHBOARD"; rm -f "$O/warmup.png"
for _ in 1 2 3; do shot 1600,3000 25000 full.png "$DASHBOARD"; [ "$(size full.png)" -gt 200000 ] && break; done
[ "$(size full.png)" -gt 200000 ] || fail "full.png did not render the dashboard"
ROW_PANELS=$(jq -r '.panels | (map(.type == "row" and .title == "Overload protection") | index(true)) as $r
  | .[$r + 1:] | .[:(map(.type == "row") | index(true)) // length][] | .id' out/dashboards/gateway.json)
for id in $ROW_PANELS; do
  for _ in 1 2 3; do
    shot 800,420 20000 "panel-$id.png" "http://localhost:13013/d-solo/overload-test?orgId=1&panelId=$id&$WINDOW&theme=light"
    [ "$(size "panel-$id.png")" -gt 5000 ] && break
  done
  [ "$(size "panel-$id.png")" -gt 5000 ] || fail "panel $id did not render"
done
# the row starts 1090 px down the 1600 px wide kiosk page and is 1868 px high
if command -v sips >/dev/null; then cp "$O/full.png" "$O/row.png" && sips -c 1868 1600 --cropOffset 1090 0 "$O/row.png" >/dev/null
else magick "$O/full.png" -crop 1600x1868+0+1090 +repage "$O/row.png"; fi
stop_load
echo "screenshots $MODE: $(find "$O" -name "*.png" | wc -l | tr -d " ") png files, window $((T0 - 30))..$END"
