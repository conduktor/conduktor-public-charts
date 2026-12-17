# Overload protection row: test scripts

The scripts used to test the **Overload protection** row of the Gateway dashboard
(`charts/gateway/grafana-dashboards/gateway.json`) and to take its screenshots. They are kept so the tests can be run
again; they are not part of the chart.

## Requirements

- Docker with Compose v2, `python3`, `curl`, `jq` and `yq` (mikefarah/yq v4).
- `GATEWAY_IMAGE`: a Gateway image with the overload protection metrics (3.24 or later).
- `GATEWAY_LICENSE_KEY`: a Gateway license. Gateway does not start without one.
- Chrome or Chromium for `screenshots.sh` (`CHROME` sets the binary), and `sips` (macOS) or ImageMagick 7 (`magick`) to
  crop the row.
- `k3d` for `k3d.sh`.

Every script runs from any directory and writes to `out/` (ignored by git). Run `./render.sh` first: `query_check.sh`,
`per_ip.sh` and `screenshots.sh` read the dashboard it renders from the chart in this checkout.
`render.sh`, `render_diff.sh` and the base-dashboard controls compare with `origin/main` by default. Once the row is
in `main`, pass a ref from before it as `base`.

## Scripts

| Script | What it checks | Pass |
|---|---|---|
| `render.sh [base]` | Renders `gateway.json` as Helm installs it (`ci/12-grafana-lifecycle-dashboards-values.yaml`), for this checkout and for `base` (default `origin/main`). | Both render. |
| `lint.sh` | `helm lint`, `ct lint` and `kubeconform` on every `ci/` scenario, as CI runs them; `check_json.py`: unique panel ids, no overlaps, every row target uses `${datasource}`, `$job` and `$pod`. | `RESULT PASS` |
| `render_diff.sh [base]` | Renders `ci/01-basic-gateway-required-values.yaml` (with `metrics.grafana.enable=true`) and `ci/12-grafana-lifecycle-dashboards-values.yaml` from `base` and this checkout: every other resource is the same, only the `gateway.json` key of the dashboards ConfigMap changes, and every panel that was already there is unchanged apart from its vertical position. | `RESULT PASS` |
| `query_check.sh <mode>` | Runs `scenario.sh` (small limits, 3 producers, 20 connections at once) against one Gateway scraped as two pods, then sends every target of the row through Grafana 9.3 and 13.3 and compares the result with the table in `query_check.py`. Both Grafanas must load the row, and every control must fail. | `RESULT PASS` |
| `per_ip.sh <ceil\|rate>` | 30 connections at once from one IP with `maxConnectionsPerIp=5` (`ceil`) or `maxConnectionCreationRatePerIp=2` (`rate`), `MODE=ENFORCE` or `DRY_RUN`; `per_ip_check.py` checks Limits active, Connections rejected, Connections over the rate and Tracked IPs. Controls: the base dashboard and the data checked as the other mode. | `RESULT PASS` |
| `screenshots.sh <mode>` | Runs `screenshot_load.sh` (below) and takes the screenshots in Grafana 13.3 while the load runs: `full.png`, `row.png` and one PNG per panel. `prometheus.log` (from `prom_dump.sh`) has the raw values to compare with the panels. It stops with an error if the Gateway is not in `<mode>`, a producer did not run or the storm started late. | Screenshots taken |
| `k3d.sh` | Creates its own k3d cluster `overload-test` (with the k3s image of `k3d/config.yaml` at the repository root) if it does not exist, installs the chart with kube-prometheus-stack and 2 Gateway pods in ENFORCE under load, and checks that the Grafana sidecar loaded the dashboard and that the row's targets return series with the k8s `pod` and `listener` labels. `k3d.sh down` deletes that cluster. | `RESULT PASS` |

`lint.sh`, `render_diff.sh`, `query_check.sh`, `per_ip.sh` and `k3d.sh` print `RESULT PASS` or `RESULT FAIL` at the
end and exit with a non-zero code on a fail. `render.sh`, `screenshots.sh` and the setup part of `k3d.sh` stop at the
first error. `compose.yaml` reads the limits from `MODE`, `MAX_CONNECTIONS`, `REQUEST_RATE` and the other
variables it lists; the scripts set them.

`query_check.sh` modes: `DRY_RUN`, `ENFORCE`, `ENFORCE_REJECT` (ENFORCE with `maxThrottledConnections=0`, so
connections over the rate are rejected), `DRY_RUN_THROTTLE` and `ENFORCE_THROTTLE` (only the advisory throttle acts).
The controls show that the check can fail: the base dashboard, the data checked as the other mode, and dashboards with
one bug planted each by `mutants.py` (a metric renamed, connections summed over pods, the longest pause read as an
increase, the average hold without its `dry_run` filter, Limits active without `> 0`).

## The screenshots

`screenshots.sh DRY_RUN` and `screenshots.sh ENFORCE` run one Gateway (2 CPUs, 2 GB) scraped every 5 s as one pod.
Only `GATEWAY_NETWORK_OVERLOAD_PROTECTION_MODE` differs between the two. The limits are set below what this Gateway can
serve, so they act before the CPU is full:

```
GATEWAY_NETWORK_MAX_CONNECTIONS=60
GATEWAY_NETWORK_MAX_CONNECTION_CREATION_RATE=10
GATEWAY_NETWORK_MAX_CONNECTION_CREATION_RATE_PER_IP=20
GATEWAY_NETWORK_MAX_REQUEST_RATE=6000
GATEWAY_NETWORK_MAX_REQUEST_RATE_PER_CONNECTION=2500
GATEWAY_NETWORK_ENFORCE_ADVISORY_THROTTLE=true
GATEWAY_NETWORK_MAX_THROTTLED_CONNECTIONS=50
GATEWAY_NETWORK_MAX_CONNECTION_THROTTLE_MS=5000
```

The load, from one client container:

1. `kafka-producer-perf-test` with no throughput cap (200-byte records, `linger.ms=0`, `batch.size=1024`, `acks=1`).
   A new producer starts at 0, 60, 120, 180 and 210 s, so 5 run at the end.
2. At 4 min, a reconnect storm: 100 TCP connections at once from the same IP, kept open for 150 s. In DRY_RUN it goes
   over `maxConnections`, the connection rate and the per-IP connection rate. In ENFORCE the per-IP connection rate
   rejects most of it, so it does not reach `maxConnections`.

The whole load runs inside the client container from one command. Each screenshot covers 30 s before the first producer
to 30 s after the storm. `row.png` is cut from `full.png` at fixed pixels (1090 px down, 1868 px high): check it after a
change to the rows above the Overload protection row.

## Example

```shell
export GATEWAY_IMAGE=conduktor/conduktor-gateway:3.24.0 GATEWAY_LICENSE_KEY=<your license>
./render.sh && ./lint.sh && ./render_diff.sh
for m in DRY_RUN ENFORCE ENFORCE_REJECT DRY_RUN_THROTTLE ENFORCE_THROTTLE; do ./query_check.sh $m; done
for m in ENFORCE DRY_RUN; do for c in ceil rate; do MODE=$m ./per_ip.sh $c; done; done
./screenshots.sh DRY_RUN && ./screenshots.sh ENFORCE
./k3d.sh && ./k3d.sh down
docker compose -p overload-dashboard down -v
```
