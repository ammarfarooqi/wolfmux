#!/usr/bin/env python3
"""test-live.py: test demo/live.sh with STUBS only. Standard library only.

    python3 demo/test-live.py [case or group ...]   groups: launch stop signals runs refuse. All chosen cases run at the same
    time, each in its own folder; no argument = all. Several groups may be run in separate processes at once.

Nothing real is started. Each case gets a throwaway folder with a stub `teamctl` and a stub `tmux`
first on PATH, a fake HOME, a stub recorder and a stub for every call it logs. The stubs refuse any
tmux socket except 'demo' (and a read of `show-options` on 'wolfmux'). After every case the log is
checked: every `destroy` ran in the sample folder (exactly <demo>/appN), no call reached another
tmux server, only the sample folder's calls carry WOLFMUX_TMUX_SOCKET, and no WOLFMUX_ROOT / TMUX /
TEAM_ROLE / BEADS_DIR value reached any call even though the test sets them.
Time limits are shortened here, through the DEMO_* variables, and only here.
"""
import select, fcntl, pty, termios, json, os, shutil, signal, subprocess, sys, tempfile, threading, time

HERE = os.path.dirname(os.path.abspath(__file__))
WORD = "zzprivatezz"

STUB_TEAMCTL = r'''#!/usr/bin/env python3
import os, sys, json, sqlite3, time, subprocess
S = os.environ["STUB_DIR"]; modes = set(os.environ.get("STUB_MODE", "").split(","))
cwd = os.getcwd(); a = sys.argv[1:]; base = os.path.basename(cwd)
sample = base.startswith("app") and os.path.basename(os.path.dirname(os.path.dirname(cwd))) == "demo"
env = {k: os.environ[k] for k in os.environ if k.startswith(("WOLFMUX", "TEAM", "BEADS", "TMUX"))}
open(S + "/calls.log", "a").write(json.dumps({"tool": "teamctl", "cwd": cwd, "args": a, "env": env}) + "\n")
# like the real teamctl: these commands are for a human at a terminal; the tty must be the script's own
if sample and (a[:1] in (["start"], ["spawn"], ["destroy"]) or a[:2] == ["policy", "preset"]):
    try:
        if os.path.exists(S + "/tty-gone"): raise OSError("terminal closed")   # macOS lets /dev/tty open after the master closed: say so by file
        os.close(os.open("/dev/tty", os.O_RDWR))
        mine = subprocess.run(["ps", "-o", "tty=", "-p", str(os.getpid())], capture_output=True, text=True).stdout.strip()
        want = os.path.basename(open(S + "/tty").read().strip())
        if mine != want: raise OSError("other tty %s, not %s" % (mine, want))
    except OSError as e:
        sys.stderr.write("teamctl: refused: not a human terminal (%s)\n" % e); sys.exit(77)
import hashlib
def sdir(c): return os.path.join(os.environ["HOME"], ".wolfmux/state", os.path.basename(c) + "-" + hashlib.md5(c.encode()).hexdigest()[:6])
import subprocess
def child():
    ch = subprocess.Popen(["sleep", "30"])
    open(S + "/pids", "a").write("%d\n%d\n" % (os.getpid(), ch.pid))
def mark(): open(S + "/started-" + base, "w").write(cwd); open(S + "/panes", "w").close()
def db():
    d = sdir(cwd); os.makedirs(d, exist_ok=True)
    c = sqlite3.connect(d + "/store.db")
    c.execute("create table if not exists task(id text, status text, accepted_by text)")
    c.execute("create table if not exists check_run(id integer primary key autoincrement, task_id text, kind text, passed int)")
    c.commit(); c.close()
if a[:2] == ["teams", "--json"]:
    if not sample: print(json.dumps({"teams": [{"team": "other", "session": "team-other"}]}))
    elif os.path.exists(S + "/started-" + base):
        print(json.dumps({"teams": [{"team": base, "session": "team-other-name" if "wrongsession" in modes else "team-" + base}]}))
    else: print(json.dumps({"teams": []}))
elif a[:2] == ["status", "--json"]:
    if "slowread" in modes and sample and sum(1 for l in open(S + "/calls.log") if '"args": ["status"' in l and cwd in l) == 2: time.sleep(7)   # the 2nd status call (the first read before destroy) is slow
    print(json.dumps({"project": {"root": "/nonexistent/other" if "wrongroot" in modes else cwd}, "agents": [{"role": "lead", "workdir": cwd, "repo": ""}, {"role": "worker", "workdir": "/nonexistent/foreign-work" if "foreignwork" in modes else os.environ["HOME"] + "/.wolfmux/worktrees/" + base + "-abc123/worker-1", "repo": ""}]}))
elif a[:1] == ["policy"]:
    if a[1:2] == ["preset"] and "hangpreset" in modes: child(); time.sleep(30); sys.exit(0)
    print("policy-v1")
elif a[:1] == ["start"]:
    if "failstart" in modes: mark(); db(); sys.exit(1)
    if "hangstart" in modes: mark(); db(); child(); time.sleep(30); sys.exit(0)
    mark(); db()
elif a[:1] == ["spawn"]:
    if "failspawn" in modes: sys.exit(1)
    if "hangspawn" in modes: child(); time.sleep(30); sys.exit(0)
elif a[:1] == ["destroy"]:
    if "hangdestroy" in modes: child(); time.sleep(30); sys.exit(0)
    if "faildestroy" in modes: sys.exit(1)
    try: os.remove(S + "/started-" + base)
    except OSError: pass
else: sys.exit(2)
'''

