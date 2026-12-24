#!/bin/bash
# Start an Orchestrator against a mock hc shaped like real hc output.
set -euo pipefail
project=$(cd "$(dirname "$0")/.." && pwd -P)
exec python3 - "$project/bin/corral-orchestrator" <<'PY'
import json
import os
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile

command = sys.argv[1]
root = Path(tempfile.mkdtemp(prefix="corral-orchestrator.")).resolve()
repo = root / "project with spaces"
(repo / "docs/agents").mkdir(parents=True)
worktrees = root / "worktrees" / "project"
state = root / "mock.json"
calls = root / "calls.json"
env = dict(HOME=str(root), PATH=f"{root}:{os.environ['PATH']}", MOCK=str(state), CALLS=str(calls),
           GIT_CONFIG_GLOBAL="/dev/null", GIT_CONFIG_NOSYSTEM="1", HC_TERMINAL_ID="t9")
mock = root / "hc"
mock.write_text('''#!/usr/bin/env python3
import json, os, re, sys
from pathlib import Path
data = json.loads(Path(os.environ["MOCK"]).read_text())
calls = Path(os.environ["CALLS"])
log = json.loads(calls.read_text()) if calls.exists() else []
args = sys.argv[1:]
log.append(args)
calls.write_text(json.dumps(log))
if args[0] == "ls":
    if data.get("ls_fail"):
        print("socket error", file=sys.stderr)
        sys.exit(7)
    print(json.dumps(dict(hidden_finished=0, terminals=data["running"])))
elif args[0] == "run":
    if "--name" in args:
        name = args[args.index("--name") + 1]
        if not re.fullmatch("[a-z0-9][a-z0-9_.-]{0,31}", name) or re.fullmatch("t[0-9]+", name):
            print(json.dumps(dict(error=dict(kind="invalid_params", message=name))), file=sys.stderr)
            sys.exit(1)
    if data.get("run_errors"):
        code, stdout, stderr = data["run_errors"].pop(0)
        Path(os.environ["MOCK"]).write_text(json.dumps(data))
        sys.stdout.write(stdout)
        sys.stderr.write(stderr)
        sys.exit(code)
    labels = dict(args[i + 1].split("=", 1) for i, a in enumerate(args) if a == "--label")
    data.setdefault("labels", dict(labels, where="fixture"))
    Path(os.environ["MOCK"]).write_text(json.dumps(data))
    print(json.dumps(dict(address=data.get("run_address", "t5"), agent="codex", cwd=os.getcwd(), parent="t9",
                          state="live", turn=0)))
elif args[0] == "get":
    # Each get observes the next status and created_ms; the last one repeats.
    seq, created = data["statuses"], data["created"]
    status = seq.pop(0) if len(seq) > 1 else seq[0]
    created_ms = created.pop(0) if len(created) > 1 else created[0]
    Path(os.environ["MOCK"]).write_text(json.dumps(data))
    detail = dict(address="t5", state=data.get("state", "live"), labels=data["labels"],
                  created_ms=created_ms, turn=sum(c[0] == "get" for c in log))
    if status != "missing":
        detail["status"] = dict(app="codex", state=status) if isinstance(status, str) else status
    print(json.dumps(detail))
elif args[0] == "wait":
    print(json.dumps(dict(ended=False, reason="message", status=None, terminal="t5", turn=0)))
elif args[0] == "send":
    if data.get("unsettled", 0) > 0:
        # Real hc refuses a send while the agent's output settles, and types nothing.
        data["unsettled"] -= 1
        Path(os.environ["MOCK"]).write_text(json.dumps(data))
        print(json.dumps(data.get("send_error") or dict(error=dict(
            kind="unavailable", message="t5 is still starting",
            hint=data.get("hint", "nothing was typed; check hc read t5, then retry")))))
        sys.exit(5)
    print(json.dumps(data["send"]))
else:
    sys.exit("unexpected hc command: " + str(args))
''')
mock.chmod(0o755)


def git(*args, cwd=repo):
    return subprocess.check_output(["git", *args], cwd=cwd, env=env, text=True).strip()


git("init", "-q", "--template=", "-b", "main")
profile = repo / "docs/agents/workflow-profile.md"
profile.write_text("agent-corral: enabled\n")
git("add", ".")
git("-c", "user.name=Fixture", "-c", "user.email=test@example.invalid", "commit", "-q", "-m", "base")
message = root / "approved.md"
message.write_text("Approved work.\n")


