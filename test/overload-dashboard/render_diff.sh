#!/usr/bin/env bash
# Renders the chart from the base ref and from this checkout, and checks that only the dashboard changed:
# every other resource is the same, the dashboards ConfigMap changes only its gateway.json key,
# and every panel that was already there is unchanged apart from its vertical position.
# Usage: render_diff.sh [base ref, default origin/main]
set -u
cd "$(dirname "$0")" || exit; source ./common.sh
HERE=$PWD; ROOT=$(git rev-parse --show-toplevel); BASE=${1:-origin/main}; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; rc=0
git -C "$ROOT" archive "$BASE" charts/gateway | tar -x -C "$T"
render(){ helm_in_chart "$1" "helm template test . $CHART_TEMPLATE_ARGS $2"; }
# ci/12 enables the dashboards; ci/01 with metrics.grafana.enable=true is the plain case
for case in "ci01:-f ci/01-basic-gateway-required-values.yaml --set metrics.grafana.enable=true" "ci12:-f ci/12-grafana-lifecycle-dashboards-values.yaml"; do
  n=${case%%:*}; args=${case#*:}
  render "$T/charts/gateway" "$args" > "$T/$n-base.yaml"; render "$ROOT/charts/gateway" "$args" > "$T/$n-head.yaml"
  echo "== $n"
  if diff <(yq -o=json -I0 '.' "$T/$n-base.yaml" | python3 -I "$HERE/norm.py") <(yq -o=json -I0 '.' "$T/$n-head.yaml" | python3 -I "$HERE/norm.py") >/dev/null
  then echo "other resources: same"; else echo "FAIL other resources differ"; rc=1; fi
  for side in base head; do
    yq 'select(.kind=="ConfigMap" and (.metadata.name | test("dashboards$")))' -o=json "$T/$n-$side.yaml" > "$T/$n-$side-cm.json"
    jq '.data["gateway.json"] | fromjson' "$T/$n-$side-cm.json" > "$T/$n-$side-gw.json"
  done
  keys=$(jq -rn --slurpfile b "$T/$n-base-cm.json" --slurpfile h "$T/$n-head-cm.json" \
    '$b[0].data as $bd | $h[0].data as $hd | [$bd + $hd | keys[] | select($bd[.] != $hd[.])] | join(" ")')
  echo "changed keys: ${keys:-none}"; [ "$keys" = "gateway.json" ] || { echo "FAIL changed keys must be exactly gateway.json"; rc=1; }
  python3 -I "$HERE/old_panels_same.py" "$T/$n-base-gw.json" "$T/$n-head-gw.json" | sed 's/^/  /'; [ "${PIPESTATUS[0]}" = 0 ] || rc=1
  echo "ConfigMap bytes: base $(wc -c < "$T/$n-base-cm.json") head $(wc -c < "$T/$n-head-cm.json")"
done
echo "RESULT $([ $rc = 0 ] && echo PASS || echo FAIL)"; exit $rc
