# System map audit brief (give this to every auditor, with the placeholders filled)

Repo: {{REPO}}, branch {{BRANCH}} at {{SHA}}. Read-only for you: do not edit, check out, commit, install, or run test suites.
Current map data: {{WORK}}/current.json (keys: nodes{id:{id,name,oneLiner,tech,source}}, edges[{a,b,label,kind}], bands, flows[{id,title,steps[{node,text,source}]}]). Flat list: {{WORK}}/nodes.tsv. On a first build these are empty.
Bands (ids): people, edge, api, data, outside, bg, ship.
Node id prefixes: actor. surface. screen. edge. access. api. api.router. db. table. ext. worker. llm. ci. ops.
Edge kinds: request, job, data, outside.

Standard: code wins over docs. Every claim carries a real `path:line` you opened and read at this commit. No guessing: if unsure, leave it out or put it in open_questions. Plain words a founder can read; one-liners under 160 characters. No em or en dashes. No URLs, email addresses, secrets, region names or personal data.

What a node is: a real part someone would point at (a screen, a router, a table family, a service, a pipeline stage, a job, a gate), not every file. Each new node needs at least one edge. Flows have 6 to 12 steps, each on a node, in true request order, including the gate or refusal where one exists. Edge and flow node ids must exist in current.json or in your add_nodes.

## Output: three small files, never one big reply
A run that tried to return everything in one message timed out and lost all its work. So:
- Work in small steps. Write files as you go.
- `<prefix>.nodes.json` = {"fix_nodes":[],"remove_nodes":[],"add_nodes":[]}
- `<prefix>.edges.json` = {"remove_edges":[],"fix_edges":[],"add_edges":[]}
- `<prefix>.flows.json` = {"fix_flow_steps":[],"add_flows":[],"open_questions":[]}
- Keep each write under about 150 lines; continue in `<prefix>.nodes2.json`, `<prefix>.flows2.json` (one flow per write is fine).
- Read code with grep and small line ranges. Stop after about 40 to 80 tool calls with what you verified.

Entry shapes:
- fix_nodes: {"id","name"?,"oneLiner"?,"tech"?,"source":"path:line","reason"}
- remove_nodes: {"id","reason","source"}
- add_nodes: {"id":"prefix.slug","name","oneLiner","tech","source":"path:line","band","group_hint"}
- remove_edges: {"a","b","reason"}; fix_edges: {"a","b","label","reason"}
- add_edges: {"a","b","label":"2 to 5 words, verb first","kind","source":"path:line"}
- fix_flow_steps: {"flow","index","node","text","source","reason"}
- add_flows: {"id":"kebab-id","title","steps":[{"node","text":"one sentence","source":"path:line"}]}

Finish with a reply of at most 120 words: counts per section and the 3 most serious inaccuracies you found.
