"""Runs every target of the "Overload protection" row through Grafana and checks it against the table below, for the
load of scenario.sh. In ENFORCE_REJECT only the targets that name it are checked.
Usage: query_check.py <rendered gateway.json> <DRY_RUN|ENFORCE|ENFORCE_REJECT|DRY_RUN_THROTTLE|ENFORCE_THROTTLE> <start epoch> [grafana ports...]"""
import http.client, json, sys, time, urllib.error, urllib.parse, urllib.request
dash, mode, start = sys.argv[1], sys.argv[2], int(sys.argv[3])
ports = [int(p) for p in sys.argv[4:]] or [13009, 13013]

# expectation kinds: novalue (absent or only NaN), pos (some value > 0), zero (series present, all 0), absent (no series), present, le:N, eq:N, range:a:b
# optional per-label filter: "label=value"
E = {
 ("Mode", "A"):                                   {"DRY_RUN": "pos", "ENFORCE": "absent", "DRY_RUN_THROTTLE": "pos", "ENFORCE_THROTTLE": "absent"},
 ("Mode", "B"):                                   {"DRY_RUN": "absent", "ENFORCE": "pos"},
 ("Downstream connection rate", "A"):             {"DRY_RUN": "pos", "ENFORCE": "range:0.01:3"},
 ("Downstream connections", "A"):                 {"DRY_RUN": "range:20:35", "ENFORCE": "eq:4"},  # per pod: 3 producer + 20 raw connections; summing pods gives ~46
 ("Requests received (/s)", "A"):                 {"DRY_RUN": "range:601:100000", "ENFORCE": "range:400:520"},  # ENFORCE: maxRequestRate 500 per pod
 ("Resource use", "A"):                           {"DRY_RUN": "range:0.001:1", "ENFORCE": "range:0.001:1"},
 ("Resource use", "B"):                           {"DRY_RUN": "range:0.001:1", "ENFORCE": "range:0.001:1"},
 ("Resource use", "C"):                           {"DRY_RUN": "range:0.000001:1", "ENFORCE": "range:0.000001:1"},  # open/max FDs is tiny with a large ulimit
 # ENFORCE pauses accepting instead of rejecting, so a rejection there is a race: checked "pos" in ENFORCE_REJECT
 ("Connections rejected (/s)", "A"):              {"DRY_RUN": "zero", "ENFORCE": "present", "ENFORCE_REJECT": "pos reason=max_throttled_connections"},
 ("Connections rejected (/s)", "B"):              {"DRY_RUN": "pos", "ENFORCE": "absent", "ENFORCE_REJECT": "absent"},
 ("Connections rejected (/s)", "C"):              {"DRY_RUN": "zero", "ENFORCE": "zero", "ENFORCE_REJECT": "zero"},
 ("Connections over the rate (/s, dry run)", "A"):{"DRY_RUN": "pos", "ENFORCE": "absent"},
 ("Connections over the rate (/s, dry run)", "B"):{"DRY_RUN": "zero", "ENFORCE": "absent"},  # per-IP rate, not set here: registered at 0 in DRY_RUN; per_ip.sh sets it
 ("Accept paused (longest pause)", "A"):          {"DRY_RUN": "zero", "ENFORCE": "pos"},
 ("Connections held", "A"):        {"DRY_RUN": "absent", "ENFORCE": "pos"},
 ("Connections not read", "A"):                   {"DRY_RUN": "zero reason=request_rate", "ENFORCE": "pos reason=request_rate", "DRY_RUN_THROTTLE": "zero reason=client_throttle", "ENFORCE_THROTTLE": "pos reason=client_throttle"},
 ("Connections not read", "B"):                   {"DRY_RUN": "present", "ENFORCE": "present", "DRY_RUN_THROTTLE": "present", "ENFORCE_THROTTLE": "present"},  # pending_requests gauge, no pending stall in the scenarios
 # DRY_RUN client_throttle: only dry_run="true" zero-length reports exist; the panel must not average them into 0 s
 ("Average hold by reason", "A"):                 {"DRY_RUN": "novalue reason=request_rate", "ENFORCE": "pos reason=request_rate", "DRY_RUN_THROTTLE": "novalue reason=client_throttle", "ENFORCE_THROTTLE": "pos reason=client_throttle"},
 ("Tracked IPs", "A"):                            {"DRY_RUN": "zero", "ENFORCE": "zero"},   # no per-IP rate set in these scenarios; per_ip.sh checks it
 # global 500/s binds first: about 6 held (3 connections x 2 scrape targets); a hold is counted when it starts, so 1m can read ~30% high
 ("Connections held by a request rate", "A"):     {"DRY_RUN": "absent", "ENFORCE": "pos scope=connection; range:4:9 scope=global"},
 ("Requests and responses over a limit (/s, dry run)", "A"): {"DRY_RUN": "pos scope=connection; pos scope=global", "ENFORCE": "absent"},
 ("Requests and responses over a limit (/s, dry run)", "B"): {"DRY_RUN": "zero", "ENFORCE": "absent", "DRY_RUN_THROTTLE": "pos", "ENFORCE_THROTTLE": "absent"},
 # Limits active: one series per (pod, limit) only while the limit acts; 2 = limiting (ENFORCE), 1 = would limit (DRY_RUN). Checked over the whole run (RANGE).
 ("Limits active", "A"):  {"DRY_RUN": "absent", "ENFORCE": "eq:2", "DRY_RUN_THROTTLE": "absent", "ENFORCE_THROTTLE": "absent"},                  # max connections
 ("Limits active", "B"):  {"DRY_RUN": "absent", "ENFORCE": "eq:2", "ENFORCE_REJECT": "eq:2", "DRY_RUN_THROTTLE": "absent", "ENFORCE_THROTTLE": "absent"},  # connection rate
 ("Limits active", "C"):  {"DRY_RUN": "absent", "ENFORCE": "eq:2 scope=global", "DRY_RUN_THROTTLE": "absent", "ENFORCE_THROTTLE": "absent"},   # request rate
 ("Limits active", "D"):  {"DRY_RUN": "absent", "ENFORCE": "absent", "DRY_RUN_THROTTLE": "absent", "ENFORCE_THROTTLE": "eq:2"},                # advisory throttle
 ("Limits active", "E"):  {"DRY_RUN": "eq:1", "ENFORCE": "absent", "DRY_RUN_THROTTLE": "absent", "ENFORCE_THROTTLE": "absent"},
 ("Limits active", "F"):  {"DRY_RUN": "eq:1", "ENFORCE": "absent", "DRY_RUN_THROTTLE": "absent", "ENFORCE_THROTTLE": "absent"},
 ("Limits active", "G"):  {"DRY_RUN": "eq:1 scope=connection; eq:1 scope=global", "ENFORCE": "absent", "DRY_RUN_THROTTLE": "absent", "ENFORCE_THROTTLE": "absent"},
 ("Limits active", "H"):  {"DRY_RUN": "absent", "ENFORCE": "absent", "DRY_RUN_THROTTLE": "eq:1", "ENFORCE_THROTTLE": "absent"},
}
RANGE = {"Limits active"}  # instant on the dashboard; checked as a range so a limit that acted earlier in the run is seen
VARS = {'$__rate_interval': '1m', '$__interval': '1m', '$job': 'gw', '$pod': '(gw-0|gw-1)'}  # two scrape targets of one Gateway

