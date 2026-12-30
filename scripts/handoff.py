#!/usr/bin/env python3
"""Keep agent sessions short without losing the thread.

A long session costs more on every turn: each request re-reads the whole
conversation, and once an agent has sat idle past the prompt cache, the next
prompt pays to write all of it again. Clearing is cheap; losing what the
session knew is not. So what matters is written down first, and the fresh
session starts from that note.

    handoff.py stop    Stop hook (sync). Records the session, its size, and
                       whether something is due to wake it.
    handoff.py reset   Heartbeat (summary.sh). Picks a session that is long,
                       has nothing scheduled or running in the background, and
                       has sat idle for @junban-reset-minutes with an empty
                       input box and no one looking; runs "note" on it.
    handoff.py note P  In the background, for the session in pane P: a throwaway
                       copy of the session (claude -p --fork-session) writes the
                       note, so nothing shows in the conversation. Only with a
                       note saved, and the session still as idle as before, it
                       types /clear. The old session stays in /resume, named
                       after its window and the time (unless you named it).
    handoff.py start   SessionStart hook. After junban cleared a session, hands
                       the new one the note and the git state, and shows you
                       the note's first line and how to reopen the old one. After a /clear or
                       a new start of your own, only points at a recent note.

The copy reads the conversation from the prompt cache while that is warm (an
hour after the last turn), which is why a session is only picked in the few
minutes after @junban-reset-minutes. It can use no tools: a hook denies each.

    @junban-handoff          off | idle    (default off; junban.tmux turns on into
                             idle, so hooks from before 0.13 in a session that
                             is still open read it as off and stop asking)
    @junban-handoff-tokens   context size worth clearing (default 120000)
    @junban-reset-minutes    idle minutes before the clear (default 50; 0 = never)

Notes live in $XDG_STATE_HOME/junban/handoff/, readable by you only. Resets are
logged to resets.tsv (time, window, tokens, note). Every path exits 0.
"""
import fcntl
import glob
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import time

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
STATE = os.path.join(os.environ.get("XDG_STATE_HOME") or os.path.expanduser("~/.local/state"),
                     "junban")
NOTES = os.path.join(STATE, "handoff")
POINTER_HOURS = 24
MINUTES = 50  # before the one-hour prompt cache expires
STALE = 300   # seconds a typed /clear has to start the new session
GRACE = 8     # minutes after @junban-reset-minutes in which a session is picked
DENY = json.dumps({"hooks": {"PreToolUse": [{"matcher": "*", "hooks": [
    {"type": "command", "command": "echo 'junban: no tools in this run' >&2; exit 2"}]}]}})

ASK = """This is a copy of the conversation, made to write a handoff note; the user does \
not see it. Use no tools and do no work. Reply with the note alone, between a line <handoff> \
and a line </handoff>, so that a fresh session can carry on with nothing lost. Use the \
language the user writes in. The note opens with two lines the user sees on screen when \
they come back, each under 60 characters and keeping these English labels:

Doing: what this session was working on, as the user would put it
Next: what happens next, and whether it waits on the user or on someone else

Then these headings:

1. Goal: what the user wants, in their words, with every constraint and preference they stated
2. State: what is done, in progress, not started; what was verified, and how
3. Decisions: what was decided and why; what the user approved or turned down
4. Dead ends: what was tried and failed, and why, so it is not tried again
5. Next: the exact next step, and any question still open for the user
6. Pointers: the files, commands, URLs and IDs the next step needs

Keep it under 80 lines. Leave out what git already holds (diffs, logs)."""

RESUMED = """junban cleared the previous session ({sid}) after it sat idle, to keep the \
context short; the user can reopen it with /resume. The handoff \
note below was written from that session. Treat it as what you knew; wait for the user's next request \
rather than acting on it.

{note}

Git state now:
{git}"""

POINTER = """A handoff note from an earlier session in this directory, written {when}: \
{path}. Read it only if the user's request continues that work."""


