#!/usr/bin/env bash
# Chart lint as CI runs it (helm lint, ct lint, kubeconform on every ci/ scenario), plus static checks of the dashboard JSON.
# Usage: lint.sh
set -u
cd "$(dirname "$0")" || exit; source ./common.sh
HERE=$PWD; ROOT=$(git rev-parse --show-toplevel); CHART=$ROOT/charts/gateway; rc=0
# ct lint runs git: in a git worktree the repository is outside the checkout, so mount it too
GIT_COMMON=$(cd "$ROOT" && cd "$(git rev-parse --git-common-dir)" && pwd)
run(){ echo "== $1"; shift; "$@" || rc=1; }
run "helm lint" helm_in_chart "$CHART" 'helm lint . --set gateway.env.KAFKA_BOOTSTRAP_SERVERS=x:9092 --set metrics.grafana.enable=true'
run "ct lint" docker run --rm -v "$ROOT":"$ROOT" -v "$GIT_COMMON":"$GIT_COMMON" -w "$ROOT" quay.io/helmpack/chart-testing:v3.12.0 sh -c \
  'git config --global --add safe.directory "*"; helm repo add bitnami https://charts.bitnami.com/bitnami >/dev/null
   ct lint --config .github/ct-lint-config.yaml --charts charts/gateway --validate-maintainers=false --check-version-increment=false'
echo "== kubeconform (every ci/ scenario)"
for v in "$CHART"/ci/*-values.yaml; do
  out=$(helm_in_chart "$CHART" "helm template test . $CHART_TEMPLATE_ARGS -f ci/$(basename "$v")" 2>&1 \
    | docker run --rm -i ghcr.io/yannh/kubeconform:v0.6.7 -strict -ignore-missing-schemas -summary 2>&1 | tail -1)
  echo "$(basename "$v"): $out"; echo "$out" | grep -q "Invalid: 0, Errors: 0" || rc=1
done
run "dashboard JSON" python3 -I "$HERE/check_json.py" "$CHART/grafana-dashboards/gateway.json"
echo "RESULT $([ $rc = 0 ] && echo PASS || echo FAIL)"; exit $rc
