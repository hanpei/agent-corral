#!/bin/bash
# Check the first worktree in a batch against a disposable Git registry.
set -euo pipefail
project=$(cd "$(dirname "$0")/.." && pwd -P)
exec python3 - "$project/bin/corral-spawn" <<'PY'
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

spawn = sys.argv[1]
root = Path(tempfile.mkdtemp(prefix="corral-leftovers.")).resolve()
repo = root / "main checkout"
profile = repo / "docs/agents/workflow-profile.md"
profile.parent.mkdir(parents=True)
profile.write_text("agent-corral: enabled\n")
ticket = root / "ticket"
ticket.write_text("Allowed paths:\n- tracked\n")
calls = root / "calls"
calls.touch()
env = dict(HOME=str(root), PATH=f"{root}:{os.environ['PATH']}", CALLS=str(calls),
           GIT_CONFIG_GLOBAL="/dev/null", GIT_CONFIG_NOSYSTEM="1")
mock = root / "hc"
mock.write_text('''#!/usr/bin/env python3
import json, os, sys
with open(os.environ["CALLS"], "a") as log:
    print(sys.argv, file=log)
args = sys.argv[1:]
assert args[0] == "run"
labels = dict(args[i+1].split("=", 1) for i, arg in enumerate(args) if arg == "--label")
print(json.dumps(dict(address="t1", created_ms=1, argv=[], labels=labels,
                      first_message=dict(sent=True, started=True))))
''')
mock.chmod(0o755)

def git(*args):
    return subprocess.check_output(["git", *args], cwd=repo, env=env, text=True).strip()

git("init", "-q", "--template=", "-b", "task/primary")
git("add", ".")
git("-c", "user.name=Fixture", "-c", "user.email=test@example.invalid", "commit", "-qm", "base")
base = git("rev-parse", "HEAD")
run = root / "trees/_runs/sample"
tasks = run / "tasks"

def launch(task, *args, ok=True):
    result = subprocess.run([spawn, "--run-dir", run, "--batch", "sample", "--task", task,
                             "--contract", ticket, "--template", "fixture", "--parent", "t0",
                             "--base", base, *args], cwd=repo, env=env, capture_output=True, text=True)
    print(result.stdout + result.stderr, end="", flush=True)
    assert result.returncode == (0 if ok else 1) and "Traceback" not in result.stderr, result
    return result.stderr

def blocked():
    def snapshot():
        return (calls.read_bytes(), {p: p.read_bytes() for p in tasks.glob("*.json")},
                git("worktree", "list", "--porcelain", "-z"), git("show-ref"))
    before = snapshot()
    err = launch("first", ok=False)
    assert snapshot() == before and not (root / "trees/task/sample-first-1").exists()
    assert "--allow-leftovers" in err and "user" in err and "merged" not in err
    return err

git("worktree", "add", "-q", "-b", "integration/sample", root / "current")
git("worktree", "add", "-q", "-b", "manual", root / "manual")
git("worktree", "add", "-q", "--detach", root / "detached")
near = root / "near"
git("worktree", "add", "-q", "-b", "integration/sample-next", near)
assert "integration/sample-next" in blocked()
git("worktree", "remove", near)
# A failed add leaves a creating record and must not disable the check.
launch("failed", "--worktree", ticket / "child", ok=False)
assert json.loads((tasks / "failed-1.json").read_text())["worktree_status"] == "creating"
# Other branches and detached checkouts only warn. The exact integration is exempt.
run = root / "runs/separate run"
err = launch("manual")
assert "manual" in err and "detached" in err and "integration/sample" not in err
git("worktree", "remove", root / "task/sample-manual-1")
run = tasks.parent
dirty = root / 'outside "trees" 雪\nbranch'
git("worktree", "add", "-q", "-b", "task/old", dirty)
(dirty / "untracked").touch()
assert "task/old" in blocked()
launch("review", "--no-worktree")
gone = root / "missing tree"
git("worktree", "add", "-q", "-b", "task/missing", gone)
gone.rename(root / "moved")
for repo_name, batch in ((str(repo), "other"), (str(root), "sample")):
    (tasks / "other-1.json").write_text(json.dumps(dict(repo=repo_name, batch=batch,
            worktree_status="created", worktree=str(dirty), branch="task/old")))
    err = blocked()
    assert repr(str(dirty)) in err and "dirty=yes" in err and "prunable=no" in err
    assert str(gone) in err and "task/missing" in err and "prunable=yes" in err and "dirty=unknown" in err
    assert "task/primary" not in err and "integration/sample" not in err
err = launch("first", "--allow-leftovers")
assert "task/old" in err and "task/missing" in err
assert "task/old" not in launch("second")
print("PASS leftover fixtures")
PY