d = json.load(open(dash))
top = d["panels"]
r = next((k for k, p in enumerate(top) if p["type"] == "row" and p.get("title") == "Overload protection"), None)
panels = [] if r is None else top[r + 1:next((j for j in range(r + 1, len(top)) if top[j]["type"] == "row"), len(top))]
targets = {(p["title"], t["refId"]): t["expr"] for p in panels for t in p.get("targets", [])}
instant = {(p["title"], t["refId"]) for p in panels for t in p.get("targets", []) if t.get("instant") and p["title"] not in RANGE}

def sub(expr):
    for k, v in VARS.items(): expr = expr.replace(k, v)
    return expr

def query(port, expr, inst=False):
    body = json.dumps({"from": str(start * 1000), "to": str(int(time.time()) * 1000), "queries": [
        {"refId": "A", "datasource": {"type": "prometheus", "uid": "prometheus"}, "expr": expr, "range": not inst, "instant": inst, "intervalMs": 15000, "maxDataPoints": 500}]}).encode()
    for attempt in range(3):  # retry a failed request; an error inside the answer is not retried
        try:
            res = json.load(urllib.request.urlopen(urllib.request.Request(f"http://localhost:{port}/api/ds/query", data=body, headers={"Content-Type": "application/json"})))["results"]["A"]
            break
        except (ConnectionError, urllib.error.URLError, http.client.HTTPException):
            if attempt == 2: raise
            time.sleep(2)
    if res.get("error"): raise RuntimeError(res["error"])
    out = {}
    for f in res.get("frames", []):
        fields = f["schema"]["fields"]
        if len(fields) < 2: continue
        labels = fields[1].get("labels") or {}
        vals = [v for v in f["data"]["values"][1] if v is not None]
        out[json.dumps(labels, sort_keys=True)] = vals
    return out