def tmux(*args):
    try:
        return subprocess.run(["tmux", *args], capture_output=True, text=True,
                              timeout=3).stdout.rstrip("\n")
    except Exception:
        return ""


def opt(name, default):
    return tmux("show-option", "-gqv", name).strip() or default


def num(name, default):
    try:
        return int(opt(name, str(default)))
    except ValueError:
        return default


def on():
    # claude -p and the SDKs (CLAUDE_CODE_ENTRYPOINT=sdk-*) return their last reply
    # to a script: a note in its place would break the script.
    if os.environ.get("CLAUDE_CODE_ENTRYPOINT", "").startswith("sdk"):
        return False
    return opt("@junban-handoff", "off") in ("idle", "on")


def payload():
    try:
        raw = sys.stdin.read()
        data = json.loads(raw) if raw.strip() else {}
        return data if isinstance(data, dict) else {}
    except Exception:
        return {}


def last_usage(transcript):
    """(tokens, model): what the next request will carry, the last main-thread
    reply's input (fresh, cache write, cache read) plus its output. Subagents run
    in their own context, and <synthetic> rows are Claude Code's own: skipped."""
    try:
        with open(transcript, "rb") as fh:
            fh.seek(0, 2)
            fh.seek(max(0, fh.tell() - 2_000_000))
            lines = fh.read().decode("utf-8", "replace").splitlines()
    except (OSError, TypeError):
        return 0, ""
    for raw in reversed(lines):
        if '"usage"' not in raw:
            continue
        try:
            row = json.loads(raw)
        except ValueError:
            continue
        msg = row.get("message") or {}
        if row.get("type") != "assistant" or row.get("isSidechain") or msg.get("model") == "<synthetic>":
            continue
        u = msg.get("usage") or {}
        return sum(int(u.get(k) or 0) for k in ("input_tokens", "cache_creation_input_tokens",
                                                "cache_read_input_tokens", "output_tokens")), msg.get("model") or ""
    return 0, ""


def tree_key(cwd):
    return hashlib.sha1(os.path.realpath(cwd or ".").encode()).hexdigest()[:12]


def note_path(cwd, sid):
    return os.path.join(NOTES, f"{tree_key(cwd)}-{(sid or 'session')[:8]}.md")


def ensure_dir():
    # Notes name clients, hosts and code: readable by you only.
    os.makedirs(NOTES, mode=0o700, exist_ok=True)
    os.chmod(STATE, 0o700)
    os.chmod(NOTES, 0o700)


def setw(pane, name, value):
    if value == "":
        tmux("set", "-wu", "-t", pane, name)
    else:
        tmux("set", "-w", "-t", pane, name, str(value))


def getw(pane, name):
    return tmux("display", "-p", "-t", pane, "#{" + name + "}")


def git_state(cwd):
    out = []
    for args in (["status", "--short", "--branch"], ["log", "--oneline", "-8"]):
        try:
            r = subprocess.run(["git", "-C", cwd, *args], capture_output=True, text=True, timeout=3)
            if r.returncode == 0 and r.stdout.strip():
                out.append("\n".join(r.stdout.strip().splitlines()[:30]))
        except Exception:
            pass
    return "\n\n".join(out) or "(not a git repository)"


def stop():
    data = payload()
    pane = os.environ.get("TMUX_PANE")
    if not pane or not on():
        return
    # The reply's own row can reach the transcript a moment after Stop fires
    # (seen on 2.1.319); on a first turn there is nothing else to read.
    tokens = 0
    for _ in range(10):
        tokens, _model = last_usage(data.get("transcript_path"))
        if tokens:
            break
        time.sleep(0.2)
    setw(pane, "@junban_ctx", tokens or "")
    setw(pane, "@junban_agent_pane", pane)
    sid, log = str(data.get("session_id") or ""), str(data.get("transcript_path") or "")
    setw(pane, "@junban_handoff_session", f"{sid} {log}" if sid and log else "")
    setw(pane, "@junban_handoff_cwd", data.get("cwd") or os.getcwd())
    # /clear would drop what is still due to wake this session: a /loop or
    # ScheduleWakeup (session_crons), or work still running in the background.
    busy = bool(data.get("session_crons")) or bool(data.get("background_tasks"))
    setw(pane, "@junban_handoff_hold", "1" if busy else "")