STUB_TMUX = r'''#!/usr/bin/env python3
import os, sys, json, subprocess
S = os.environ["STUB_DIR"]; modes = set(os.environ.get("STUB_MODE", "").split(","))
a = sys.argv[1:]; sock = a[1] if a[:1] == ["-L"] and len(a) > 1 else None; rest = a[2:] if sock else a
open(S + "/calls.log", "a").write(json.dumps({"tool": "tmux", "sock": sock, "args": rest}) + "\n")
cmd = rest[0] if rest else ""
if sock != "demo" and not (sock == "wolfmux" and cmd == "show-options"):
    open(S + "/violation", "a").write(" ".join(a) + "\n"); sys.exit(99)
up = os.path.exists(S + "/panes")
if cmd == "show-options": print("opts")
elif cmd == "list-sessions": sys.exit(0 if (up or "serverup" in modes) else 1)
elif cmd == "list-panes":
    if not up: sys.exit(1)
    if "-F" in rest: print("%1|lead\n%2|worker")
elif cmd == "display-message": print("@1")
elif cmd == "capture-pane": print("Welcome" if "noready" in modes else "Welcome\n? for shortcuts")
elif cmd == "send-keys":
    if "-l" in rest and "nosuccess" not in modes:
        started = [open(S + "/" + f).read() for f in os.listdir(S) if f.startswith("started-")]
        if started:
            import hashlib
            cw = started[0]; d = os.path.join(os.environ["HOME"], ".wolfmux/state", os.path.basename(cw) + "-" + hashlib.md5(cw.encode()).hexdigest()[:6])
            code = ("import sqlite3,time;time.sleep(1);"
                    "c=sqlite3.connect(%r);" % (d + "/store.db") +
                    "c.execute(\"insert into task values('t1','closed','%s')\");" % ("" if "emptyaccept" in modes else "lead") +
                    ("" if "nofail" in modes else "c.execute(\"insert into check_run(task_id,kind,passed) values('t1','verify',0)\");") +
                    "c.execute(\"insert into check_run(task_id,kind,passed) values('t1','verify',1)\");c.commit()")
            subprocess.Popen([sys.executable, "-c", code], start_new_session=True)
elif cmd == "kill-server":
    try: os.remove(S + "/panes")
    except OSError: pass
'''

STUB_RECORD = r'''#!/usr/bin/env python3
import os, sys, json, time, signal
out = sys.argv[1]; modes = set(os.environ.get("STUB_MODE", "").split(","))
signal.signal(signal.SIGTERM, signal.SIG_IGN if "stubborn" in modes else (lambda *a: sys.exit(0)))
f = open(out, "w")
if "emptycast" not in modes:
    f.write(json.dumps({"version": 2, "width": 100, "height": 32}) + "\n"); f.flush()
    text = "hello from the sample\r\n" + ("%s\r\n" % os.environ.get("STUB_WORD", "") if "leak" in modes else "")
    f.write(json.dumps([0.5, "o", text]) + "\n"); f.flush()
while True: time.sleep(0.2)
'''


class Case:
    def __init__(self, name, modes="", env=None, flags=(), limits=None, signal_at=None, sig=None, expect_rc=None, second=None, group="", second_sig=None, signal_ms=None, signal_log=None):
        self.second_sig = second_sig; self.signal_ms = signal_ms; self.signal_log = signal_log
        self.name, self.modes, self.env, self.flags = name, modes, env or {}, list(flags)
        self.limits, self.signal_at, self.sig, self.expect_rc = limits or {}, signal_at, sig, expect_rc
        self.second, self.group, self.out2, self.rc2 = second, group, "", None
        self.fails = []

    def check(self, ok, msg):
        if not ok: self.fails.append(msg)


