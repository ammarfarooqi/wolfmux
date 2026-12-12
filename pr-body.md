Draft PR: Wolfmux positioning (wording, README first screen, site, demo script)

What this changes
- One place for the public wording: docs/wording.md (tagline, GitHub description, three-sentence opening). The README first screen and the site copy it from there.
- README: a short first screen (what it is, who it is for, a demo recording slot, install in three lines, links). The long reference stays below. Nothing was removed.
- Site (site/): title, meta tags, JSON-LD, home page headline, footer and a "Built by" creator line all read site/positioning.mjs.
- No tmux in any headline, tagline, description, title, footer or first screen. tmux stays where it is a real fact: the requirements table, commands that run tmux, error causes, guard rules. Every hit in the site wiki was sorted and is listed in the inventory file (round 2 section).
- Quick start and install pages: the plan-only path comes first. No provider key looks required. The Z.ai key is now an optional last step. Billing wording: plans by default, metered providers opt-in.
- bin/teamctl help banner is now: "teamctl — run your AI engineering team: panes, models, worktrees, tasks and mail". Wording only, no behaviour change.
- docs/demo-script.md: a 60-second shot list and words. Recording is done by the owner.

Local test results (run on this branch, not in CI)
1. bash tests/docs.sh
   result: 37 passed, 0 failed
2. cd site && npm ci && npm run build && node --test test/*.mjs
   build: built 76 pages (v1.29.6) into dist
   node tests: 10 tests, 10 pass, 0 fail
3. The help banner test: the last check of tests/docs.sh, "the teamctl help banner states what teamctl is for and does not lead with tmux". It passes (it is one of the 37). Before this round no test covered the banner text. As a check that it can fail, I put the old bin/teamctl from release/v1.29.6 back: the test then failed (36 passed, 1 failed). Then I restored the new file.

Why no CI checks ran
This repository has no .github/workflows folder. The only workflow file is site/deploy/pages.workflow.yml. It is a template that is not active here. Its header says it must be copied to .github/workflows/pages.yml to run. It would trigger on a push to main (paths under site/, docs/ and a few config files) and on a manual run. It never runs on a pull request. So no checks are attached to this PR.

Settings changes NOT in this PR, waiting for Ammar
These are repository settings, not files. They are not done.
(a) Repo description. Replace the current text with the one in docs/wording.md (178 characters):
    Wolfmux runs AI engineering teams: a lead and workers with tasks, mail, isolated worktrees, review gates, team memory and a dashboard, across many projects, on any mix of models.
(b) Repo topics (proposed; there are none today):
    ai-agents, multi-agent, claude-code, codex, ai-engineering, agent-orchestration, git-worktrees, code-review, developer-tools, macos, wolfmux
    No tmux topic.
(c) Social preview picture. Re-render it without the "bypass permissions" line and without tmux text. The current picture (site/assets/img/og.png and the GitHub social preview) shows "a pack of agents in tmux". The new picture should show the tagline from docs/wording.md. Uploading it is a repo setting, so it waits.

Not done, on purpose: no merge, no site deploy, no release or tag, no post anywhere.
