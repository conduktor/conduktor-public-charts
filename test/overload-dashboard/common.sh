# shellcheck shell=bash disable=SC2034  # sourced: the variables are used by the scripts
# Shared helpers, sourced by the scripts in this directory.
NET=overload-dashboard_default
GATEWAY_START_S=45
# helm template arguments as the chart's CI uses them: the optional cert-manager and GrafanaDashboard resources render too
CHART_TEMPLATE_ARGS="--namespace ct --api-versions cert-manager.io/v1 --api-versions grafana.integreatly.org/v1beta1/GrafanaDashboard --api-versions integreatly.org/v1alpha1/GrafanaDashboard"
mkdir -p out

# Checks the environment and the rendered dashboard, and prints the Gateway image under test.
require_gateway(){
  : "${GATEWAY_IMAGE:?set GATEWAY_IMAGE to a Gateway 3.24+ image}" "${GATEWAY_LICENSE_KEY:?set GATEWAY_LICENSE_KEY, Gateway does not start without a license}"
  docker image inspect "$GATEWAY_IMAGE" >/dev/null 2>&1 || docker pull -q "$GATEWAY_IMAGE" >/dev/null
  echo "gateway image $GATEWAY_IMAGE id $(docker image inspect "$GATEWAY_IMAGE" --format '{{.Id}}' | cut -c8-19)" \
    "revision $(docker image inspect "$GATEWAY_IMAGE" --format '{{index .Config.Labels "org.opencontainers.image.revision"}}')"
  [ -s out/dashboards/gateway.json ] || { echo "run ./render.sh first"; exit 1; }
}

# Runs a helm command in <chart dir> once the chart's dependencies are fetched.
helm_in_chart(){ # <chart dir> <helm command>
  docker run --rm -v "$1":/c -w /c --entrypoint sh alpine/helm:3.16.2 -c \
    "helm repo add bitnami https://charts.bitnami.com/bitnami >/dev/null && helm dependency build . >/dev/null 2>&1 \
     || { echo 'fetching the chart dependencies failed' >&2; exit 1; }; $2"
}

# Stops the Gateway, starts Kafka, the client, an empty Prometheus and the given Grafanas, and creates the load topic.
fresh_stack(){ # <grafana service>...
  docker compose stop gateway >/dev/null 2>&1
  docker compose up -d --force-recreate -V prometheus >/dev/null 2>&1   # -V: a new volume, so Prometheus starts empty
  docker compose up -d --force-recreate "$@" >/dev/null 2>&1
  wait_grafana "$@"
  docker compose up -d kafka client >/dev/null 2>&1
  for _ in $(seq 1 20); do
    docker compose exec -T client /opt/kafka/bin/kafka-topics.sh --bootstrap-server kafka:9092 --create --if-not-exists \
      --topic load --partitions 6 >/dev/null 2>&1 && break
    sleep 3
  done
}

wait_grafana(){ # <grafana service>...
  for service in "$@"; do
    local port; port=$(docker compose port "$service" 3000); port=${port##*:}
    for _ in $(seq 1 60); do curl -sf "localhost:$port/api/dashboards/uid/overload-test" >/dev/null && break; sleep 2; done
  done
}

admin_api(){ docker run --rm --network "$NET" curlimages/curl:8.11.0 -s -o /dev/null -u admin:conduktor "$@"; }

print_mode(){ docker compose logs gateway 2>&1 | grep -o "overloadProtectionMode=[A-Z_]*" | sort -u | head -1; }

stop_load(){
  # raw connections hold with sleep 90/120/150; a bare "sleep" would also stop the client's "sleep infinity"
  for pattern in /tmp/shot ProducerPerformance "sleep (90|1[0-9]0)"; do
    docker compose exec -T client pkill -f "$pattern" >/dev/null 2>&1
  done
  true
}

# Results of the checks with controls: each line goes to $O/summary.log.
say(){ echo "$1" | tee -a "$O/summary.log"; }
red(){ # a control counts as red only if it failed on expectations, not on query errors
  if grep -q "query error" "$1"; then echo "INVALID (query errors)"
  elif tail -1 "$1" | grep -q "RESULT FAIL"; then echo "red ok: $(tail -1 "$1")"
  else echo "NOT RED: $(tail -1 "$1")"; fi
}
controls_ok(){ grep -q "^head: RESULT PASS" "$O/summary.log" && ! grep "^control" "$O/summary.log" | grep -vq ": red ok:"; }
finish(){ # <0 to pass>: prints the verdict and exits with it
  say "RESULT $([ "$1" = 0 ] && echo PASS || echo FAIL)"; exit "$1"
}
