class Wolfmux < Formula
  desc "Run a team of AI coding agents (Claude, Codex) in tmux panes and git worktrees"
  homepage "https://github.com/ammarfarooqi/wolfmux"
  url "https://github.com/ammarfarooqi/wolfmux/archive/refs/tags/v1.29.6.tar.gz"
  sha256 "TODO-after-tag" # the lead fills this in once the v1.29.6 tag exists
  license "MIT"

  livecheck do
    url :stable
    strategy :github_latest
  end

  depends_on "jq"
  depends_on :macos
  depends_on "sqlite" # the default task store needs sqlite3 3.38 or newer
  depends_on "tmux"
  # git is also needed; Homebrew says it is always there (Xcode Command Line Tools).

  def install
    # Keep the whole tree: teamctl finds its library at <bin>/../config/wolfmux.
    libexec.install Dir["*"]
    # The wrappers run libexec/bin/teamctl and point it at the library inside the keg.
    # State stays in the user's home (~/.wolfmux), never inside the prefix.
    env = { WOLFMUX_HOME: libexec/"config/wolfmux" }
    %w[teamctl claude-fable claude-glm codex-astra].each do |cmd|
      (bin/cmd).write_env_script libexec/"bin"/cmd, env
    end
  end

  def caveats
    <<~EOS
      Homebrew only installs the commands. Wolfmux also needs a one-time setup in your
      home folder (agent launchers in ~/bin, ~/.config/wolfmux, Claude permission rules
      in ~/.claude/settings.json, a PATH block in ~/.zshrc; it backs up what it changes):

        bash #{opt_libexec}/install.sh

      Then run `teamctl doctor` to check your machine.
    EOS
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/teamctl --version")
    %w[claude-fable claude-glm codex-astra].each { |cmd| assert_path_exists bin/cmd }
  end
end
