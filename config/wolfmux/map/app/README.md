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

## Touch ID in place of the word

With a key set up, preparing a list on the map opens the sheet, and the page shows "Confirm with Touch ID" in place of the
Terminal text. Without one, the page keeps the command and names **Set Up Touch ID…**. The word in a terminal always works.

- **Who decides.** `teamctl` makes the list, its text, a one-time number and its end (2 minutes), and checks a signature over all
  of them and the data folder with the enrolled public key. The app only shows the text and carries the signature. A
  number works for one try, good or bad. "The app says yes" would be worth nothing: every program of yours can say it.
- **The key** (`TouchKey.swift`) is made in the Secure Enclave with `.biometryCurrentSet`: a finger only, no password, no Watch, and
  a change of the fingerprints ends it. It is a file only this Mac's Secure Enclave can use, in `~/.wolfmux/map/touch`, not a
  keychain item, so the ad hoc signature is enough.
- **Set Up Touch ID…** opens Settings, Safety, Touch ID. A click there makes a key and shows its short name; then macOS asks for the
  administrator password in its own window, which the app never sees. One fixed command of system tools stores the public
  key as root in `/Library/Application Support/Wolfmux/touch-<user number>.json` (`TouchRootCommand` in `TouchSetup.swift`). `teamctl` takes the
  key from there only, and only when the file and its folders belong to root and nobody else can write them: no setting moves the
  place, and a key stored the old way in `~/.wolfmux` signs nothing (it only keeps the proof for protected settings on). The app compares what `teamctl` reads back with its own
  key and asks for one test touch. Replacing and removing go through the same window. Cancel changes nothing.
- **What this does not stop.** Another program of yours can raise the same macOS window. Type your password only for a window
  you just asked for.
- **The list** (`TouchSheet.swift`) is native text from `teamctl`. When the page has prepared a list the app only looks whether one
  waits. It asks for the finger only after a click on the button, which has no shortcut key. The button works only once the end of
  the list has been on screen, and the page can change nothing on an open sheet.
- **The page** (`AnswerAsk.swift`) may ask two things: can a touch be used, and please show the list. It names no list and no
  answer, and it hears nothing about the touch. After a press on its button the app also says why there is nothing to show.
- **Each answer is checked again.** `teamctl map touch answer` starts one process per answer and gives it the signed list and the
  signature on stdin. That process checks the signature itself and takes the project, the task or question and the text only
  from the signed list. So when a send stops in the middle, the rest can still be sent for about 10 minutes, and nothing else.
- **One touch, one setting.** The settings window asks `teamctl setting touch ask` for the change as text: the value before and
  after, for whom, and what it allows. The same key signs it, under a first line of its own, so a signature for a list is none for
  a setting. `teamctl setting touch answer` takes the setting, the values and the place from the signed text only, refuses when
  the value has changed since, and writes at the place where the terminal way writes. Once a key is set up, a caller
  without a role is no longer taken for you: these changes need your terminal or your finger.
- **One touch, the key of one provider.** `teamctl setting touch ask key` gets a sum over the provider, random digits and the key,
  and the signed text holds that sum, never the key. The key goes to `teamctl setting touch answer` on standard input, and from
  there to `/usr/bin/security` on standard input: it is in no argument, file, log or message. Another key than the confirmed one
  is refused, and so is an item that changed since it was shown. teamctl reads the item back before it says that it is stored.
- **One touch, one list.** Production, money, deleting and credentials stand alone. The words of an ask can raise its risk,
  never lower it. `teamctl` splits a list with such answers before it shows it, and the page follows the parts.
- **Not protected:** a program of the same user can copy the key's file and raise a prompt of its own, or change
  the store or the code of `teamctl`. It cannot change the stored key without an administrator password, and cannot sign without your finger. So the prompt and the list show the same code: never touch for a prompt
  you did not just ask for. Every list accepted by touch is kept in `answers.jsonl` with its code and text,
  and every change of a setting in the list that `teamctl setting touch log` prints.
- **Checks:** `tests/map-touch.sh` and `tests/settings-proof.sh` (software keys) and `tests/map-app-touch.sh` (the sheet off screen). Neither raises a prompt.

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
- The app takes the place of a map in the browser or in the background, of this or an older version, by itself: its
  server asks that one to stop (`map/stop`), waits for `server.lock` and serves. No process is signalled.
- Another open app is left alone. So is a map that does not stop within 5 seconds. Then the window has the button "Stop
  the old map and open", which starts the server with `--take-over`, and after that "Try again".
- `teamctl map --stop` ends either one.

## Links that leave the map

One kind only (`PullRequestLink.swift`): `https://github.com/OWNER/NAME/pull/N`, letter for letter, after a real click or
Return on a link of the page. It opens in the default browser. Every other address, and every script, frame, form or new
window, is cancelled, and the window never leaves its page. `map-check --links` has the list of refused addresses.

## The settings window

Cmd-comma opens a native window of its own (`SettingsWindow*.swift`), with plain system controls. Every size and every
word that does not come from `teamctl` is in `SettingsWindowLook.swift`, so a design can change without the rest.

- **Reading.** The rows come from `teamctl setting list --json` and the teams from `teamctl setting teams --json`. A row
  the app cannot read is left out and counted.
- **Writing.** One way only, `SettingsWriter`. The real one (`SettingsWindowTouchWriter.swift`) runs `teamctl setting touch
  ask`, shows the signed text, asks for one finger and hands the signature to `teamctl setting touch answer` on stdin.
  `teamctl` checks it and makes the change, and the app reads the value back. Without a sensor the sheet names the
  terminal command; there is no password way.
