"""Read the dashboard as Grafana loaded it from the chart's ConfigMap (sidecar), resolve $job and $pod as Grafana does,
run every Overload protection target, print its series, labels and max, and check the ones the k3d.sh load must fill.
Usage: grafana_check.py <grafana url>"""
import base64, json, sys, time, urllib.parse, urllib.request
G = sys.argv[1]; AUTH = "Basic " + base64.b64encode(b"admin:admin").decode()
def req(path, body=None):
    r = urllib.request.Request(G + path, data=None if body is None else json.dumps(body).encode(),
                               headers={"Authorization": AUTH, "Content-Type": "application/json"})
    return json.load(urllib.request.urlopen(r))
fails = []
hits = [h for h in req("/api/search?query=" + urllib.parse.quote("Conduktor Gateway")) if h.get("type") == "dash-db"]
print("dashboards found:", [h["title"] for h in hits])
main = [h for h in hits if h["title"] == "Conduktor Gateway [overload-test/gw]"]
if not main: sys.exit("FAIL the chart's dashboard was not loaded by the Grafana sidecar\nRESULT FAIL")
d = req(f"/api/dashboards/uid/{main[0]['uid']}")["dashboard"]
ds = [x for x in req("/api/datasources") if x["type"] == "prometheus"][0]
tv = {v["name"]: v for v in d["templating"]["list"]}
job = tv["job"]["query"]
pods = req(f"/api/datasources/uid/{ds['uid']}/resources/api/v1/label/pod/values?" + urllib.parse.urlencode({"match[]": f'up{{job="{job}"}}'}))["data"]
print(f"datasource {ds['name']} uid={ds['uid']}; $job constant = {job!r}; $pod values = {pods}")
if len(pods) != 2: fails.append(f"$pod should list the 2 Gateway pods, got {pods}")
top = d["panels"]; r = next(i for i, p in enumerate(top) if p["type"] == "row" and p["title"] == "Overload protection")
panels = top[r + 1:next((j for j in range(r + 1, len(top)) if top[j]["type"] == "row"), len(top))]
# (panel, refId) -> (labels every series must have, check on the max): what ENFORCE with request rate limits and 3 producers fills
MUST = {("Mode", "B"): ({"pod"}, lambda m: m == 1), ("Limits active", "C"): ({"pod", "scope"}, lambda m: m == 2),
        ("Downstream connections", "A"): ({"listener", "pod"}, lambda m: m >= 1), ("Downstream connection rate", "A"): ({"listener", "pod"}, lambda m: m >= 0),
        ("Requests received (/s)", "A"): ({"pod"}, lambda m: m > 0), ("Connections rejected (/s)", "A"): ({"listener", "reason", "scope"}, lambda m: m >= 0),
        ("Connections held by a request rate", "A"): ({"scope"}, lambda m: m > 0), ("Average hold by reason", "A"): ({"reason"}, lambda m: m > 0),
        ("Resource use", "A"): (set(), lambda m: 0 < m <= 1), ("Resource use", "B"): (set(), lambda m: 0 < m <= 1), ("Resource use", "C"): (set(), lambda m: 0 < m <= 1)}
now = int(time.time() * 1000); empty = 0
for p in panels:
    for t in p.get("targets", []):
        e = t["expr"].replace("$job", job).replace("$pod", "(" + "|".join(pods) + ")").replace("$__rate_interval", "2m")
        res = req("/api/ds/query", {"from": str(now - 600000), "to": str(now), "queries": [{"refId": "A", "datasource": {"type": "prometheus", "uid": ds["uid"]},
              "expr": e, "instant": bool(t.get("instant")), "range": not t.get("instant"), "intervalMs": 30000, "maxDataPoints": 200}]})["results"]["A"]
        frames = [f for f in res.get("frames", []) if len(f["schema"]["fields"]) > 1]
        vals = [v for f in frames for v in f["data"]["values"][1] if v is not None]
        labels = [set((f["schema"]["fields"][1].get("labels") or {})) for f in frames]
        mx = max(vals) if vals else None
        empty += not frames
        print(f"{p['title'][:42]:42} {t['refId']} series={len(frames):2} max={mx!s:22.22} labels={sorted(set().union(*labels))} {res.get('error') or ''}")
        if (p["title"], t["refId"]) in MUST:
            need, ok = MUST[(p["title"], t["refId"])]
            if not frames or mx is None or not ok(mx) or any(not need <= l for l in labels):
                fails.append(f"{p['title']} {t['refId']}: max={mx}, labels={labels}, want labels {sorted(need)}")
print("targets with no series:", empty)
for f in fails: print("FAIL", f)
print("RESULT", "FAIL" if fails else "PASS")
sys.exit(1 if fails else 0)
