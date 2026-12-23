#!/bin/bash
# Disposable repos and task records with a fake codex (never touches real sessions).
set -euo pipefail
project=$(cd "$(dirname "$0")/.." && pwd -P)
exec python3 - "$project" <<'PY'
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

project = Path(sys.argv[1])
root = Path(tempfile.mkdtemp(prefix="corral-archive-tests.")).resolve()
mock = root / "mock"
mock.mkdir()
state_file = root / "codex.json"
env = dict(PATH=f"{mock}:{os.environ['PATH']}", HOME=str(root / "home"), GIT_CONFIG_NOSYSTEM="1",
           GIT_CONFIG_GLOBAL="/dev/null", GIT_TERMINAL_PROMPT="0", MOCK_CODEX_STATE=str(state_file))
(mock / "codex").write_text('''#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
path = Path(os.environ["MOCK_CODEX_STATE"])
state = json.loads(path.read_text())
if sys.argv[1:] == ["app-server"]:
    if state.get("early_exit"):
        import time
        os.close(1)  # stdout EOF can precede stderr and the exit code.
        time.sleep(0.1)
        sys.stderr.buffer.write(b"discard me" + b"x" * 1048576 + b"\\xffsandbox denied")
        sys.exit(1)
    for line in sys.stdin:
        msg = json.loads(line)
        state["calls"].append(msg.get("method"))
        path.write_text(json.dumps(state))
        if state.get("broken_pipe"):
            # Close the read end before replying so the client's next write must fail.
            os.close(0)
            print(json.dumps({"id": msg["id"], "result": {}}), flush=True)
            print("input closed", file=sys.stderr)
            sys.exit(7)
        if state.get("close_stdout"):
            os.close(1)
            print("waiting for stdin EOF", file=sys.stderr, flush=True)
            continue
        if state.get("no_answer"):
            sys.stderr.buffer.write(b"discard me" + b"x" * 8192 + b"\\xffno reply")
            sys.stderr.flush()
            continue
        if "id" not in msg:
            continue
        print(json.dumps({"method": "configWarning", "params": {}}), flush=True)
        if msg["method"] == "initialize":
            result = {"codexHome": "fake"}
        elif msg["method"] == "thread/list":
            params = msg["params"]
            if state.get("list_error"):
                print(json.dumps({"id": msg["id"], "error": {"code": -1, "message": "list failed"}}), flush=True)
                continue
            assert "exec" in params["sourceKinds"]
            found = [t for t in state["threads"] if not t["archived"] and
                     (t["cwd"] in params["cwd"] or state.get("stray"))]
            start = int(params.get("cursor") or 0)
            result = {"data": found[start:start + 1],
                      "nextCursor": str(start + 1) if start + 1 < len(found) else None}
        else:
            result = None
        print(json.dumps({"id": msg["id"], "result": result}), flush=True)
elif sys.argv[1] == "archive":
    state["calls"].append("archive " + sys.argv[2])
    thread = next(t for t in state["threads"] if t["id"] == sys.argv[2])
    if state.get("archive_fail") == thread["id"]:
        path.write_text(json.dumps(state))
        sys.exit("no such session")
    thread["archived"] = True
    path.write_text(json.dumps(state))
    print("Archived session " + sys.argv[2] + ".")
else:
    sys.exit("unexpected command")
''')
(mock / "codex").chmod(0o755)

def command(cwd, *args, ok=True, contains=None, extra_env=None):
    argv = list(map(str, args))
    result = subprocess.run(argv, cwd=cwd, env=env | (extra_env or {}), text=True, capture_output=True, timeout=20)
    print("$ " + shlex.join(argv), flush=True)
    print(result.stdout + result.stderr, end="")
    print(f"exit={result.returncode}", flush=True)
    assert (result.returncode == 0) == ok, result
    if contains:
        assert contains in result.stdout + result.stderr, result
    return result

def fixture(name, enabled=True):
    repo = root / name
    repo.mkdir()
    command(repo, "git", "init", "-q", "-b", "main", "--template=")
    if enabled:
        (repo / "docs/agents").mkdir(parents=True)
        (repo / "docs/agents/workflow-profile.md").write_text("agent-corral: enabled\n")
    command(repo, "git", "add", ".")
    command(repo, "git", "-c", "user.name=F", "-c", "user.email=f@example.invalid",
            "commit", "-q", "--allow-empty", "-m", "base")
    return repo