def run(verdict, name, *args, cwd=repo, statuses=(None, "idle"), running=(), term="live",
        send=None, unsettled=0, extra_env=None, prefix="", **mock):
    state.write_text(json.dumps({**dict(statuses=list(statuses), running=list(running), state=term,
                                        unsettled=unsettled, created=[1],
                                        send=send or dict(started=True, status="idle", turn=0)), **mock}))
    calls.unlink(missing_ok=True)
    result = subprocess.run([command, *args], cwd=cwd, env={**env, **(extra_env or {})},
                            capture_output=True, text=True)
    output = result.stdout + result.stderr
    print(f"{name}: {output.strip()}")
    expected = 0 if verdict == "PASS" else 1
    assert result.returncode == expected, (name, result.returncode, output)
    assert output.startswith(f"{prefix}{verdict} orchestrator"), (name, output)
    return output, json.loads(calls.read_text()) if calls.exists() else []


wt = ["--worktrees", str(worktrees)]
out, log = run("PASS", "ready", *wt, "--message-file", str(message))
assert "PASS orchestrator t5" in out
run_call = next(c for c in log if c[0] == "run")
labels = ["--label", "corral.role=orchestrator", "--label", f"corral.repo={repo}"]
name = ["--name", "orchestrator-project-with-spaces"]  # 32 characters, hc's limit
assert run_call == ["run", "--bg", "--json", *name, "--cwd", str(repo), "--parent", "t9", "--outlive-parent",
                    "--no-notify", *labels, "--label", "corral.lead=t9", "codex", "--no-daemon",
                    "--add-dir", str(worktrees), "--add-dir", str(repo / ".git")], run_call
assert log[0] == ["ls", "--json", *labels], log[0]
assert worktrees.is_dir()
# Not ready at first: wait, then recheck; the message goes only after idle.
kinds = [c[0] for c in log]
assert kinds == ["ls", "run", "get", "wait", "get", "get", "send"], kinds
assert log[-1] == ["send", "--json", "t5", f"Read {message} and follow it."], log[-1]

# The normal prefix already starts with a letter. Exercise the helper's other boundaries directly.
terminal_name = runpy.run_path(command)["terminal_name"]
assert terminal_name("_Ops") == "ops"
assert terminal_name("___...") is None and terminal_name("T123") is None
assert terminal_name("T" + "1" * 31 + "-tail") is None
assert terminal_name("x" * 1000) == "x" * 32
assert terminal_name("xyz", "-" + "1" * 30) == "x-" + "1" * 30
assert terminal_name("xyz", "-" + "1" * 31) is None

taken = json.dumps(dict(error=dict(kind="name_taken", hint="pick another name, or kill the one holding it",
                                   message=f'a live terminal is already named "{name[1]}"')))
collision = (1, "", taken)
unnamed = run_call[:3] + run_call[5:]
out, log = run("PASS", "name-taken", *wt, "--message-file", str(message), statuses=("idle",),
               run_errors=[collision])
assert "retrying without --name" in out and "PASS orchestrator t5" in out, out
assert [c[0] for c in log] == ["ls", "run", "run", "get", "get", "send"], log
assert log[1:3] == [run_call, unnamed] and log[-1][-1] == f"Read {message} and follow it.", log

out, log = run("BLOCK", "second-run-fails", *wt, run_errors=[(1, taken, ""), collision],
               prefix=f"hc run: name {name[1]!r} taken, retrying without --name\n")
assert "hc run exit=1" in out and log == [["ls", "--json", *labels], run_call, unnamed], log
for case, response in (
        ("ordinary", (1, "", '{"error":{"kind":"unavailable"}}')),
        ("text", (1, "", "name_taken")),
        ("unknown", (1, "partial", taken)),
        ("address", (1, '{"address":"t5"}', taken)),
        ("mixed", (1, "", '{"address":"t5","error":{"kind":"name_taken"}}')),
        ("extra", (1, "", '{"error":{"kind":"name_taken","address":"t5"}}')),
        ("duplicate", (1, "", '{"error":{"kind":"other","kind":"name_taken"}}')),
        ("zero", (0, taken, ""))):
    out, log = run("BLOCK", case, *wt, run_errors=[response])
    assert log == [["ls", "--json", *labels], run_call] and "retrying" not in out, log

out, log = run("PASS", "unsettled", *wt, "--message-file", str(message), statuses=("idle",), unsettled=2)
# Identity is rechecked before every send attempt.
assert [c[0] for c in log] == ["ls", "run", "get", "get", "send", "get", "send", "get", "send"], log

out, log = run("BLOCK", "reused-during-retry", *wt, "--message-file", str(message), statuses=("idle",),
               unsettled=99, created=[1, 1, 2])
assert "not the Orchestrator just started" in out and [c[0] for c in log].count("send") == 1, log

out, log = run("BLOCK", "error-before-send", *wt, "--message-file", str(message), statuses=("idle", "error"))
assert "t5 is error" in out and [c[0] for c in log] == ["ls", "run", "get", "get"], log

out, log = run("BLOCK", "list-hint", *wt, "--message-file", str(message), statuses=("idle",), unsettled=99,
               send_error=dict(error=dict(kind="unavailable", hint=["nothing was typed"])))
assert [c[0] for c in log].count("send") == 1, log

