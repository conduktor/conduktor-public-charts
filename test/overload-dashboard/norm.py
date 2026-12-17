"""Normalise rendered manifests (yq -o=json -I0 lines on stdin): drop the dashboards ConfigMap, Secret data and checksum/* annotations (random per render)."""
import json, sys
def scrub(o):
    if isinstance(o, dict):
        return {k: scrub(v) for k, v in o.items() if not (isinstance(k, str) and k.startswith("checksum/"))}
    if isinstance(o, list): return [scrub(v) for v in o]
    return o
for line in sys.stdin:
    line = line.strip()
    if not line or line == "null": continue
    d = json.loads(line)
    if d.get("kind") == "ConfigMap" and d["metadata"]["name"].endswith("dashboards"): continue
    if d.get("kind") == "Secret": d.pop("data", None); d.pop("stringData", None)
    print(json.dumps(scrub(d), sort_keys=True))