def run_case(c):
    t = os.path.realpath(tempfile.mkdtemp(prefix="tl", dir="/tmp"))
    c.t = t
    for d in ("bin", "home", "code", "start", "stub"): os.makedirs(os.path.join(t, d))
    for n, body in (("teamctl", STUB_TEAMCTL), ("tmux", STUB_TMUX)):
        p = os.path.join(t, "bin", n); open(p, "w").write(body); os.chmod(p, 0o755)
    code = os.path.join(t, "code")
    shutil.copy(os.path.join(HERE, "live.sh"), code); shutil.copy(os.path.join(HERE, "leakcheck.py"), code)
    shutil.copy(os.path.join(HERE, "viewer.sh"), code); shutil.copytree(os.path.join(HERE, "sample"), os.path.join(code, "sample"))
    open(os.path.join(code, "record.py"), "w").write(STUB_RECORD)
    if c.name == "real-recorder-stubborn-viewer":   # the real record.py with a viewer that ignores HUP and TERM
        shutil.copy(os.path.join(HERE, "record.py"), code)
        open(os.path.join(code, "viewer.sh"), "w").write('#!/bin/bash\ntrap "" HUP TERM\necho $$ > "$STUB_DIR/viewer.pid"\nwhile :; do echo working; sleep 0.2; done\n')
    open(os.path.join(t, "words.txt"), "w").write(WORD + "\n")
    open(os.path.join(t, "oplib.sh"), "w").write('operator_is_human() { case ",$STUB_MODE," in *,nothuman,*) return 1;; esac; return 0; }\n')
    D = os.path.join(t, "demo"); S = os.path.join(t, "stub")
    if c.name == "foreign-folder":
        os.makedirs(os.path.join(D, "L0", "app1"))
    if c.name == "launch-folder-exists":
        os.makedirs(os.path.join(D, "L1"))
    env = {"PATH": os.path.join(t, "bin") + ":" + os.environ["PATH"], "HOME": os.path.join(t, "home"),
           "STUB_DIR": S, "STUB_MODE": c.modes, "STUB_WORD": WORD, "LEAKWORDS_FILE": os.path.join(t, "words.txt"),
           "DEMO_DIR": D, "DEMO_RUN_LIMIT": "4", "DEMO_START_LIMIT": "3", "DEMO_END_LIMIT": "3", "DEMO_POLL": "1",
           "DEMO_NEED_GB": "0", "DEMO_OPLIB": os.path.join(t, "oplib.sh"), "DEMO_TEST": "1", "TERM": "dumb", "DEMO_LAUNCH_ID": "L1",
           # values that must never reach a call (the script unsets them):
           "WOLFMUX_ROOT": "/nonexistent/real-project", "WOLFMUX_DATA": "/nonexistent/data",
           "TMUX_PANE": "%9", "GIT_DIR": "/nonexistent/gitdir", "GIT_WORK_TREE": "/nonexistent/work", "TEAM_ROLE": "lead", "BEADS_DIR": "/nonexistent/beads", "BEADS_ACTOR": "lead"}
    env.update({k: str(v) for k, v in c.limits.items()}); env.update(c.env)
    def launch(modes, lid):
        env["STUB_MODE"] = modes; env["DEMO_LAUNCH_ID"] = lid
        master, slave = pty.openpty()   # the script runs on a real terminal, as for Ammar: the stub teamctl refuses (exit 77) without it
        open(os.path.join(S, "tty"), "w").write(os.ttyname(slave))
        def ctty():
            os.setsid(); fcntl.ioctl(0, termios.TIOCSCTTY, 0)
            for sg in (signal.SIGINT, signal.SIGHUP, signal.SIGTERM, signal.SIGPIPE): signal.signal(sg, signal.SIG_DFL)
        p = subprocess.Popen(["/bin/bash"] + (["-x"] if os.environ.get("TL_DEBUG") == "2" else []) + [os.path.join(code, "live.sh")] + c.flags, cwd=os.path.join(t, "start"), env=env,
                             stdin=slave, stdout=slave, stderr=slave, preexec_fn=ctty)
        os.close(slave)
        lines, lock, closing = [], threading.Lock(), []
        def reader():
            buf = b""
            while not closing:
                if not select.select([master], [], [], 0.2)[0]: continue
                try: d = os.read(master, 4096)
                except OSError: break
                if not d: break
                buf += d
                while b"\n" in buf:
                    l, buf = buf.split(b"\n", 1)
                    with lock: lines.append(l.decode("utf-8", "replace").replace("\r", "") + "\n")
            if buf:
                with lock: lines.append(buf.decode("utf-8", "replace"))
        th = threading.Thread(target=reader, daemon=True); th.start()
        try: os.write(master, b"\n")   # Enter
        except OSError: pass   # the script already ended (it refused) before it read Enter: nothing to type
        t0, sent = time.time(), False
        while p.poll() is None and time.time() - t0 < 240:
            if c.signal_log and not sent:   # a signal a few ms after the stub logged this teamctl call (so the call is surely forked)
                lp = os.path.join(S, "calls.log")
                if os.path.exists(lp) and any(c.signal_log in l and "/app" in l for l in open(lp)):
                    time.sleep((c.signal_ms or 0) / 1000.0); os.kill(p.pid, c.sig); sent = True
            if c.signal_at and not sent:
                with lock: seen = any(c.signal_at in l for l in lines)
                if seen:
                    time.sleep(1.0 if c.signal_at != "recording to" else 0.5)
                    if c.sig == "close":   # the terminal goes away: the kernel sends HUP to the script
                        closing.append(1); open(os.path.join(S, "tty-gone"), "w").close(); time.sleep(0.5); os.close(master); sent = True
                    else: os.kill(p.pid, c.sig); sent = True
                    if c.second_sig: time.sleep(0.7); os.kill(p.pid, c.second_sig)
            time.sleep(0.2)
        timed_out = p.poll() is None
        try: os.killpg(p.pid, signal.SIGKILL)   # a hung stub child may remain: always clean up
        except OSError: pass
        th.join(3); rc = p.wait(); print(c.name, "rc", rc) if os.environ.get("TL_DEBUG") else None
        out = "".join(lines)
        pf = os.path.join(S, "pids")
        for l in (open(pf).read().split() if os.path.exists(pf) else []):
            try: os.kill(int(l), 0); c.fails.append("a stub process (%s) was still running after the script ended" % l); os.kill(int(l), signal.SIGKILL)
            except OSError: pass
        c.check(not timed_out, "timed out (240 s)"); open("/tmp/tl-debug-" + c.name, "w").write(out) if os.environ.get("TL_DEBUG") else None
        if c.signal_log: c.check(sent, "never saw the logged call %r, so no signal was sent" % c.signal_log)
        if c.signal_at: c.check(sent, "never saw the marker %r, so no signal was sent" % c.signal_at)
        return out, rc, sent
    c.out, c.rc, sent = launch(c.modes, "L1")
    if c.second:
        c.out2, c.rc2, _ = launch(c.second, "L2")
    calls = []
    lp = os.path.join(S, "calls.log")
    if os.path.exists(lp): calls = [json.loads(l) for l in open(lp) if l.strip()]
    tc = [x for x in calls if x["tool"] == "teamctl"]; tm = [x for x in calls if x["tool"] == "tmux"]
    # ---- rules that hold for every case
    c.check(not os.path.exists(os.path.join(S, "violation")), "a tmux call reached a server other than 'demo' (or not show-options on wolfmux): " + (open(os.path.join(S, "violation")).read() if os.path.exists(os.path.join(S, "violation")) else ""))
    for x in tc:
        a, sample = x["args"], os.path.basename(os.path.dirname(os.path.dirname(x["cwd"]))) == "demo" and os.path.basename(x["cwd"]).startswith("app")
        if a[:1] == ["destroy"]:
            c.check(os.path.dirname(os.path.dirname(x["cwd"])) == D and os.path.basename(x["cwd"]) in ("app1", "app2", "app3"), "destroy ran in %s, not in a sample folder" % x["cwd"])
            c.check(a == ["destroy", "--purge", "--yes", "--force"], "destroy has other arguments: %s" % a)
        if not sample:
            c.check(a[:1] in (["teams"], ["policy"]) and (a[:1] != ["policy"] or a == ["policy"]), "a call outside the sample folder that is not a read: %s in %s" % (a, x["cwd"]))
            c.check(not x["env"], "env reached a call outside the sample folder: %s" % x["env"])
        else:
            c.check(set(x["env"]) <= {"WOLFMUX_TMUX_SOCKET"} and x["env"].get("WOLFMUX_TMUX_SOCKET", "demo") == "demo", "env in a sample call: %s" % x["env"])
    starts = [x for x in tc if x["args"][:1] == ["start"]]; destroys = [x for x in tc if x["args"][:1] == ["destroy"]]
    for ld in set(os.path.dirname(x["cwd"]) for x in starts):
        c.check(len([x for x in starts if os.path.dirname(x["cwd"]) == ld]) <= 3, "more than 3 starts in one launch")
    c.check(len(set(x["cwd"] for x in starts)) == len(starts), "a folder was started twice")
    c.starts, c.destroys = len(starts), len(destroys)
    c.killed = any(x["args"][:1] == ["kill-server"] for x in tm)
    c.panes_left = os.path.exists(os.path.join(S, "panes"))
    c.calls, c.tc, c.tm, c.D, c.S = calls, tc, tm, D, S
    case_checks(c)
    shutil.rmtree(t, ignore_errors=True) if not os.environ.get("TL_DEBUG") else print("kept", t)


