#!/usr/bin/env bash
# Installs the chart from this checkout in k3d with the Grafana dashboard sidecar and checks the row there (README.md).
# kubectl and helm run in a container on the k3d network, so the host kubeconfig is not used or changed.
# Usage: k3d.sh [up|check|down]   (default: up, then check)
set -euo pipefail
cd "$(dirname "$0")" || exit; HERE=$PWD; ROOT=$(git rev-parse --show-toplevel)
: "${GATEWAY_IMAGE:?set GATEWAY_IMAGE to a Gateway 3.24+ image}" "${GATEWAY_LICENSE_KEY:?set GATEWAY_LICENSE_KEY, Gateway does not start without a license}"
CL=overload-test; NS=overload-test; O=out/k3d; mkdir -p "$O/kube"
kc(){ docker run --rm -i --network "k3d-$CL" -v "$HERE/$O/kube:/root/.kube" -v "$ROOT:$ROOT" -w "$HERE" \
        -e HELM_CACHE_HOME=/tmp/hc -e HELM_CONFIG_HOME=/tmp/hcfg alpine/k8s:1.32.2 "$@"; }
up(){
  k3d cluster list "$CL" >/dev/null 2>&1 || k3d cluster create "$CL" --image "$(yq .image "$ROOT/k3d/config.yaml")" --wait --kubeconfig-update-default=false --kubeconfig-switch-context=false
  # reach the API server through the k3d load balancer from inside the k3d network
  k3d kubeconfig get "$CL" | python3 -I -c 'import re,sys; print(re.sub(r"server: https://\S+", "server: https://k3d-%s-serverlb:6443\n    tls-server-name: localhost" % sys.argv[1], sys.stdin.read()))' "$CL" > "$O/kube/config"
  kc kubectl --context "k3d-$CL" get nodes
  # k3d image import can report success and still drop an image whose index lists other platforms: import with ctr, then check
  docker save "$GATEWAY_IMAGE" | docker exec -i "k3d-$CL-server-0" ctr -n k8s.io images import --platform "linux/$(docker version -f '{{.Server.Arch}}')" - >/dev/null
  # ctr lists images by full name: kafka:4 -> docker.io/library/kafka:4
  docker exec "k3d-$CL-server-0" ctr -n k8s.io images ls -q | grep -qxF "$(echo "$GATEWAY_IMAGE" | sed 's#^\([^/]*\)$#docker.io/library/\1#; s#^\([^./:]*/[^/]*\)$#docker.io/\1#')" \
    || { echo "the Gateway image is not in the k3d node"; exit 1; }
  kc helm upgrade --install --kube-context "k3d-$CL" prom kube-prometheus-stack --version 96.2.1 --repo https://prometheus-community.github.io/helm-charts \
    -n monitoring --create-namespace --set prometheus.prometheusSpec.serviceMonitorSelectorNilUsesHelmValues=false \
    --set prometheus.prometheusSpec.podMonitorSelectorNilUsesHelmValues=false --set alertmanager.enabled=false \
    --set nodeExporter.enabled=false --set kubeStateMetrics.enabled=false --set grafana.enabled=true \
    --set grafana.adminPassword=admin --set grafana.sidecar.dashboards.searchNamespace=ALL --wait --timeout 10m
  kc kubectl --context "k3d-$CL" create namespace "$NS" --dry-run=client -o yaml | kc kubectl --context "k3d-$CL" apply -f -
  kc kubectl --context "k3d-$CL" apply -f k3d/kafka.yaml
  kc kubectl --context "k3d-$CL" -n "$NS" wait --for=condition=Available deploy/kafka --timeout 5m
  kc kubectl --context "k3d-$CL" -n "$NS" wait --for=condition=Ready pod/client --timeout 5m
  for _ in $(seq 1 20); do kc kubectl --context "k3d-$CL" -n "$NS" exec client -- /opt/kafka/bin/kafka-topics.sh --bootstrap-server kafka:9092 --create --if-not-exists --topic load --partitions 3 && break; sleep 5; done
  # the chart takes registry, repository and tag apart; a first path part without a dot is a Docker Hub repository
  local img=${GATEWAY_IMAGE%:*} tag=${GATEWAY_IMAGE##*:} reg repo
  case ${img%%/*} in *.*|*:*|localhost) reg=${img%%/*}; repo=${img#*/};; *) reg=docker.io; repo=$img;; esac
  kc sh -c "cd $ROOT/charts/gateway && helm repo add bitnami https://charts.bitnami.com/bitnami >/dev/null && helm dependency build . >/dev/null && \
    helm upgrade --install --kube-context k3d-$CL gw . -n $NS -f $HERE/k3d/gateway-values.yaml \
    --set gateway.image.registry=$reg --set gateway.image.repository=$repo --set gateway.image.tag=$tag --set gateway.licenseKey=$(printf %q "$GATEWAY_LICENSE_KEY") --wait --timeout 8m" \
    | grep -E "^(NAME|STATUS|REVISION)"
  # 3 producers at 400 records/s each, over the request rate limits of gateway-values.yaml
  kc kubectl --context "k3d-$CL" -n "$NS" exec client -- sh -c "$(cat <<'EOF'
pkill -f "[P]roducerPerformance"
for p in 1 2 3; do
  nohup /opt/kafka/bin/kafka-producer-perf-test.sh --topic load --num-records 100000000 --record-size 200 --throughput 400 \
    --producer-props bootstrap.servers=gw-conduktor-gateway-internal:9092 linger.ms=0 batch.size=1024 acks=1 > /tmp/perf-$p.log 2>&1 &
done
sleep 150; tail -1 /tmp/perf-1.log
EOF
)"
}
check(){
  docker rm -f overload-test-grafana-pf >/dev/null 2>&1 || true
  trap 'docker rm -f overload-test-grafana-pf >/dev/null 2>&1 || true' EXIT
  docker run -d --rm --name overload-test-grafana-pf --network "k3d-$CL" -p 3300:3000 -v "$HERE/$O/kube:/root/.kube" alpine/k8s:1.32.2 \
    kubectl --context "k3d-$CL" port-forward --address 0.0.0.0 -n monitoring svc/prom-grafana 3000:80 >/dev/null
  for _ in $(seq 1 30); do curl -sf -m 3 -u admin:admin localhost:3300/api/health >/dev/null && break; sleep 3; done
  python3 -I k3d/grafana_check.py http://localhost:3300 | tee "$O/grafana-check.log"
  grep -q "^RESULT PASS" "$O/grafana-check.log"
}
down(){ docker rm -f overload-test-grafana-pf >/dev/null 2>&1 || true; k3d cluster delete "$CL"; }
case ${1:-all} in up) up;; check) check;; down) down;; all) up; check;; *) echo "usage: k3d.sh [up|check|down]"; exit 2;; esac