def words():
    """The T_HANDOFF_* strings for the user's language."""
    lang = opt("@junban-lang", "") or (os.environ.get("LC_ALL") or os.environ.get("LANG") or "")[:2]
    here = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    w = {}
    for name in ("en", lang):
        try:
            for line in open(os.path.join(here, "i18n", f"{name}.sh"), encoding="utf-8"):
                for part in line.strip().split("; "):
                    m = re.match(r'(T_HANDOFF_\w+)="(.*)"$', part)
                    if m:
                        w[m.group(1)] = m.group(2).replace('\\"', '"')
        except OSError:
            continue
    return w


def gist(note, width=70):
    """The first line of the note that says something (its goal, as a rule):
    headings such as "1. Goal" or "## 目的" are skipped, "1. Goal: x" gives x."""
    for line in note.splitlines():
        t = line.strip()
        heading = re.match(r"(?:#+|\d+[.)])\s*", t)
        t = re.sub(r"^(?:#+|\d+[.)]|[-*•])\s*", "", t).strip()
        if heading:
            m = re.search(r"[:：](.*)", t)
            t = m.group(1).strip().strip("*").strip() if m else ""
        if t:
            return t if len(t) <= width else t[:width - 1] + "…"
    return ""


def labeled(note, label, width=70):
    m = re.search(r"^\W*%s\W*[:：]\s*(.+)$" % label, note, re.M | re.I)
    t = m.group(1).strip().strip("*").strip() if m else ""
    return t if len(t) <= width else t[:width - 1] + "…"


def section(note, number):
    """The first line under heading NUMBER ("5. Next", "## 5 次の手順"), for
    notes written before the Doing/Next lines."""
    lines = note.splitlines()
    for i, line in enumerate(lines):
        if re.match(r"^\W*%d[.)]?\s" % number, line.strip()):
            return gist("\n".join([line.split(":", 1)[1] if ":" in line else ""] + lines[i + 1:i + 4]))
    return ""


def shown_line(note, title, sid):
    """What you see on screen after junban cleared the window: what the session
    was doing, and how to get it back."""
    w = words()
    head = w.get("T_HANDOFF_CLEARED", "junban cleared this idle session to keep it short.")
    what = labeled(note, "Doing") or gist(note)
    nxt = labeled(note, "Next") or section(note, 5)
    back = w.get("T_HANDOFF_BACK", "To go back: /resume %s").replace("%s", sid or "")
    if title:
        back += " " + w.get("T_HANDOFF_NAMED", "(listed as \"%s\")").replace("%s", title)
    rows = [head]
    if what:
        rows.append("→ " + what)
    if nxt:
        rows.append(w.get("T_HANDOFF_NEXT", "Next: %s").replace("%s", nxt))
    return "\n".join(rows + [back])


def name_session(log, title):
    """Give the old session a name in /resume, the way /rename does, unless it
    already has one of yours."""
    try:
        with open(log, encoding="utf-8", errors="replace") as fh:
            if '"type":"custom-title"' in fh.read().replace(" ", ""):
                return
        with open(log, "a", encoding="utf-8") as fh:
            fh.write(json.dumps({"type": "custom-title", "customTitle": title,
                                 "sessionId": os.path.basename(log)[:-6]},
                                ensure_ascii=False, separators=(",", ":")) + "\n")
    except OSError:
        pass


