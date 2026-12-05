#!/usr/bin/env python3
"""Generate data.js from src/base.json (the 3 Dec map) plus the audit patches in src/patches/*.json.
Run: python3 build.py   (from this folder; pass the repo path as argv[1] to check every path:line)"""
import glob, json, os, pathlib, re, sys

HERE = pathlib.Path(__file__).resolve().parent
REPO = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else None

ALIAS = {
    "screen.letter-studio": "screen.letters", "screen.job-board": "screen.board", "screen.tailor-apply": "screen.tailor",
    "screen.interview-prep": "screen.prep", "surface.onboarding": "screen.onboarding", "surface.notifications": "screen.notifications",
}
A = lambda i: ALIAS.get(i, i)

def G(gid, name, *members):
    return {"id": "g:" + gid, "name": name, "members": list(members)}

# New groups per band: (group id, title, predicate on node id). First match wins; order is the column order.
# Screen groups: section title -> screen slugs (the part after "screen."). Fill this from the product's own sidebar.
SECTIONS = {}
def screen_group(nid):
    slug = nid.split(".", 1)[1]
    for i, (name, slugs) in enumerate(SECTIONS.items()):
        if slug in slugs:
            return ("screens%d" % i, "Screens: " + name)
    return ("screens9", "Screens")

def new_group(band, nid, n):
    hint = n.get("group_hint", "")
    if nid.startswith("screen."):
        return screen_group(nid)
    if band == "people":
        if "admin" in nid: return ("adminscreens", "Admin screens")
        if "extension" in nid: return ("extparts", "Extension parts")
        if "mobile" in nid: return ("mobileparts", "Mobile screens")
        if "org" in nid or "workspace" in nid: return ("orgparts", "Organisation screens")
        return ("shellparts", "Shell and entry")
    if band == "edge":
        return ("edgeparts", "More edge and access parts")
    if band == "api":
        if nid.startswith("api.router."):
            key = hint.replace("api.router.", "")
            names = {}  # router family -> group title, e.g. {"jobs": "Jobs and tracking routers"}
            return ("r-" + key, names[key]) if key in names else ("r-more", "More routers")
        if "webhook" in nid or "billing" in nid: return ("hooksbilling", "Billing and webhooks")
        return ("apicore", "More API parts")
    if band == "data":
        return ("tables2", "More table families") if nid.startswith("table.") else ("dbaccess2", "Database roles")
    if band == "bg":
        return ("stages2", "More pipeline stages") if nid.startswith("llm.") else ("jobs2", "Scheduled and system jobs")
    return ("ship2", "More CI and ops")

def patches():
    out = {}
    for f in sorted(glob.glob(str(HERE / "src/patches/out.*.json"))):
        for k, v in json.loads(pathlib.Path(f).read_text()).items():
            out.setdefault(k, []).extend(v)
    return out

def kind(a, b, given=None):
    if given in ("request", "job", "data", "outside"): return given
    if b.startswith("ext."): return "outside"
    if b.startswith("worker.") or "db.queue" in (a, b): return "job"
    if b.startswith(("db.", "table.")): return "data"
    return "request"

def check_source(src, where, problems):
    if not REPO: return
    for part in src.split(";"):
        m = re.match(r"\s*([^:\s]+):(\d+)", part)
        if not m: problems.append(f"{where}: no path:line in {part!r}"); continue
        p = REPO / m.group(1)
        if not p.exists(): problems.append(f"{where}: missing file {m.group(1)}"); continue
        if int(m.group(2)) > sum(1 for _ in p.open(errors="ignore")): problems.append(f"{where}: line past end {part.strip()}")

def clean(t):
    return t.replace("—", ", ").replace("–", "-") if isinstance(t, str) else t