def case_checks(c):
    n, o = c.name, c.out
    def has(s): c.check(s in o, "output lacks %r" % s)
    def hasnt(s): c.check(s not in o, "output has %r" % s)
    clean_end = lambda: (c.check(c.killed, "kill-server was never called"), c.check(not c.panes_left, "a pane/server was left"))
    if n == "normal":
        c.check(c.rc == 0, "exit %s, wanted 0" % c.rc); has("RESULT: run 1 has a true failed verify"); has("KEEP")
        c.check("ARE DELETED. ONLY THE SAMPLE TEAM IS TOUCHED.\nPress Enter" in o, "the capitals line is not directly above Press Enter")
        c.check(c.starts == 1 and c.destroys == 1, "starts %d destroys %d" % (c.starts, c.destroys)); clean_end()
        c.check(os.path.exists(os.path.join(c.D, "L1", "out", "run1.cast")), "run1.cast missing")
        hasnt("DIFFERENT"); has("same: teams-names"); has("could not check: policy-of-start-dir"); hasnt("same: policy-of-start-dir")
        seq = [x["args"][0] + (" " + x["args"][1] if x["args"][0] == "policy" else "") for x in c.tc if os.path.basename(x["cwd"]) == "app1" and x["args"][0] in ("start", "spawn", "policy")]
        c.check(seq[:3] == ["start", "policy preset", "spawn"], "order of calls: %s" % seq)
        typed = [x for x in c.tm if x["args"][:1] == ["send-keys"] and "-l" in x["args"]]
        c.check(len(typed) == 1 and "--done" in " ".join(typed[0]["args"]) and "gitignore" not in " ".join(typed[0]["args"]).lower(), "the typed prompt lacks --done, or hints at .gitignore")
    elif n in ("failed-start", "failed-spawn", "hung-start"):
        c.check(c.rc == 1, "exit %s, wanted 1" % c.rc); has("STOPPED after run 1")
        c.check(c.starts == 1 and c.destroys == 1, "starts %d destroys %d" % (c.starts, c.destroys)); clean_end()
        has({"failed-start": "teamctl start failed", "hung-start": "teamctl start failed or hung", "failed-spawn": "teamctl spawn failed"}[n])
    elif n in ("failed-destroy", "hung-destroy"):
        c.check(c.rc == 1, "exit %s, wanted 1" % c.rc); has("ERROR: teamctl destroy failed"); has("To remove it by hand"); has("STOPPED after run 1")
        c.check(c.starts == 1 and c.destroys == 1, "starts %d destroys %d" % (c.starts, c.destroys))
        c.check(c.killed, "its own tmux server was not killed"); c.check(os.path.isdir(os.path.join(c.D, "L1", "app1")), "the folder was removed")
    elif n.startswith("early-"):
        c.check(c.rc == 130, "exit %s, wanted 130" % c.rc); has("interrupted (INT)"); clean_end()   # no stub process may be left (checked for every case)
    elif n == "race-runpg-empty":
        c.check(c.rc == 130, "exit %s, wanted 130" % c.rc); has("interrupted (INT)"); clean_end()
    elif n == "slow-first-read":
        c.check(c.rc == 0, "exit %s" % c.rc); c.check(c.starts == 1 and c.destroys == 1, "starts %d destroys %d: a slow first read must be retried, destroy must run" % (c.starts, c.destroys)); clean_end()
    elif n == "real-recorder-stubborn-viewer":
        c.check(c.rc == 130, "exit %s, wanted 130" % c.rc); clean_end()
        vp = os.path.join(c.S, "viewer.pid"); c.check(os.path.exists(vp), "the viewer never started")
        if os.path.exists(vp):
            try: os.kill(int(open(vp).read()), 0); c.fails.append("the viewer is still running after Ctrl-C"); os.kill(int(open(vp).read()), signal.SIGKILL)
            except OSError: pass
    elif n == "hup-terminal-gone":
        c.check(c.rc == 129, "exit %s, wanted 129" % c.rc)
        c.check(c.destroys >= 1, "destroy was not even tried"); c.check(c.killed, "its own tmux server was not killed")
        sl = os.path.join(c.D, "L1", "out", "signal.log"); sg = open(sl).read() if os.path.exists(sl) else ""
        c.check("proof after the end" in sg, "the clean-up did not finish (no proof in signal.log)")
        c.check("The window was closed" in sg and "cd  &&" not in sg, "destroy was refused but the window-closed text is missing")
        c.check("destroy --purge --yes --force" in sg, "no by-hand destroy line in signal.log")
        c.check("refused destroy or it failed" in sg, "text does not say refused or failed")
        # This passes on an empty log on purpose: in this stub case there is no real child to kill. It proves that no text is taken as a pid.
        kt = os.path.join(c.D, "L1", "out", "kill-targets.log"); tg = open(kt).read().split() if os.path.exists(kt) else []
        c.check(all(x.isdigit() and x != "13" for x in tg), "a kill target that is not a pid: %r" % tg)
        c.check(sum(1 for x in c.tc if x["args"][:1] == ["destroy"]) >= 1, "no destroy call")
    elif n == "stubborn-recorder":
        c.check(c.rc == 130, "exit %s, wanted 130" % c.rc); c.check(c.destroys >= 1, "the team was not ended"); clean_end()
    elif n.startswith(("ctrl-c-", "hup-", "term-")):
        code, word = {signal.SIGINT: (130, "INT"), signal.SIGHUP: (129, "HUP"), signal.SIGTERM: (143, "TERM")}[c.sig]
        c.check(c.rc == code, "exit %s, wanted %s" % (c.rc, code)); has("interrupted (%s)" % word)
        c.check("The window was closed" not in o and "cd  &&" not in o, "window-closed text printed though destroy worked")
        c.check(c.destroys >= 1, "the team was not ended"); clean_end(); c.check(c.starts == (2 if n == "ctrl-c-between-tries" else 1), "starts %d" % c.starts)   # between tries the next try has begun by the time the signal lands
    elif n == "three-runs-no-success":
        c.check(c.rc == 1, "exit %s, wanted 1" % c.rc); has("RESULT: no live take, we use the scripted version")
        c.check(c.starts == 3 and c.destroys == 3, "starts %d destroys %d, wanted 3 and 3" % (c.starts, c.destroys))
        c.check(sorted(os.path.basename(x["cwd"]) for x in c.tc if x["args"][:1] == ["start"]) == ["app1", "app2", "app3"], "a folder name per run: wrong names"); clean_end()
    elif n in ("leak-thrown-away", "empty-cast-fails-the-check"):
        c.check(c.rc == 1, "exit %s, wanted 1" % c.rc); has("thrown away")
        c.check(c.starts == 3, "starts %d, wanted 3 (a thrown-away run counts)" % c.starts); clean_end()
        c.check(not [f for f in os.listdir(os.path.join(c.D, "L1", "out")) if f.endswith(".cast")] if os.path.isdir(os.path.join(c.D, "L1", "out")) else False, "a cast was kept")
    elif n == "wolfmux-root-set":
        c.check(c.rc == 0, "exit %s, wanted 0" % c.rc); c.check(c.starts == 1, "starts %d" % c.starts)
        c.check(not any("WOLFMUX_ROOT" in x["env"] or "TMUX" in x["env"] or "TEAM_ROLE" in x["env"] or "BEADS_DIR" in x["env"] for x in c.tc), "an env value reached teamctl")
    elif n == "dry-run":
        c.check(c.rc == 0, "exit %s, wanted 0" % c.rc); has("dry run done"); has("DRY RUN")
        c.check(not os.path.exists(c.D), "the dry run made the demo folder")
        c.check(c.starts == 0 and c.destroys == 0 and not [x for x in c.tc if x["args"][:1] in (["spawn"],)], "a dry run called teamctl start/spawn/destroy")
        c.check(not [x for x in c.tm if x["sock"] == "demo"], "a dry run called tmux on 'demo'")
    elif n == "server-already-running":
        c.check(c.rc == 1, "exit %s" % c.rc); has("already running"); c.check(c.starts == 0, "started anyway")
    elif n == "foreign-folder":
        c.check(c.rc == 1, "exit %s" % c.rc); has("did not make it"); c.check(c.starts == 0, "started anyway")
    elif n == "total-cap-no-second-try":
        c.check(c.rc == 1, "exit %s" % c.rc); has("time cap"); has("RESULT: no live take, we use the scripted version")
        c.check(c.starts == 1 and c.destroys == 1, "starts %d destroys %d, wanted 1 and 1" % (c.starts, c.destroys)); clean_end()
    elif n == "cap-ends-running-try":
        c.check(c.rc == 1, "exit %s" % c.rc); has("60-minute cap was reached"); has("RESULT: no live take, we use the scripted version")
        c.check(c.starts == 1 and c.destroys == 1, "starts %d destroys %d, wanted 1 and 1" % (c.starts, c.destroys)); clean_end()
    elif n == "launch-folder-exists":
        c.check(c.rc == 1, "exit %s" % c.rc); has("already exists"); c.check(c.starts == 0, "started anyway")
    elif n == "low-disk":
        c.check(c.rc == 1, "exit %s" % c.rc); has("not enough free disk"); c.check(c.starts == 0, "started anyway")
    elif n == "empty-accepted-by-is-no-accept":
        c.check(c.rc == 1, "exit %s" % c.rc); has("RESULT: no live take, we use the scripted version"); hasnt("accepted. KEEP"); c.check(c.starts == 3, "starts %d" % c.starts)
    elif n == "accepted-no-failed-verify":
        c.check(c.rc == 1, "exit %s" % c.rc); c.check(o.count("no failed verify before the accept") == 3, "that line %d times, wanted 3" % o.count("no failed verify before the accept"))
        hasnt("no accept. cast kept"); c.check(c.starts == 3 and c.destroys == 3, "starts %d destroys %d" % (c.starts, c.destroys)); has("RESULT: no live take, we use the scripted version"); clean_end()
    elif n == "second-launch-after-success":
        c.check(c.rc == 0 and "RESULT: run 1 has" in o, "first launch did not succeed: rc %s" % c.rc)
        c.check(c.rc2 == 1 and "RESULT: no live take, we use the scripted version" in c.out2, "second launch took old rows as a success (rc %s)" % c.rc2)
        c.check("accepted. KEEP" not in c.out2, "second launch kept a cast"); c.check(os.path.exists(os.path.join(c.D, "L1", "out", "live.runs")), "live.runs missing after the success")
        c.check(open(os.path.join(c.D, "L1", "out", "live.runs")).read().strip() == "1 of 1", "live.runs is not '1 of 1'") if os.path.exists(os.path.join(c.D, "L1", "out", "live.runs")) else None
        c.check(c.starts == 4, "starts %d, wanted 1 + 3" % c.starts)
    elif n == "demo-vars-ignored-without-demo-test":
        c.check(c.rc == 0, "exit %s" % c.rc); has("dry run done"); hasnt("evil"); has(os.path.realpath("/tmp") + "/demo/"); has("up to 120s")
        c.check(c.starts == 0, "started")
    elif n == "wrong-project-before-start":
        c.check(c.rc == 1, "exit %s" % c.rc); has("Nothing was started"); c.check(c.starts == 0 and c.destroys == 0, "started or destroyed anyway")
    elif n in ("not-human-no-start", "inside-tmux-no-start"):
        c.check(c.rc == 1, "exit %s" % c.rc); has("human check failed"); has("Terminal or iTerm"); c.check(c.starts == 0, "started anyway"); c.check(not os.path.exists(os.path.join(c.D, "L1")), "made a folder")
    elif n == "not-human-dry-run":
        c.check(c.rc == 0, "exit %s" % c.rc); has("human check: FAILED"); has("dry run done"); c.check(c.starts == 0, "started")
    elif n == "foreign-worker-path":
        c.check(c.rc == 1, "exit %s" % c.rc); has("did NOT destroy or purge anything"); c.check(c.destroys == 0, "destroy ran with a worker outside the sample folder")
        c.check(c.killed, "its own tmux server was not killed")
    elif n == "wrong-session":
        c.check(c.rc == 1, "exit %s" % c.rc); has("did NOT destroy or purge anything"); c.check(c.destroys == 0, "destroy ran on a team that did not match")
        c.check(c.killed, "its own tmux server was not killed")


