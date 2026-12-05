---
name: system-map
description: Build or refresh the interactive system map of a codebase - one HTML page with every part of the system as a node (actors, screens, gates, API routers, tables, outside services, background jobs, CI), links between them, expandable groups, hover tracing, click-for-detail with a file:line source, and step-by-step flow playback. Use this whenever the user asks for a system map, architecture map, system diagram, flow diagram, "how does X flow through the system", or says an existing map is outdated, inaccurate, or missing nodes or flows, even if they do not use the word "map". Also use it to add a single flow or part to an existing map.
---

# System map

One interactive page that shows how a product works end to end, where every part and every flow step cites the `path:line` it was read from. The owner reads it to understand the system and to brief others, so it has to be true: a map that is wrong in a few places is worse than no map, because nobody can tell which places.

The format is fixed and was chosen by the owner: ONE interactive map (hover to trace, click for detail, dashed groups that open, a flow menu with a player). Do not turn it into a course, a slide deck, or several pages.

## What is in this skill

- `assets/template/` - `index.html`, `app.js`, `style.css`: the page. It reads `window.MAP` from `data.js`. Replace `{{PRODUCT}}` in `index.html` on a first build.
- `scripts/build.py` - merges `src/base.json` with every `src/patches/out.*.json` into `data.js`, lays new parts into groups, and checks every `path:line` against the repo.
- `scripts/check_map.cjs` - opens the page headless, opens groups, steps through every flow, takes screenshots, reports page errors.
- `references/audit-brief.md` - the brief every auditor gets. Read it before dispatching; it defines the patch file format.

## Where the map lives

Ask once if unknown, then reuse. Prefer a folder outside the repo (for example under the user's Documents), so a refresh needs no branch or pull request. A map folder holds:

```
index.html  app.js  style.css   the page (from the template)
build.py                        copy of scripts/build.py, with this project's group rules
data.js                         generated, never edited by hand
src/base.json                   the last accepted map data
src/patches/out.<area>.*.json   audit findings merged on top of base
backup-<date>/                  the previous data.js and build.py
```

## Workflow

### 1. Take stock
Read the existing `data.js` (or note that there is none) and report the counts: nodes, edges, flows, and the commit it was built from. Compare with the repo: list route folders, API router files, migrations, worker job kinds, CI workflows. The gap between those lists and the node list tells you how much is missing and how to split the audit. Export the current data for the auditors as `current.json` and a flat `nodes.tsv` in a scratch folder.

### 2. Audit in narrow slices, in parallel
Dispatch several read-only auditors at once, each with `references/audit-brief.md` (placeholders filled) plus its own area and output prefix. Use the project's own agent roster if it has one; otherwise general-purpose agents. A split that worked for a full-stack web product:

1. Shell and access: actors, surfaces, route groups, middleware, gates, flags, sign-in routing, admin, organisation and mobile screens.
2. Product screens: one node per real screen, each linked to the API router it calls. Nodes and edges only.
3. User flows and pipeline: every API router file, every background job kind, and the end-to-end flows (screen to API to queue to worker to model to stored result).
4. Platform: tables grouped into families, auth, billing, queue and worker, scheduled jobs, outside services, CI and release.

Each auditor both re-verifies the existing nodes, edges and flow steps in its area and proposes additions. Tell auditors that another one owns the screen nodes and give them the screen ids to use in flows, otherwise two auditors invent different ids for the same screen.

Keep each slice small. An auditor asked to cover too much in one reply times out and returns nothing; the brief's rule about writing three small files as it goes exists because that happened.

### 3. Merge and build
Copy the auditors' files into `src/patches/`, copy `scripts/build.py` in (or keep the folder's own copy), then run:

```bash
python3 build.py <path to the repo>
```

It prints counts, skipped edges, orphans and problems. Work it down to zero problems and zero orphans:

- **Same thing, two ids**: add the pair to `ALIAS` in `build.py`.
- **Orphan node** (no edge): find the real caller in the code and add the edge in a small `src/patches/out.zlead.edges.json`, with its `path:line`. Do not delete a real part to make the number go away, and do not invent an edge.
- **Bad `path:line`**: open the file, find the right line, fix it in the patch.
- **Group rules**: `new_group()` and `SECTIONS` in `build.py` decide which dashed group a new part lands in. They are project specific: rewrite them for the project's own sidebar sections and router families. Aim for groups of 3 to 10.

The build refuses dashes, URLs, email addresses and region names in the data, because the map gets shared.

### 4. Check it in a browser
```bash
PW=<path to a playwright package> MAP=<map folder> OUT=<scratch folder> node check_map.cjs
```
`errs` must be empty and `flowsPlayed` must equal `flows`. Then look at the screenshots yourself: the resting map, and one flow playing. A new id prefix needs an icon in `ICONS` in `app.js`, or its nodes draw with a broken path.

### 5. Spot-check the claims
The file-and-line check only proves the citation exists, not that the sentence is true. Read a sample of the new and corrected claims against the code yourself, weighted toward anything surprising or anything about access, consent, billing or data. If an auditor reports that the product itself is missing a gate or does something unexpected, verify it in the code before repeating it, then tell the owner separately from the map: that is a product finding, not a map detail.

### 6. Report
Tell the owner, in this order: where the file is, before and after counts, what was missing and is now in, what was wrong and is now corrected, how it was checked and what was not checked, known gaps (flows asked for but not written, and why), and any product findings. Keep the old version in `backup-<date>/` and say so.

## Adding one flow or part
Skip the fan-out. Read the code path yourself, write one small patch file in `src/patches/` in the brief's format, build, run the browser check, and report the one change.

## Accepting a build as the new base
Once the owner is happy, the merged result can become the new base so patches do not pile up: write the built data (the object in `data.js`) to `src/base.json` and move the applied patch files into `backup-<date>/`. Only do this when asked or when starting the next refresh.