def write_records(run, *records):
    (run / "tasks").mkdir(parents=True)
    for i, record in enumerate(records):
        (run / "tasks" / f"t{i}-1.json").write_text(json.dumps(record))

def state():
    return json.loads(state_file.read_text())

def set_state(**changes):
    state_file.write_text(json.dumps(state() | changes))

def archived():
    return sorted(t["id"] for t in state()["threads"] if t["archived"])

archive = project / "bin/corral-archive-sessions"
repo = fixture("project with space")
done = root / "worktrees/task-A"         # implementer worktree, removed by teardown
kept = root / "worktrees/task-B"         # still present: may be in use
kept.mkdir(parents=True)
elsewhere = root / "worktrees/unrecorded"  # deleted, but not this batch's
run = root / "worktrees/_runs/batch"
write_records(run,
              dict(repo=str(repo), worktree=str(done), cwd=str(done)),
              dict(repo=str(repo), task="review", attempt=2, worktree=None, cwd=str(done)),
              dict(repo=str(repo), worktree=str(kept), cwd=str(kept)),
              dict(repo=str(repo), worktree=None))                  # older record without cwd
log = run / "STATE.md"
original = "批次记录\r\nno final newline".encode()
log.write_bytes(original)
threads = [dict(id="impl", cwd=str(done), archived=False),
           dict(id="review", cwd=str(done), archived=False),
           dict(id="old", cwd=str(done), archived=True),
           dict(id="live", cwd=str(kept), archived=False),
           dict(id="foreign", cwd=str(elsewhere), archived=False)]
state_file.write_text(json.dumps(dict(threads=threads, calls=[])))

# Opt-in and record ownership come first.
disabled = fixture("not-enabled", enabled=False)
command(disabled, archive, "--run-dir", run, ok=False, contains="not enabled")
other = fixture("other-project")
command(other, archive, "--run-dir", run, ok=False, contains="does not belong")
command(repo, archive, "--run-dir", root / "missing", ok=False, contains="no task records")
assert state()["calls"] == []

# A noisy early exit must block with the real exit code and only the stderr tail.
set_state(early_exit=True)
error = command(repo, archive, "--run-dir", run, "--apply", ok=False).stderr
assert "BLOCK archive-sessions: codex app-server exited during initialize (exit=1)" in error
assert "sandbox denied" in error and "discard me" not in error and len(error) < 1200
assert state()["calls"] == [] and archived() == ["old"]
set_state(early_exit=False)

# 'initialized' is a notification: only a write failure can report this method.
set_state(broken_pipe=True)
error = command(repo, archive, "--run-dir", run, "--apply", ok=False).stderr
assert "exited during initialized (exit=7): input closed" in error, error
assert state()["calls"] == ["initialize"] and archived() == ["old"]

# EOF without exit: the mock stays alive until the client closes stdin.
set_state(broken_pipe=False, close_stdout=True, calls=[])
error = command(repo, archive, "--run-dir", run, "--apply", ok=False).stderr
assert "closed the pipe during initialize without exiting: waiting for stdin EOF" in error, error
assert state()["calls"] == ["initialize"] and archived() == ["old"]

# Shorten only the queue timeout in a disposable copy.
short = root / "short-timeout"
source = archive.read_text()
assert source.count("self.lines.get(timeout=60)") == 1
short.write_text(source.replace("self.lines.get(timeout=60)", "self.lines.get(timeout=1)"))
short.chmod(0o755)
set_state(close_stdout=False, no_answer=True, calls=[])
error = command(repo, short, "--run-dir", run, "--apply", ok=False).stderr
assert "BLOCK archive-sessions: codex app-server did not answer initialize" in error, error
assert "no reply" in error and "discard me" not in error and len(error) < 1200, error
assert state()["calls"] == ["initialize"] and archived() == ["old"]
set_state(no_answer=False, calls=[])

