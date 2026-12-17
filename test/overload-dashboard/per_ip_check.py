"""Check the per-IP limits on the Overload protection row: run its targets against Prometheus over the run and
compare with the expected table. Usage: per_ip_check.py <gateway.json> <ENFORCE|DRY_RUN> <ceil|rate> <start epoch> [prometheus url]"""
import json, sys, time, urllib.parse, urllib.request
dash, mode, case, start = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4])
prom = sys.argv[5] if len(sys.argv) > 5 else "http://localhost:19090"
CEIL, RATE = "max_connections_per_ip", "max_connection_creation_rate_per_ip"
# (panel, refId) -> expectation: "absent", "pos", "eq:N", with an optional label filter "label=value"
E = {
 ("ENFORCE", "ceil"): {("Limits active", "A"): "eq:2 scope=ip", ("Limits active", "E"): "absent",
                       ("Connections rejected (/s)", "A"): f"pos reason={CEIL}", ("Connections rejected (/s)", "B"): "absent"},
 ("DRY_RUN", "ceil"): {("Limits active", "E"): "eq:1 scope=ip", ("Limits active", "A"): "absent",
                       ("Connections rejected (/s)", "B"): f"pos reason={CEIL}"},
 ("ENFORCE", "rate"): {("Limits active", "B"): "eq:2 scope=ip", ("Limits active", "F"): "absent",
                       ("Connections rejected (/s)", "A"): f"pos reason={RATE}", ("Tracked IPs", "A"): "pos",
                       ("Connections over the rate (/s, dry run)", "B"): "absent"},
 ("DRY_RUN", "rate"): {("Limits active", "F"): "eq:1 scope=ip", ("Limits active", "B"): "absent",
                       ("Connections rejected (/s)", "B"): f"pos reason={RATE}", ("Tracked IPs", "A"): "pos",
                       ("Connections over the rate (/s, dry run)", "B"): "pos scope=ip"},
}[(mode, case)]
d = json.load(open(dash))
targets = {(p.get("title"), t["refId"]): t["expr"] for p in d["panels"] for t in p.get("targets", []) if "expr" in t}
fails = 0
for (title, ref), kind in E.items():
    if (title, ref) not in targets:
        print(f"FAIL target missing: {title!r} {ref}"); fails += 1; continue
    expr = targets[(title, ref)].replace("$job", "gw").replace("$pod", "gw-0").replace("$__rate_interval", "1m")
    url = f"{prom}/api/v1/query_range?" + urllib.parse.urlencode({"query": expr, "start": start, "end": int(time.time()), "step": 5})
    res = json.load(urllib.request.urlopen(url))["data"]["result"]
    want, _, filt = kind.partition(" ")
    if filt:
        k, v = filt.split("="); res = [s for s in res if s["metric"].get(k) == v]
    vals = [float(v) for s in res for _, v in s["values"] if v != "NaN"]
    mx = max(vals) if vals else None
    ok = {"absent": not res, "pos": mx is not None and mx > 0}.get(want)
    if ok is None: ok = mx is not None and abs(mx - float(want[3:])) < 1e-9
    fails += not ok
    labels = sorted({json.dumps({k: v for k, v in s["metric"].items() if k in ("scope", "reason", "listener")}) for s in res})
    print(f"{'ok  ' if ok else 'FAIL'} {title!r} {ref} want {kind!r} got max={mx} series={labels}")
print("RESULT", "FAIL" if fails else "PASS", f"({fails} failed)")
sys.exit(1 if fails else 0)