out, log = run("BLOCK", "null-error", *wt, "--message-file", str(message), statuses=("idle",),
               unsettled=99, send_error=dict(error=None))
assert "Traceback" not in out and [c[0] for c in log].count("send") == 1, log

out, log = run("BLOCK", "never-settles", *wt, "--message-file", str(message), "--timeout", "1.5",
               statuses=("idle",), unsettled=99)
assert "hc send exit=5" in out and 1 < [c[0] for c in log].count("send") < 5, log

out, log = run("PASS", "no-message", *wt, statuses=("idle",))
assert [c[0] for c in log] == ["ls", "run", "get"], log
out, log = run("PASS", "done-is-ready", *wt, statuses=("done",))

out, log = run("BLOCK", "error", *wt, "--message-file", str(message), statuses=(None, "error"))
assert "t5 is error" in out and [c[0] for c in log] == ["ls", "run", "get", "wait", "get"], log

out, log = run("BLOCK", "other-send-error", *wt, "--message-file", str(message), statuses=("idle",),
               unsettled=99, hint="check the core log in the state directory")
assert [c[0] for c in log].count("send") == 1, log

for name, mock in (("wrong-labels", dict(labels={"where": "fixture"})),
                   ("created-changed", dict(created=[1, 2]))):
    out, log = run("BLOCK", name, *wt, "--message-file", str(message), **mock)
    assert "not the Orchestrator just started" in out and "send" not in [c[0] for c in log], (name, log)

for name, mock in (("ls-fails", dict(ls_fail=True)), ("ls-invalid", dict(running=[None])),
                   ("ls-bad-address", dict(running=[dict(address=1)]))):
    out, log = run("BLOCK", name, *wt, **mock)
    assert [c[0] for c in log] == ["ls"], (name, log)

for name, value in (("number-address", 1), ("list-address", ["t5"])):
    out, log = run("BLOCK", name, *wt, "--message-file", str(message), run_address=value)
    assert "no usable address" in out and [c[0] for c in log] == ["ls", "run"], (name, log)

import fcntl
with open(repo / ".git" / "corral-orchestrator.lock", "w") as lock:
    fcntl.flock(lock, fcntl.LOCK_EX)
    out, log = run("BLOCK", "locked", *wt)
    assert "another corral-orchestrator" in out and log == [], log

out, log = run("BLOCK", "already-running", *wt, running=[dict(address="t3", state="live")])
assert "already running" in out and "t3" in out and [c[0] for c in log] == ["ls"], log

out, log = run("BLOCK", "blocked", *wt, "--message-file", str(message), statuses=(None, "blocked"))
assert "t5 is blocked" in out and [c[0] for c in log] == ["ls", "run", "get", "wait", "get"], log

out, log = run("BLOCK", "exited", *wt, statuses=(None,), term="exited")
assert "no longer running" in out, out

for status in (None, "missing", [], {}, {"state": None}):
    out, log = run("BLOCK", f"not-ready {status!r}", *wt, "--timeout", "0", statuses=(status,))
    assert [c[0] for c in log] == ["ls", "run", "get"], log
    assert "not ready after 0s" in out and "state=live status.state=None turn=1" in out, out
    assert "possible trust or permission dialog" in out and "Codex" in out and "blocked" in out, out
    assert "read the terminal" in out and "to the user" in out, out

out, log = run("BLOCK", "working", *wt, "--timeout", "1", statuses=(None, "working"))
kinds = [c[0] for c in log]
assert kinds.count("wait") > 0 and kinds.count("get") == kinds.count("wait") + 1, log
assert f"state=live status.state=working turn={kinds.count('get')}" in out, out
assert "read the terminal" in out and "dialog" not in out, out

out, log = run("BLOCK", "not-started", *wt, "--message-file", str(message),
               send=dict(started=False, status="idle", turn=0))
assert "not started" in out and [c[0] for c in log].count("send") == 1, log

empty = root / "empty.md"
empty.write_text("\n")
for name, args in (("empty-message", [*wt, "--message-file", str(empty)]),
                   ("missing-message", [*wt, "--message-file", str(root / "absent.md")]),
                   ("relative-worktrees", ["--worktrees", "worktrees"]),
                   ("nan-timeout", [*wt, "--timeout", "nan"]),
                   ("negative-timeout", [*wt, "--timeout", "-1"])):
    out, log = run("BLOCK", name, *args)
    assert log == [], (name, log)

out, log = run("BLOCK", "no-parent", *wt, extra_env=dict(HC_TERMINAL_ID=""))
assert "no parent" in out and log == [], log

linked = root / "linked"
git("worktree", "add", "-q", "-b", "other", str(linked))
out, log = run("BLOCK", "linked-worktree", *wt, cwd=linked)
assert "main checkout" in out and log == [], log

profile.write_text("not enabled\n")
out, log = run("BLOCK", "not-enabled", *wt)
assert "not enabled" in out and log == [], log
print("PASS orchestrator fixtures")
PY