# Preview lists only sessions in this batch's deleted directories, across pages.
out = command(repo, archive, "--run-dir", run, contains="preview: 2 Codex session(s) in 1 deleted").stdout
assert "would archive impl" in out and "would archive review" in out and "skip t3-1.json" in out
assert "live" not in out and "foreign" not in out and archived() == ["old"]
assert state()["calls"][:2] == ["initialize", "initialized"]
assert log.read_bytes() == original

# Refuse unsafe destinations before any archive call, even a writable FIFO.
def blocked_state():
    command(repo, archive, "--run-dir", run, "--apply", ok=False, contains="STATE.md")
    assert archived() == ["old"] and not any(c.startswith("archive ") for c in state()["calls"])

saved = log.rename(run / "saved")
blocked_state()
assert not log.exists()
log.symlink_to(saved)
blocked_state()
assert saved.read_bytes() == original
log.unlink()
os.mkfifo(log)
reader = os.open(log, os.O_RDONLY | os.O_NONBLOCK)
try:
    blocked_state()
finally:
    os.close(reader)
log.unlink()
saved.rename(log)
log.chmod(0o444)
blocked_state()
log.chmod(0o644)

command(repo, archive, "--run-dir", run, "--apply", contains="archived 2 Codex session(s)")
assert archived() == ["impl", "old", "review"]
recorded = log.read_bytes()
assert recorded.startswith(original)
header, *rows = recorded[len(original):].decode().strip().splitlines()
assert re.fullmatch(r"## Archived Codex sessions \(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ\)", header)
assert rows == [f"- {session} tasks=t0-1,review-2 cwd={done} restore: codex unarchive {session}"
                for session in ("impl", "review")]
command(repo, archive, "--run-dir", run, "--apply", contains="archived 0 Codex session(s)")
assert log.read_bytes() == recorded
assert [c for c in state()["calls"] if c.startswith("archive ")] == ["archive impl", "archive review"]

# Anything unexpected from codex blocks instead of guessing.
for thread in threads:  # restore the initial sessions
    thread["archived"] = thread["id"] == "old"
state_file.write_text(json.dumps(dict(threads=threads, calls=[], stray=True)))
command(repo, archive, "--run-dir", run, "--apply", ok=False, contains="outside the batch")
assert archived() == ["old"]
set_state(stray=False, list_error=True)
command(repo, archive, "--run-dir", run, "--apply", ok=False, contains="list failed")
set_state(list_error=False, archive_fail="impl")
command(repo, archive, "--run-dir", run, "--apply", ok=False, contains="BLOCK archive-sessions")
assert archived() == ["old"]
assert log.read_bytes() == recorded  # No heading before the first success.

set_state(archive_fail="review")
command(repo, archive, "--run-dir", run, "--apply", ok=False, contains="BLOCK archive-sessions")
assert archived() == ["impl", "old"]
partial = log.read_bytes()
assert partial.startswith(recorded)
assert partial[len(recorded):].decode().strip().splitlines()[1:] == rows[:1]

# Fail the first STATE.md append or allow only a short write.
fail_write = """
import os, runpy, sys
_, fault, log, *sys.argv = sys.argv
write = os.write
def inject(fd, data):
    if os.path.samefile(fd, log):
        if fault == "error":
            raise OSError("mock disk full")
        data = data[:1]
    return write(fd, data)
os.write = inject
runpy.run_path(sys.argv[0], run_name="__main__")
"""
for fault in ("error", "short"):
    set_state(threads=threads, calls=[], archive_fail=None)
    error = command(repo, sys.executable, "-c", fail_write, fault, log, archive, "--run-dir", run, "--apply",
                    ok=False, contains="BLOCK archive-sessions").stderr
    assert "STATE.md" in error and "codex unarchive impl" in error, error
    assert archived() == ["impl", "old"] and "archive review" not in state()["calls"]

# Without codex, or with no deleted directory, there is nothing to do.
bare = root / "bare-bin"
bare.mkdir()
for tool in ("git", "python3"):
    (bare / tool).symlink_to(shutil.which(tool))
command(repo, archive, "--run-dir", run, contains="codex not installed", extra_env=dict(PATH=str(bare)))
done.mkdir()
command(repo, archive, "--run-dir", run, contains="no deleted launch directories")
print("PASS archive-sessions fixtures")
PY