def check(kind, series):
    want, _, filt = kind.partition(" ")
    if filt:
        k, v = filt.split("=")
        series = {s: vals for s, vals in series.items() if json.loads(s).get(k) == v}
    vals = [x for vs in series.values() for x in vs]
    mx = max(vals) if vals else None
    if want == "absent": ok = not series
    elif want == "novalue": ok = mx is None  # absent, or only NaN (0/0 when nothing was recorded)
    elif want == "present": ok = bool(series)
    elif want == "pos": ok = mx is not None and mx > 0
    elif want == "zero": ok = bool(series) and mx == 0
    elif want.startswith("eq:"): ok = mx is not None and abs(mx - float(want[3:])) < 1e-9
    elif want.startswith("range:"):
        a, b = map(float, want[6:].split(":")); ok = mx is not None and a <= mx <= b
    else: raise ValueError(kind)
    return ok, mx, len(series)

fails = 0
missing = [k for k in E if k not in targets]
for k in missing: print(f"FAIL target missing: {k}"); fails += 1
extra = [k for k in targets if k not in E]
for k in extra: print(f"FAIL target without expectation: {k}"); fails += 1
for port in ports:
    for k, kinds in E.items():
        if k not in targets or mode not in kinds: continue
        try: series = query(port, sub(targets[k]), k in instant)
        except Exception as e:
            print(f"FAIL :{port} {k} query error {e}"); fails += 1; continue
        for kind in [x.strip() for x in kinds[mode].split(";")]:  # several checks on one target, e.g. per label
            ok, mx, n = check(kind, series)
            fails += not ok
            print(f"{'ok  ' if ok else 'FAIL'} :{port} {k[0]!r} {k[1]} want {kind!r} got max={mx} series={n}")
def prom_query(expr):
    return json.load(urllib.request.urlopen("http://localhost:19090/api/v1/query?query=" + urllib.parse.quote(expr)))["data"]["result"]

if mode == "ENFORCE" and ("Accept paused (longest pause)", "A") in targets:
    # the panel's longest max_connections pause must lie between the average pause and the total paused time
    tot = sum(float(x["value"][1]) for x in prom_query('gateway_downstream_connections_accept_paused_seconds_sum{pod="gw-0",reason="max_connections"}'))
    cnt = sum(float(x["value"][1]) for x in prom_query('gateway_downstream_connections_accept_paused_seconds_count{pod="gw-0",reason="max_connections"}'))
    for port in ports:
        series = query(port, sub(targets[("Accept paused (longest pause)", "A")]))
        vals = [v for s_, vs in series.items() if json.loads(s_).get("reason") == "max_connections" for v in vs]
        mx = max(vals) if vals else None
        ok = cnt > 0 and mx is not None and tot / cnt - 1e-6 <= mx <= tot + 1e-6
        fails += not ok
        print(f"{'ok  ' if ok else 'FAIL'} :{port} extra longest pause {mx} within [avg {tot / cnt if cnt else None}, total {tot}] over {cnt} pauses")
if mode == "ENFORCE" and ("Connections not read", "A") in targets and ("Connections held by a request rate", "A") in targets:
    # the average not read for request_rate must match the request-rate holds (a gauge scraped every 5 s can read flat 0 here)
    def last(k, filt=None):
        ser = query(ports[0], sub(targets[k]))
        return sum(vs[-1] for s_, vs in ser.items() if vs and (filt is None or json.loads(s_).get("reason") == filt))
    nr, held = last(("Connections not read", "A"), "request_rate"), last(("Connections held by a request rate", "A"))
    ok = held > 0 and 0.5 * held <= nr <= 1.5 * held
    fails += not ok
    print(f"{'ok  ' if ok else 'FAIL'} extra not read (request_rate avg)={nr:.2f} vs held by a request rate={held:.2f}")
if mode == "ENFORCE":
    a = sum(float(x["value"][1]) for x in prom_query('gateway_downstream_connection_accept_throttle_seconds_count{pod="gw-0",dry_run="false"}'))
    b = sum(float(x["value"][1]) for x in prom_query('gateway_downstream_connections_accept_paused_seconds_count{pod="gw-0",reason="connection_rate"}'))
    ok = a > 0 and abs(a - b) <= 1
    fails += not ok
    print(f"{'ok  ' if ok else 'FAIL'} extra count(accept_throttle)={a} count(accept_paused connection_rate)={b}")
print("RESULT", "FAIL" if fails else "PASS", f"({fails} failed)")
sys.exit(1 if fails else 0)
