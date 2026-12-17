"""Writes copies of the dashboard with one bug planted in each: the controls of query_check.sh, which must fail on them.
Usage: mutants.py <gateway.json> <output dir>"""
import copy, json, os, sys

# name -> (only the panel with this title, or None for every panel; text replacements in the target expressions)
MUTANTS = {
    "name": (None, [("gateway_downstream_connections_rejected_total", "gateway_downstream_connection_rejected_total")]),
    "sumpods": (None, [("sum by (pod, listener) (gateway_downstream_connections_active",
                        "sum by (listener) (gateway_downstream_connections_active")]),
    "increase": ("Accept paused (longest pause)", [
        ("max by (listener, reason) (max_over_time(gateway_downstream_connections_accept_paused_seconds_max",
         "sum by (listener, reason) (increase(gateway_downstream_connections_accept_paused_seconds_sum"),
        ("[$__rate_interval]))", "[$__interval]))")]),
    "holdfilter": ("Average hold by reason", [(', dry_run!="true"', "")]),
    "limitsall": ("Limits active", [(" > 0", "")]),
}

dashboard = json.load(open(sys.argv[1]))
for name, (title, replacements) in MUTANTS.items():
    d = copy.deepcopy(dashboard); changed = 0
    for p in d["panels"]:
        if title is not None and p.get("title") != title: continue
        for t in p.get("targets", []):
            if "expr" not in t: continue
            before = t["expr"]
            for old, new in replacements: t["expr"] = t["expr"].replace(old, new)
            changed += t["expr"] != before
    assert changed, f"the mutant {name} changed nothing"
    json.dump(d, open(os.path.join(sys.argv[2], f"{name}.json"), "w"))
