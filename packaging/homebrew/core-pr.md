# homebrew-core PR for wolfmux: NOT TO BE POSTED YET

Status 2026-12-18: **wolfmux does not meet the homebrew-core notability bar.** Do not open this PR now.

## The bar

From https://docs.brew.sh/Package-Acceptance-Policy:

- "A new package must demonstrate public interest beyond its author."
- "at least 30 forks, 30 watchers or 75 stars."
- "at least 90 forks, 90 watchers or 225 stars for a self-submission by the repository owner or by a commit author whose email address is at the package's `homepage`, `url` or `head` domain."
- "A code repository less than 30 days old is normally not eligible."
- "A new package must have a working livecheck so Homebrew can detect new versions: either a URL that livecheck can check by default or a livecheck block that does not use skip."
- "Software that does not meet the official criteria can generally be maintained in a third-party tap."

From https://docs.brew.sh/Acceptable-Formulae:

- "Upstream must identify the packaged version as stable and provide an immutable tag or release."
- "Sources must use an immutable release archive, tag or revision and downloaded archives must be verified with SHA-256."
- "Software that requires extensive manual pre-installation or post-installation steps is not suitable for `homebrew/core` unless those steps can be made reliable and safe."

## Numbers for ammarfarooqi/wolfmux (gh api, 2026-12-18)

| What | Now | Needed (self-submission, as Ammar owns the repo) |
|---|---|---|
| Stars | 7 | 225 |
| Forks | 0 | 90 |
| Watchers | 0 | 90 |

Only one of the three is needed. None is met. Repo age is about 89 days (created 2026-09-20), which is fine. The licence is Apache-2.0. There is no "repository-specific exception" we can point to. **Plain answer: it does not meet the bar. Use the tap (`brew install ammarfarooqi/wolfmux/wolfmux`) until the numbers change.** If someone other than Ammar submits it, the lower bar (75 stars, 30 forks or 30 watchers) applies, and 7 stars still does not reach it.

A second gap: the formula needs a one-time `install.sh` step for agent launchers and Claude settings in the user's home. Acceptable Formulae discourages post-install steps. The core-style formula (`packaging/homebrew/core/wolfmux.rb`) drops the caveats, so a user who installs from core would get the commands but not that setup.

## Homebrew's rule on AI-assisted PRs

From https://github.com/Homebrew/homebrew-core/blob/main/CONTRIBUTING.md (same text in https://docs.brew.sh/How-To-Open-a-Homebrew-Pull-Request; principles in https://docs.brew.sh/Responsible-AI-Usage):

- "You must disclose in the initial issue or pull request that you used AI/LLM and what tool/model/etc. you used."
- "You must review all AI/LLM generated code, prose, etc. content before you ask anyone in Homebrew to review it for you."
- "You must attribute every commit to at least one human author or `Co-authored-by` co-author; attribution to AI/LLM is only allowed alongside them."
- "You must answer all maintainer questions and pull request review comments yourself, without using AI/LLM."
- "Unless you are a maintainer, you may only have one AI-assisted/generated pull request open at a time."
- "If you reach the point where you feel unwilling or unable to do the above, please close your issue or pull request."

This formula and PR text were written with AI help, so the PR must say so. The human submitter must read it all and answer reviewers without AI.

## PR title

Homebrew's new-formula commit and PR title pattern (https://docs.brew.sh/How-To-Open-a-Homebrew-Pull-Request): `<NAME> <VERSION> (new formula)`.

```
wolfmux 1.29.6 (new formula)
```

## PR body

Verify the recorded sha256 (it is the v1.29.6 archive's; refresh it for a later release) and check the boxes only after they are true.

```markdown
Wolfmux runs a team of AI coding agents (Claude, Codex) in tmux panes and git worktrees. It is a bash command line tool (`teamctl`) with launchers for the agents. Source: https://github.com/ammarfarooqi/wolfmux. Licence: Apache-2.0. Latest tag: v1.29.6.

- [ ] Have you followed the guidelines for contributing?
- [ ] Have you ensured that your commits follow the commit style guide?
- [ ] Have you checked that there aren't other open pull requests for the same formula update/change?
- [ ] Have you built your formula locally with `HOMEBREW_NO_INSTALL_FROM_API=1 brew install --build-from-source wolfmux`?
- [ ] Is your test running fine `brew test wolfmux`?
- [ ] Does your build pass `brew audit --strict wolfmux` (after doing `HOMEBREW_NO_INSTALL_FROM_API=1 brew install --build-from-source wolfmux`)? If this is a new formula, does it pass `brew audit --new wolfmux`?

AI disclosure: the formula and this text were drafted with Claude (Anthropic, Sonnet 5.5) inside a Claude Code session. I have read all of it and checked it myself. Every commit has a human author (Ammar Farooqi). I will answer reviewer questions myself, without AI.

How I checked: audit, build from source and test ran green in GitHub Actions on a macOS runner (link: <run url>). I ran the same three commands on my own Mac: <paste result>.

Notability: I know the repo is under the self-submission bar (<stars> stars, <forks> forks, <watchers> watchers). <Reason for an exception, or close this PR.>
```

## What to do first

1. Wait for the numbers, or keep using the tap.
2. Verify the recorded digest (refresh it for a later release), and run the three commands on the human's own Mac before ticking the boxes.
3. A human opens the PR from their own fork. No AI-opened PR, and only one AI-assisted PR open at a time.
