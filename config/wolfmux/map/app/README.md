# Wolfmux Map for the Mac

A small Swift window around the map page. It needs only Apple's Command Line Tools:

    ./build.sh            # build/Wolfmux Map.app, signed ad hoc, nothing installed
    ./build.sh --check    # also build/map-check, the off-screen test
    ./build.sh --release <folder>   # the app for others, in an existing folder
                          # anything else is refused with 64, and nothing is built

Without `--release` this is a **trial build**: it shows your real agents, through the server inside the app. The About window names the
commit; "+ changes" means the files were not all committed. The same command builds it from any later commit.

## How the app reaches the server

1. The app makes a socket pair and starts the map server as its child, with one end as standard input.
2. For each request the app makes a fresh socket pair and passes the server one end of it (`SCM_RIGHTS`).
3. So there is no port, no socket file and no address file: nothing another program could look up and connect to.
4. **There is no key to get.** Holding the channel is the permission. The page sends an empty key header, and the app drops it.
5. The server moves the channel off standard input at once and marks it close-on-exec, so no command it runs inherits it.
6. The page loads from `wolfmux-map://app/`. The app answers that address itself and refuses every other address and frame.
7. The app writes the `Host`, `Origin` and `Sec-Fetch-Site` headers. The page can choose only `Content-Type`, the page token and the two terminal headers.
8. All other server checks still run: host, path, method, body size, and the page token for sending. The page's security policy is unchanged.
9. When the app ends, even in a crash, the channel closes and the server ends. The page's storage is in memory only; web inspection is off.
10. **Not protected:** the map does not protect against other programs that run under your account.

## The release build

`./build.sh --release <folder>` makes the app for others, for Apple silicon and Intel. `release.sh` packs it.

- **It starts only the installed Wolfmux**, with `ServerCommand.installed()`. The compiler leaves the trial start out
  (`WOLFMUX_RELEASE`), and the bundle holds no `server.py`, no `teamctl` and no library. `BuildMode.swift` puts a text
  in the program that names the build; `release.sh` refuses an app with the other one.
- **No installed Wolfmux, or one that does not fit:** the window says so in one line, with what to update. It never
  falls back to another copy.
- **A damaged Wolfmux.** Asked with `--app-interface`, a `server.py` that ran never ends with 0 or 1: a stop or a failure
  of its own is 5. So 0 or 1 means that Python did not get through its files, as after half an installation, and the
  window says to install Wolfmux again. Without Apple's Command Line Tools `/usr/bin/python3` ends with 1 too; then it
  asks for the tools. A missing page file is not noticed this way.
- **A server that hangs.** Without a first answer within 20 seconds the window says so in one line, and the app ends the
  process it started: SIGTERM, and SIGKILL after 5 seconds. Quitting does the same and waits for it. No other server is
  touched. If the app itself crashes, a healthy server ends with its line to the app; a hanging one stays.
- **Which versions fit.** The app and the server each hold one number, `ServerCommand.interface` and `APP_INTERFACE` in
  `server.py`. The app sends its number at the start. A server with an older number, or without one, asks for a newer
  Wolfmux; a server with a newer number asks for a newer app. Raise both when one side can no longer work with the
  other's older side. The version in the text is the one the app was built with, so an older Wolfmux with the same
  number opens too.
- **It needs a committed tree**, takes its version from `lib/common.sh`, and writes nothing into the checkout.
- **Signature.** Ad hoc too. Every check of it says that the bundle is intact, not who made it.

## The trial build

It is for our own builds, on a Mac whose installed Wolfmux has no map yet. So the app starts `ServerCommand.trial()`, which runs only what is inside
the app, all from one commit: `server.py` with its modules and the page, and `teamctl` with its library, because the
installed `teamctl` does not know what the map asks for.

- **It does not update.** A new Wolfmux on this Mac changes neither the server nor the `teamctl` in the app. Build it again.
- **Signature.** Before the start the app checks that every file in it is as it was signed, and else starts nothing.
  It shows that the bundle is intact, not who made it. It stops mistakes, not another program of the same account.
- **Next to the browser map.** Lock, stop file and scratch are in `~/.wolfmux/map-trial`, so opening and quitting leave
  the browser map and `prefix W` alone, and `teamctl map --stop` does not end the app. Only two things are shared, in
  `~/.wolfmux/map`: `coming.json`, which every server only reads, and the prepared lists in `commands/`. Servers from
  this commit on take a lock on that folder before they look or write (`tests/map-two-servers.sh`); an older one does not.
- **Store format.** `build.sh` stops when the store format here is not the one of the installed Wolfmux, or when it
  cannot read the installed one. It compares **only when it builds**. If the installed Wolfmux gets another format
  later, an app built before that is not checked again: do not open it, build it again.
- **When the server stops** by itself, the app writes the last lines of the server's errors (at most 8 KB) to
  `~/.wolfmux/map-trial/server-errors.log`, readable only by you, and names that file in the window; for one that never answered it writes the file, but the window does not name it. The server's own lines
  hold the kind of an error and the lines of code, never its text, so no message and no key.