def start():
    data = payload()
    pane = os.environ.get("TMUX_PANE")
    if not pane or not on():
        return
    source = data.get("source") or ""
    cwd = data.get("cwd") or os.getcwd()
    text = shown = ""
    pending = getw(pane, "@junban_handoff_pending")
    if pending:
        setw(pane, "@junban_handoff_pending", "")
    if source == "clear" and pending:
        note_file, old_sid, title, at = (pending.split("\t") + ["", "", ""])[:4]
        # Only the /clear junban typed a moment ago: if that one never ran, a
        # /clear of your own hours later must not bring back an old note.
        if not at.isdigit() or time.time() - int(at) > STALE:
            note_file = ""
        try:
            with open(note_file, encoding="utf-8", errors="replace") as fh:
                note = fh.read().strip()
        except OSError:
            note = ""
        if note:
            text = RESUMED.format(sid=old_sid or "?", note=note, git=git_state(cwd))
            shown = shown_line(note, title, old_sid)
    elif source in ("startup", "clear"):
        notes = [p for p in glob.glob(os.path.join(NOTES, tree_key(cwd) + "-*.md"))
                 if time.time() - os.path.getmtime(p) < POINTER_HOURS * 3600]
        if notes:
            p = max(notes, key=os.path.getmtime)
            when = time.strftime("%Y-%m-%d %H:%M", time.localtime(os.path.getmtime(p)))
            text = POINTER.format(when=when, path=p)
    if text:
        out = {"hookSpecificOutput": {"hookEventName": "SessionStart",
                                      "additionalContext": text}}
        if shown:
            out["systemMessage"] = shown
        print(json.dumps(out, ensure_ascii=False))


NOTE = re.compile(r"^<handoff>\s*$(.*?)^</handoff>\s*$", re.S | re.M)
# A named session shows its name on the top rule: "──── my-task ─".
RULE = re.compile(r"^\s*─{20,}(?: .*? ─+)?\s*$")
EMPTY = re.compile(r"^\s*[>❯]\s*$")


DIM = re.compile(r"\x1b\[2m.*?(?:\x1b\[(?:0|22)?m|$)")
SGR = re.compile(r"\x1b\[[0-9;:]*m")


def input_empty(pane):
    """True only when the screen shows Claude Code's input box with nothing in
    it: one prompt line between the last two rules. The suggestion an empty box
    shows ("Try ...") is drawn dim, so dim text does not count. Anything else
    (a draft, a dialog, a different UI) is a reason not to type."""
    lines = [SGR.sub("", DIM.sub("", ln)).replace("\u00a0", " ")
             for ln in tmux("capture-pane", "-e", "-p", "-t", pane).splitlines()]
    rules = [i for i, ln in enumerate(lines) if RULE.match(ln)]
    if len(rules) < 2 or rules[-1] - rules[-2] != 2:
        return False
    return bool(EMPTY.match(lines[rules[-2] + 1]))


FIELDS = ("@junban", "@junban_ts", "@junban_act", "@junban_ctx", "@junban_handoff_session",
          "@junban_handoff_tried", "@junban_handoff_hold", "window_active", "session_attached",
          "@junban_agent_pane", "window_id")


def ready(pane):
    """(session, transcript, tokens, quiet since) of a session to clear, or None."""
    f = (tmux("display", "-p", "-t", pane, "\t".join("#{%s}" % x for x in FIELDS)).split("\t") + [""] * 12)[:11]
    state, ts, act, ctx, session, tried, hold, active, attached, agent, _ = f
    limit = num("@junban-handoff-tokens", 120000)
    sid, _, log = session.partition(" ")
    # Only windows you have already looked at: a ✓ still holds a result to read.
    if hold or state != "idle" or agent != pane or not sid or limit <= 0 or not ctx.isdigit() or int(ctx) < limit:
        return None
    if active == "1" and attached not in ("", "0"):
        return None
    quiet = max(int(ts) if ts.isdigit() else 0, int(act) if act.isdigit() else 0)
    if not quiet or tried == f"{sid} {quiet}" or not input_empty(pane):
        return None
    return sid, log, int(ctx), quiet