- **Touch.** Every change made in this window asks for one touch, and the row says just that. It is not the only way: a
  terminal can change the same settings, and an agent can change those that are not protected, the layout among them.
- **Not yet here:** the model of one agent shows as locked, and so does a provider's key: its row says "Key stored" or "No
  key" and offers no field and no button. `TouchSettings.canChange` decides that (`row.kind != .key`), and its `write` has no
  way to send a key yet, so turning keys on takes both. "Back to default" works for what counts for all teams;
  `teamctl` cannot take away a value of one team or project by touch.
- **Long questions.** A preset, or a value too long for a line, shows the whole signed text in a list. The button and the
  store both wait until its end was on screen: by scrolling, with Page Down or End, or with the VoiceOver action "Go to the
  end of the changes".
- **A typed key** leaves its field when it is sent, and when the section, the search or the window changes.
- **GitHub.** GitHub alerts are on by default. Settings shows the account reported by the Map for each repository as
  read-only text. **Use another account** sets an optional override for that repository. **Choose automatically** removes
  that override. Only you can change `WOLFMUX_MAP_GITHUB` and `WOLFMUX_MAP_GITHUB_LOGINS`.
- **The page** cannot open, read or drive this window.
- **Checks:** `tests/map-app-settings.sh`. `SETTINGS_PICTURES=<folder>` keeps the pictures, light and dark.

## Typing into agents

Settings (Cmd-comma) has the switch "Let me type into agents" in its Safety section. Turning it on asks once for Touch ID or the Mac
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

## One act with one touch

Everything else the Map may write goes one way (`docs/design/map-act.md`); all of it is switched off until it is reviewed.

- **The page** (`ActAsk.swift`) names one act, a project, a team and a wish, and hears one word. It brings no text to sign, no
  path and no signature. One request at a time; another one never covers or changes an open sheet.
- **The sheet** (`ActSheet.swift`) shows the whole text that is signed and its code, from `teamctl`. The button works only after
  the end of the text was on screen, 1.5 seconds after it came, and when every person at work in a team to end is ticked.
- **The app decides nothing.** `teamctl` checks the signature, the state and the limits again, and writes each act down before
  it is done. The signature is handed in once (`ActQuestion.swift`); what came of it is read from that record.

## Opening a terminal in the Mac app

When typing is off, opening a terminal asks for Touch ID or your Mac password once. After approving, you can open any
agent's terminal in the app until you turn typing off.

### Per-agent terminal access reserved for a future release

The separate flow has two options, "Read and type" and "Only read". The app's sheet asks for a touch for the selected agent.

- **What is signed:** the project, team and agent, read or type, the pane and its process, this run of the server, a
  number that counts once, and how long it lasts (`term_touch.py`). `touch.py` checks the signature.
- **What it opens:** that terminal, once. Another agent, a reload, or typing after "Only read" needs a new touch.
- **How it ends:** when you leave the terminal, with Lock, when the Mac's screen locks, the Mac sleeps or the app quits,
  when the agent's process changes, after 30 minutes without a key (typing), and after 1 hour at the latest.
- **Private screens stay closed.** A touch never opens the CTO lead's screen. The code and the switch still do.
- **Names** must fit one line of the sheet: at most 48 plain letters, digits or `._@+-`. With a longer project, team or
  agent name the touch is refused, and the code still works.
- **The page** can only ask (`TerminalAsk.swift`). The sheet and the prompt show what the server said, never the page's
  words. The page's word that a touch came opens nothing.
- **A pane that turns private** while its terminal is open can show or take keys for up to 5 seconds, until the server
  looks again. In the same way, output of a new process in the same pane can show for up to 5 seconds. The code and the
  switch have the same gap.
- **What it does not stop:** a program of your account can already type into an agent's pane with tmux, without the
  map. So this protects against faults in the page and against mistakes, and is no wall against a hostile program of the
  same account. Never touch the sensor for a prompt you did not just ask for.
- **Every opening** is in `teamctl map touch log`, with the agent and read or type.
- **By hand before a release:** a real touch to read, a real touch to type, and a screen lock while the prompt is open.
  The checks use a software key and never show a prompt.

## Checks

    bash tests/map-channel.sh        # the server's side, from the repository root
    bash tests/map-takeover.sh       # the app's server over an older map, also the one of the previous release
    bash tests/map-app.sh            # the app's command for real data, in a throwaway home; no window
    bash tests/map-app-settings.sh   # the settings window, off screen, and its changes with a software key
    bash tests/map-app-terminal.sh   # one terminal with one touch: the app's side, with a software key
    bash tests/map-term.sh           # live terminals, the server's side, with real tmux
    bash tests/map-standing.sh       # the switch "Let me type into agents"; no proof is asked for
    bash tests/map-release-app.sh    # the release build with same, newer, older and missing Wolfmux; no window
    bash tests/map-confirm.sh right  # the switch is never taken as your answer
    bash tests/map-two-servers.sh    # two servers on the same prepared lists
    ./build/map-check "build/Wolfmux Map.app/Contents/Resources" Checks/frames.js 60 build/map.png
    PLAYWRIGHT=<playwright/index.mjs> node Checks/chrome-frames.mjs "build/Wolfmux Map.app/Contents/Resources" 60

`map-check` runs the app's own window, page loader and channel outside every screen. It turns off WebKit's
"nobody can see this window" pause through a private switch; the app does not contain that switch.
