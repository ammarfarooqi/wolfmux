class Wolfmux < Formula
  desc "Run a team of AI coding agents (Claude, Codex) in tmux panes and git worktrees"
  homepage "https://github.com/ammarfarooqi/wolfmux"
  url "https://github.com/ammarfarooqi/wolfmux/archive/refs/tags/v1.29.7.tar.gz"
  sha256 "6ef523fdc657294ba0a4a8e46e7988fbdbfb77bd38c47c2a5a46053a429b7abb"
  license "Apache-2.0"

  depends_on "jq"
  depends_on macos: :sonoma # its system sqlite3 (3.43) is above the 3.38 the task store needs
  depends_on "tmux"
  # git is also needed; Homebrew says it is always there (Xcode Command Line Tools).

  def install
    # Keep the whole tree in libexec: install.sh (the caveats line) copies it into the home folder.
    libexec.install Dir["*"]
    %w[teamctl claude-fable claude-glm codex-astra].each do |cmd|
      (bin/cmd).write <<~SH
        #!/bin/bash
        # Homebrew wrapper for #{cmd}. After the one-time install.sh it runs the copy install.sh
        # made in your home folder (the same code, config and state as a get.sh install).
        # Before that it runs the copy in the Homebrew folder.
        cmd=#{cmd}
        if [ -x "$HOME/bin/$cmd" ] && [ ! "$HOME/bin/$cmd" -ef "$0" ] && [ -r "$HOME/.config/wolfmux/lib/common.sh" ]; then
          have="$(/usr/bin/grep -m 1 '^WOLFMUX_VERSION=' "$HOME/.config/wolfmux/lib/common.sh" | /usr/bin/cut -d'"' -f 2)"
          if [ "$have" != "#{version}" ]; then
            echo "wolfmux: Homebrew has #{version}, your home folder has ${have:-an unknown version}. Run: bash #{opt_libexec}/install.sh" >&2
          fi
          exec "$HOME/bin/$cmd" "$@"
        fi
        echo "wolfmux: not set up in your home folder yet. Run once: bash #{opt_libexec}/install.sh" >&2
        export WOLFMUX_HOME="#{libexec}/config/wolfmux"
        exec "#{libexec}/bin/$cmd" "$@"
      SH
      chmod 0555, bin/cmd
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
