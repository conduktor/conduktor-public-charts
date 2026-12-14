#!/usr/bin/env bash
# Renders the Gateway dashboard from the chart as Helm installs it (ci/12-grafana-lifecycle-dashboards-values.yaml):
# out/gateway-head.json from this checkout, out/gateway-base.json from the base ref, and out/dashboards/gateway.json,
# the head dashboard the compose Grafanas load.
# Usage: render.sh [base ref, default origin/main]
set -euo pipefail
cd "$(dirname "$0")" || exit; source ./common.sh
BASE=${1:-origin/main}; ROOT=$(git rev-parse --show-toplevel); T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; mkdir -p out/dashboards
render(){ # <chart dir> <output json>
  helm_in_chart "$1" 'helm template gw . --namespace default -f ci/12-grafana-lifecycle-dashboards-values.yaml' \
    | yq 'select(.kind == "ConfigMap" and (.metadata.name | test("dashboards$"))) | .data["gateway.json"]' > "$2"
  jq -e '.panels | length > 0' "$2" >/dev/null || { echo "no dashboard panels in $2"; exit 1; }
}
render "$ROOT/charts/gateway" out/gateway-head.json
git -C "$ROOT" archive "$BASE" charts/gateway | tar -x -C "$T"
render "$T/charts/gateway" out/gateway-base.json
jq '.uid = "overload-test"' out/gateway-head.json > out/dashboards/gateway.json
echo "head $(git -C "$ROOT" rev-parse --short HEAD), base $BASE $(git -C "$ROOT" rev-parse --short "$BASE"):" \
  "$(jq '.panels | length' out/gateway-head.json) panels in head"