def reset():
    if not on():
        return
    minutes = num("@junban-reset-minutes", MINUTES)
    if minutes <= 0:
        return
    now = time.time()
    try:
        last = float(opt("@junban-handoff-scan-at", "0"))
    except ValueError:
        last = 0
    if now - last < 60:
        return
    tmux("set", "-g", "@junban-handoff-scan-at", str(int(now)))
    for pane in filter(None, tmux("list-windows", "-a", "-F", "#{@junban_agent_pane}").splitlines()):
        found = ready(pane)
        if not found or not minutes * 60 <= now - found[3] < (minutes + GRACE) * 60:
            continue
        # One at a time: each copy is a whole Claude Code with its MCP servers.
        subprocess.Popen([sys.executable, os.path.abspath(__file__), "note", pane],
                         stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                         stderr=subprocess.DEVNULL, start_new_session=True)
        return


def write_note(sid, log, cwd):
    """Have a copy of the session write the note; its path, or "" if it did not."""
    claude = shutil.which("claude") or os.path.expanduser("~/.local/bin/claude")
    _, model = last_usage(log)
    # Without the pane, junban's own hooks leave the window alone.
    env = {k: v for k, v in os.environ.items()
           if k not in ("TMUX", "TMUX_PANE", "CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT")}
    cmd = [claude, "-p", "--resume", sid, "--fork-session", "--no-session-persistence",
           "--output-format", "json", "--settings", DENY]
    # The session's own model: another one would not find the conversation in its cache.
    if model:
        cmd += ["--model", model]
    try:
        r = subprocess.run(cmd + [ASK], cwd=cwd, env=env, stdin=subprocess.DEVNULL,
                           capture_output=True, text=True, timeout=300)
        out = json.loads(r.stdout)
    except Exception:
        return ""
    if r.returncode or not isinstance(out, dict) or out.get("is_error"):
        return ""
    m = NOTE.search(str(out.get("result") or ""))
    if not m or not m.group(1).strip():
        return ""
    ensure_dir()
    path = note_path(cwd, sid)
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as fh:
        fh.write(m.group(1).strip() + "\n")
    return path


def note(pane):
    if not on():
        return
    ensure_dir()
    with open(os.path.join(NOTES, ".lock"), "w") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            return
        found = ready(pane)
        if not found:
            return
        sid, log, ctx, quiet = found
        cwd = getw(pane, "@junban_handoff_cwd")
        path = write_note(sid, log, cwd) if os.path.isdir(cwd) else ""
        # You may have come back while the note was being written.
        again = ready(pane)
        if path and on() and again and (again[0], again[3]) == (sid, quiet):
            win = tmux("display", "-p", "-t", pane, "#{window_name}").replace("\t", " ").strip()
            title = " · ".join(x for x in (win, time.strftime("%m/%d %H:%M")) if x)
            setw(pane, "@junban_handoff_pending", f"{path}\t{sid}\t{title}\t{int(time.time())}")
            for o in ("@junban_ctx", "@junban_handoff_session"):
                setw(pane, o, "")
            tmux("send-keys", "-t", pane, "-l", "/clear")
            time.sleep(0.3)
            tmux("send-keys", "-t", pane, "Enter")
            name = tmux("display", "-p", "-t", pane, "#{session_name}:#{window_name}").replace("\t", " ")
            with open(os.path.join(STATE, "resets.tsv"), "a", encoding="utf-8") as fh:
                fh.write(f"{int(time.time())}\t{name}\t{ctx}\t{path}\n")
            if log.endswith(".jsonl") and os.path.basename(log)[:-6] == sid:
                time.sleep(2)  # let Claude Code close the old transcript first
                name_session(log, title)
        # Once per idle stretch, whether it worked or not.
        setw(pane, "@junban_handoff_tried", f"{sid} {quiet}")


def main():
    kind = sys.argv[1] if len(sys.argv) > 1 else ""
    if kind == "note" and len(sys.argv) > 2:
        note(sys.argv[2])
    else:
        {"stop": stop, "start": start, "reset": reset}.get(kind, lambda: None)()


try:
    main()
except Exception:
    pass
