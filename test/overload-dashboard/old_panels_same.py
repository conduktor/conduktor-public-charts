"""Every panel of the base dashboard is unchanged in the head, except gridPos.y. Usage: old_panels_same.py <base.json> <head.json>"""
import copy, json, sys

def flat(ps):
    for p in ps:
        yield p
        yield from flat(p.get("panels", []))

def strip(p):
    q = copy.deepcopy(p); q.get("gridPos", {}).pop("y", None); q.pop("panels", None); return q

base_dash, head_dash = json.load(open(sys.argv[1])), json.load(open(sys.argv[2]))
base = {p["id"]: p for p in flat(base_dash["panels"])}
head = {p["id"]: p for p in flat(head_dash["panels"])}
errors = [f"panel {i} {p.get('title')!r} missing" for i, p in base.items() if i not in head]
errors += [f"panel {i} {p.get('title')!r} changed" for i, p in base.items() if i in head and strip(p) != strip(head[i])]
b = {k: v for k, v in base_dash.items() if k != "panels"}; h = {k: v for k, v in head_dash.items() if k != "panels"}
if b != h: errors.append("dashboard fields outside panels changed: " + ", ".join(k for k in set(b) | set(h) if b.get(k) != h.get(k)))
print(f"base panels {len(base)}, head panels {len(head)}")
for e in errors: print("FAIL", e)
print("RESULT", "FAIL" if errors else "PASS"); sys.exit(1 if errors else 0)