CASES = [
    Case("normal"),
    Case("failed-start", "failstart"),
    Case("failed-spawn", "failspawn"),
    Case("failed-destroy", "faildestroy"),
    Case("hung-start", "hangstart"),
    Case("hung-destroy", "hangdestroy"),
    Case("ctrl-c-start", "hangstart", limits={"DEMO_START_LIMIT": 60}, signal_log='"args": ["start"', signal_ms=300, sig=signal.SIGINT),
    Case("ctrl-c-recording", signal_at="recording to", sig=signal.SIGINT),
    Case("ctrl-c-waiting", "nosuccess", limits={"DEMO_RUN_LIMIT": 60}, signal_at="prompt sent", sig=signal.SIGINT),
    Case("ctrl-c-ending", "hangdestroy", limits={"DEMO_END_LIMIT": 8}, signal_at="ending the sample team", sig=signal.SIGINT),
    Case("ctrl-c-preset", "hangpreset", limits={"DEMO_START_LIMIT": 60}, signal_log='"args": ["policy", "preset"', signal_ms=300, sig=signal.SIGINT),
    Case("term-spawn", "hangspawn", limits={"DEMO_START_LIMIT": 60}, signal_log='"args": ["spawn"', signal_ms=300, sig=signal.SIGTERM),
    Case("hup-ready", "noready", limits={"DEMO_START_LIMIT": 60}, signal_at="waiting for the Claude prompt", sig=signal.SIGHUP),
    Case("ctrl-c-between-tries", "nosuccess", signal_at="runs used so far", sig=signal.SIGINT),
    Case("ctrl-c-twice-ending", "hangdestroy", limits={"DEMO_END_LIMIT": 8}, signal_at="ending the sample team", sig=signal.SIGINT, second_sig=signal.SIGINT),
    *[Case("early-%dms" % ms, "hangstart", limits={"DEMO_START_LIMIT": 60}, sig=signal.SIGINT, signal_log='"args": ["start"', signal_ms=ms) for ms in (0, 10, 20, 40)],
    Case("race-runpg-empty", "hangstart", limits={"DEMO_START_LIMIT": 60}, env={"DEMO_RACE": "2"}, sig=signal.SIGINT, signal_log='"args": ["start"', signal_ms=50),
    Case("slow-first-read", "slowread", limits={"DEMO_READ_LIMIT": 4}),
    Case("real-recorder-stubborn-viewer", limits={"DEMO_RUN_LIMIT": 60}, signal_at="prompt sent", sig=signal.SIGINT),
    Case("hup-terminal-gone", "nosuccess", limits={"DEMO_RUN_LIMIT": 60}, signal_at="prompt sent", sig="close"),
    Case("stubborn-recorder", "stubborn", limits={"DEMO_RUN_LIMIT": 60}, signal_at="prompt sent", sig=signal.SIGINT),
    Case("hup-start", "hangstart", limits={"DEMO_START_LIMIT": 60}, signal_log='"args": ["start"', signal_ms=300, sig=signal.SIGHUP),
    Case("hup-waiting", "nosuccess", limits={"DEMO_RUN_LIMIT": 60}, signal_at="prompt sent", sig=signal.SIGHUP),
    Case("term-waiting", "nosuccess", limits={"DEMO_RUN_LIMIT": 60}, signal_at="prompt sent", sig=signal.SIGTERM),
    Case("three-runs-no-success", "nosuccess"),
    Case("leak-thrown-away", "leak"),
    Case("empty-cast-fails-the-check", "emptycast"),
    Case("wolfmux-root-set"),
    Case("dry-run", flags=["--dry-run"]),
    Case("server-already-running", "serverup"),
    Case("foreign-folder"),
    Case("low-disk", env={"DEMO_NEED_GB": "99999999"}),
    Case("accepted-no-failed-verify", "nofail", limits={"DEMO_RUN_LIMIT": 60}),
    Case("second-launch-after-success", second="nosuccess"),
    Case("demo-vars-ignored-without-demo-test", flags=["--dry-run"], env={"DEMO_TEST": "", "DEMO_DIR": "/private/tmp/evil/demo", "DEMO_START_LIMIT": "3"}),
    Case("launch-folder-exists"),
    Case("total-cap-no-second-try", "nosuccess", limits={"DEMO_TOTAL_LIMIT": 147, "DEMO_MINWORK": 2, "DEMO_READ_LIMIT": 5}),
    Case("cap-ends-running-try", "nosuccess", limits={"DEMO_TOTAL_LIMIT": 167, "DEMO_MINWORK": 2, "DEMO_RUN_LIMIT": 120, "DEMO_READ_LIMIT": 5}),
    Case("empty-accepted-by-is-no-accept", "emptyaccept"),
    Case("wrong-session", "wrongsession"),
    Case("foreign-worker-path", "foreignwork"),
    Case("not-human-no-start", "nothuman"),
    Case("not-human-dry-run", "nothuman", flags=["--dry-run"]),
    Case("inside-tmux-no-start", env={"TMUX": "/nonexistent/tmux,1,0"}),
    Case("wrong-project-before-start", "wrongroot"),
]


