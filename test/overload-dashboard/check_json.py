"""Static checks of the Overload protection row in charts/gateway/grafana-dashboards/gateway.json. Usage: check_json.py <gateway.json>"""
import json, sys
ROW = "Overload protection"
d = json.load(open(sys.argv[1]))
errors = []

def all_panels(ps):
    for p in ps:
        yield p
        yield from all_panels(p.get("panels", []))

ids = [p["id"] for p in all_panels(d["panels"])]
dups = sorted({i for i in ids if ids.count(i) > 1})
if dups: errors.append(f"duplicate panel ids: {dups}")

def overlaps(a, b):
    ga, gb = a["gridPos"], b["gridPos"]
    return ga["x"] < gb["x"] + gb["w"] and gb["x"] < ga["x"] + ga["w"] and ga["y"] < gb["y"] + gb["h"] and gb["y"] < ga["y"] + ga["h"]

top = d["panels"]
for i, a in enumerate(top):
    for b in top[i + 1:]:
        if overlaps(a, b): errors.append(f"overlap: {a['id']} {a.get('title')!r} / {b['id']} {b.get('title')!r}")

rows = [i for i, p in enumerate(top) if p["type"] == "row" and p.get("title") == ROW]
if len(rows) != 1:
    errors.append(f"expected one row {ROW!r}, found {len(rows)}")
else:
    start = rows[0]
    end = next((j for j in range(start + 1, len(top)) if top[j]["type"] == "row"), len(top))
    new = top[start + 1:end] + top[start].get("panels", [])
    if not new: errors.append("overload row has no panels")
    for p in new:
        if p.get("datasource") != {"type": "prometheus", "uid": "${datasource}"}: errors.append(f"panel {p['id']}: datasource {p.get('datasource')}")
        if not str(p.get("description", "")).startswith("Gateway 3.24 or later."): errors.append(f"panel {p['id']}: description must start 'Gateway 3.24 or later.'")
        if any(ord(c) > 127 for c in json.dumps(p, ensure_ascii=False)): errors.append(f"panel {p['id']}: non-ASCII text")
        for t in p.get("targets", []):
            if t.get("datasource") != {"type": "prometheus", "uid": "${datasource}"}: errors.append(f"panel {p['id']} {t['refId']}: target datasource")
            if 'job="$job"' not in t["expr"] or 'pod=~"$pod"' not in t["expr"]: errors.append(f"panel {p['id']} {t['refId']}: selector missing job/pod")
    by_title = {p.get("title"): p for p in new}
    for t in ("Downstream connection rate", "Downstream connections", "Requests received (/s)"):
        for tg in by_title.get(t, {}).get("targets", []):
            if "by (pod" not in tg["expr"]: errors.append(f"{t}: limits apply per pod, the query must group by pod")
    for t in ("Mode", "Limits active"):
        for tg in by_title.get(t, {}).get("targets", []):
            if not tg.get("instant") or tg.get("range"): errors.append(f"{t}: targets must be instant queries")
    for tg in by_title.get("Limits active", {}).get("targets", []):
        if "by (pod" not in tg["expr"] or "> 0" not in tg["expr"]: errors.append(f"Limits active {tg['refId']}: one series per pod, only while a limit acts")
    if "Limits active" not in by_title: errors.append("Limits active panel missing")
    print(f"overload row: {len(new)} panels, {sum(len(p.get('targets', [])) for p in new)} targets")

print(f"panels total {len(ids)}")
for e in errors: print("FAIL", e)
print("RESULT", "FAIL" if errors else "PASS")
sys.exit(1 if errors else 0)