- **Terminals.** The right to open them works as in the browser: the window shows a code and a command, and you type
  the code in your own terminal. The command runs the `teamctl` inside the app with `map terminal --trial`, and so reaches
  only the app's server, over `~/.wolfmux/map-trial/term.sock`. That server checks the terminal itself, with the
  `proof.sh` and library inside the app. The right is in the memory of this window and server: it ends with Lock or Quit,
  after 30 minutes without a key, after 8 hours, and when the Mac sleeps. After Reload the window has to ask again.
  The browser map has its own right: Lock in one map does **not** lock the other. Press Lock in both.
- **The notice at an unlock.** Look for it the first time: macOS can drop it without a word, and the app cannot tell. It
  belongs to Script Editor: System Settings, Notifications, Script Editor, Allow. The open state and Lock on the map show it too.
- **Confirming a list.** For a list prepared in the app, the command to type in a terminal runs the `teamctl` inside the
  app. The signature is checked when the app starts, not when that command runs.
- **Prompt.** With projects in `~/Documents`, macOS may ask once per build whether the app may read that folder. After a
  no, the changed files of those projects are missing. Sending still worked in a sandbox that blocks reading the
  project folder; the real macOS refusal is not tested.
- **It ends** when Wolfmux installs the map: then every build starts `installed()`, and `trial()` and `--trial` go away.

## The command for the installed server

It is `ServerCommand.installed()`. The release build calls it; the trial build does not. Tested with throwaway homes
(`tests/map-app.sh`, `tests/map-release-app.sh`).

- **Always the installed server.** It runs `~/.config/wolfmux/map/server.py`, with the page beside it, never the copy
  inside the app. An update of Wolfmux takes effect the next time the app opens. If that file or `~/bin/teamctl` is
  missing, or the installed server is too old to know this app, the app says so and starts nothing else.
- **Fixed paths.** `/usr/bin/python3 -E -s -B`, and a home folder read from the account, not from `HOME`.
- **Short environment.** `HOME`, `LANG` and a fixed `PATH` (the trial adds `WOLFMUX_HOME`, its own library); nothing else of the app's own environment goes on. Apple's
  `python3` is a launcher and adds `SDKROOT`, `CPATH`, `LIBRARY_PATH` and `MANPATH`. A custom `CLAUDE_CONFIG_DIR`,
  `CODEX_HOME` or `TMUX_TMPDIR` therefore does not reach the server.

One server runs per data folder:

- While the app is serving, `teamctl map` and `prefix W` say so, exit with 3 and leave it alone. They know it from
  `map/app.serving`, an empty file that counts only while `server.lock` is held, so a crash leaves nothing that matters.
- While the browser map is running, the app says that a map is already running and how to end it.
- `teamctl map --stop` ends either one.

## Typing into agents

Settings (Cmd-comma) has one switch, "Let me type into agents". Turning it on asks once for Touch ID or the Mac
password. After that no unlock is asked for in this app, until it is turned off. The browser map keeps its unlock.
A press on a locked agent screen asks the same question there and turns on the same switch; after a yes that screen
opens by itself.

- The server keeps the choice in `typing-right.json` in its private folder. It counts only for a server that a signed
  app started over its own channel, and only for the app at the place where the choice was made. That app's
  signature has to be whole and carry the identifier `dev.wolfmux.map`. It shows that the bundle is intact, not who
  made it. It stops mistakes, not another program of the same account.
- The right is never your answer. `teamctl map confirm`, `approve`, `deny` and a message in your name do not look at it:
  where they ask for proof of the person, they refuse the same way with the switch on and off
  (`tests/map-confirm.sh right`).
- The page cannot turn it on: the app marks its own requests on the channel, and the page cannot reach that mark.
- The page can only ask for the prompt (`TypingAsk.swift`). It gives no words and no name, and hears `on`, `cancelled`
  or `failed`. The app asks only after a real click, Return or Space in its front window in the last 2 seconds; each
  press counts once, and while a prompt is open, here or from the settings, a second question is refused.
- A successful proof counts as one act at the window, for the next screen that opens in the 5 seconds after it.
- A key goes on only while the map is the front window and a real key, click, scroll or paste reached it in the last
  10 seconds. Behind a locked screen no key goes on and the output stops.
- The CTO lead's screen closes after 30 minutes without a key.
- The switch does not protect against other programs that run under your account.

## Checks

    bash tests/map-channel.sh        # the server's side, from the repository root
    bash tests/map-app.sh            # the app's command for real data, in a throwaway home; no window
    bash tests/map-standing.sh       # the switch "Let me type into agents"; no proof is asked for
    bash tests/map-release-app.sh    # the release build with same, newer, older and missing Wolfmux; no window
    bash tests/map-confirm.sh right  # the switch is never taken as your answer
    bash tests/map-two-servers.sh    # two servers on the same prepared lists
    ./build/map-check "build/Wolfmux Map.app/Contents/Resources" Checks/frames.js 60 build/map.png
    PLAYWRIGHT=<playwright/index.mjs> node Checks/chrome-frames.mjs "build/Wolfmux Map.app/Contents/Resources" 60

`map-check` runs the app's own window, page loader and channel outside every screen. It turns off WebKit's
"nobody can see this window" pause through a private switch; the app does not contain that switch.