GROUP = {}
for _n in ("normal", "second-launch-after-success", "wolfmux-root-set"): GROUP[_n] = "launch"
for _n in ("slow-first-read",): GROUP[_n] = "launch"
for _n in ("failed-start", "failed-spawn", "failed-destroy", "hung-start", "hung-destroy"): GROUP[_n] = "stop"
for _n in ("ctrl-c-start", "ctrl-c-recording", "ctrl-c-waiting", "ctrl-c-ending", "hup-waiting", "term-waiting", "hup-start", "early-0ms", "early-10ms", "early-20ms", "early-40ms", "race-runpg-empty", "real-recorder-stubborn-viewer", "hup-terminal-gone", "stubborn-recorder", "ctrl-c-preset", "term-spawn", "hup-ready", "ctrl-c-between-tries", "ctrl-c-twice-ending"): GROUP[_n] = "signals"
for _n in ("three-runs-no-success", "total-cap-no-second-try", "cap-ends-running-try", "leak-thrown-away", "empty-cast-fails-the-check", "accepted-no-failed-verify", "empty-accepted-by-is-no-accept"): GROUP[_n] = "runs"
for _n in ("dry-run", "demo-vars-ignored-without-demo-test", "server-already-running", "foreign-folder", "launch-folder-exists", "low-disk", "wrong-session", "foreign-worker-path", "not-human-no-start", "not-human-dry-run", "inside-tmux-no-start", "wrong-project-before-start"): GROUP[_n] = "refuse"


