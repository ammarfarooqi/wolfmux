# Claude Code skills shipped with Wolfmux

Optional skills for the Claude agents of a team. The installer does not install them yet: copy a folder into `~/.claude/skills/` and it is available from the next session.

```bash
cp -R claude/skills/system-map ~/.claude/skills/
```

| Skill | What it does |
|-------|--------------|
| `system-map` | Builds or refreshes one interactive system map of a codebase: every part as a node with its `path:line`, links, expandable groups and step-by-step flow playback. Audits the code in narrow parallel slices, merges the findings, checks every citation and opens the page in a headless browser. |
