# homebrew-wolfmux

Homebrew tap for [Wolfmux](https://github.com/ammarfarooqi/wolfmux): run a team of AI coding agents
(Claude, Codex) in tmux panes and git worktrees.

```bash
brew install ammarfarooqi/wolfmux/wolfmux
bash "$(brew --prefix wolfmux)/libexec/install.sh"   # one-time setup in your home folder
teamctl doctor
```

Homebrew installs the commands (`teamctl`, `claude-fable`, `claude-glm`, `codex-astra`).
`install.sh` then sets up the launchers in `~/bin`, `~/.config/wolfmux`, the Claude permission
rules and a PATH block in `~/.zshrc` (it backs up what it changes). After that the brew commands
run that installed copy, so config and state are the same as a `get.sh` install.

The formula's `url` and `sha256` are those of the release tag tarball. To update it for a new
release, change both and run the `install` workflow.