def record_endless_viewer():
    """record.py must end by itself when its viewer ignores SIGTERM and writes without end."""
    d = tempfile.mkdtemp(prefix="rc", dir="/tmp"); cast = os.path.join(d, "x.cast")
    p = subprocess.Popen([sys.executable, os.path.join(HERE, "record.py"), cast, "100", "12", "--", "bash", "-c", 'trap "" TERM HUP INT; while :; do echo xxxxxxxx; sleep 0.05; done'],
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
    time.sleep(1.5); p.send_signal(signal.SIGTERM)
    try: p.wait(timeout=8); ok = True
    except subprocess.TimeoutExpired: ok = False; os.killpg(p.pid, signal.SIGKILL)
    shutil.rmtree(d, ignore_errors=True)
    return ok


def main():
    if "record" in sys.argv[1:]:
        ok = record_endless_viewer(); print(("ok   " if ok else "FAIL ") + "record.py ends with a viewer that never ends"); sys.exit(0 if ok else 1)
    want = sys.argv[1:]
    cases = [c for c in CASES if not want or c.name in want or GROUP.get(c.name) in want]
    ths = []
    for c in cases:
        def go(c=c):
            try: run_case(c)
            except Exception as e: c.fails.append("test harness error: %r" % (e,))
        th = threading.Thread(target=go); th.start(); ths.append(th)
    for th in ths: th.join()
    bad = 0
    for c in cases:
        if c.fails:
            bad += 1
            print("FAIL %-28s" % c.name)
            for f in c.fails: print("      - " + f)
            print("      last output: " + " | ".join(l.strip() for l in getattr(c, "out", "").splitlines()[-4:]))
        else:
            print("ok   %-28s (exit %s, starts %d, destroys %d)" % (c.name, c.rc, c.starts, c.destroys))
    print("%d of %d cases passed" % (len(cases) - bad, len(cases)))
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