def main():
    base = json.loads((HERE / "src/base.json").read_text())
    P = patches()
    nodes, bands = base["nodes"], base["bands"]
    for f in P.get("fix_nodes", []):
        n = nodes.get(A(f["id"]))
        if n:
            for k in ("name", "oneLiner", "tech", "source"):
                if f.get(k): n[k] = f[k]
    band_of = {}
    for n in P.get("add_nodes", []):
        nid = A(n["id"])
        if nid in nodes: continue
        nodes[nid] = {"id": nid, **{k: n[k] for k in ("name", "oneLiner", "tech", "source")}}
        band_of[nid] = (n["band"], n)
    for b in bands:
        groups = {}
        for nid, (band, n) in band_of.items():
            if band == b["id"]:
                gid, title = new_group(band, nid, n)
                groups.setdefault(gid, G(gid, title))["members"].append(nid)
        new = [groups[k] for k in sorted(groups)]
        for i in range(0, len(new), 4):  # at most four groups per added column
            b["cols"].append(new[i:i + 4])
    edges = {(e["a"], e["b"]): e for e in base["edges"]}
    for e in P.get("remove_edges", []): edges.pop((A(e["a"]), A(e["b"])), None)
    for e in P.get("fix_edges", []):
        if (A(e["a"]), A(e["b"])) in edges: edges[(A(e["a"]), A(e["b"]))]["label"] = e["label"]
    skipped = []
    for e in P.get("add_edges", []):
        a, b = A(e["a"]), A(e["b"])
        if a not in nodes or b not in nodes or a == b: skipped.append(f"{a} -> {b}"); continue
        edges.setdefault((a, b), {"a": a, "b": b, "label": e["label"], "kind": kind(a, b, e.get("kind"))})
    flows = {f["id"]: f for f in base["flows"]}
    for s in P.get("fix_flow_steps", []):
        f = flows.get(s["flow"])
        if f and 0 <= s["index"] < len(f["steps"]):
            f["steps"][s["index"]] = {"node": A(s.get("node") or f["steps"][s["index"]]["node"]), "text": s["text"], "source": s["source"]}
    for f in P.get("add_flows", []):
        flows[f["id"]] = {"id": f["id"], "title": f["title"], "steps": [{"node": A(s["node"]), "text": s["text"], "source": s["source"]} for s in f["steps"]]}
    problems = []
    for f in flows.values():
        for s in f["steps"]:
            if s["node"] not in nodes: problems.append(f"flow {f['id']}: unknown node {s['node']}")
            check_source(s["source"], "flow " + f["id"], problems)
    for n in nodes.values(): check_source(n["source"], "node " + n["id"], problems)
    linked = {x for k in edges for x in k}
    orphans = sorted(set(nodes) - linked)
    notes = dict(base.get("notes", {}))
    notes["Open questions"] = list(notes.get("Open questions", [])) + P.get("open_questions", [])
    data = {"nodes": nodes, "edges": list(edges.values()), "bands": bands, "backbone": base["backbone"], "flows": list(flows.values()), "notes": notes}
    text = clean(json.dumps(data, ensure_ascii=False, indent=1)).replace("</", "<\\/")
    banned = re.compile("[–—]|\\bhnd1\\b|ap-northeast|Tokyo|\\.stripe\\.com|\\.vercel\\.app|https?://|[\\w.+-]+@[\\w-]+\\.\\w{2,}")
    for hit in banned.finditer(text): problems.append("banned text: " + text[max(0, hit.start() - 60):hit.end() + 20].replace("\n", " "))
    (HERE / "data.js").write_text("// Generated by build.py. Do not edit.\nwindow.MAP = " + text + ";\n")
    print(f"data.js: {len(nodes)} nodes, {len(edges)} edges, {len(flows)} flows; skipped edges {len(skipped)}; orphans {len(orphans)}")
    for x in skipped[:20]: print("  skipped edge", x)
    for x in orphans[:20]: print("  orphan", x)
    for x in problems[:40]: print("  PROBLEM", x)
    print("problems:", len(problems))

if __name__ == "__main__":
    main()
