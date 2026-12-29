#!/bin/bash
# Reconcile disposable Git resources against a read-only mock hc.
set -euo pipefail
project=$(cd "$(dirname "$0")/.." && pwd -P)
exec python3 - "$project/bin/corral-status" <<'PY'
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

command = sys.argv[1]
root = Path(tempfile.mkdtemp(prefix="corral-status.")).resolve()
repo = root / "project with spaces"
repo.mkdir()
run = root / "runs" / "batch"
tasks = run / "tasks"
tasks.mkdir(parents=True)
state = root / "mock.json"
env = dict(HOME=str(root), PATH=f"{root}:{os.environ['PATH']}", MOCK=str(state),
           GIT_CONFIG_GLOBAL="/dev/null", GIT_CONFIG_NOSYSTEM="1")
mock = root / "hc"
mock.write_text('''#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
data = json.loads(Path(os.environ["MOCK"]).read_text())
args = sys.argv[1:]
if os.getenv("FAIL") == args[0]:
    print("socket error", file=sys.stderr)
    sys.exit(int(os.getenv("CODE", "7")))
if os.getenv("BAD") == args[0]:
    print(os.environ["OUTPUT"])
    sys.exit(0)
if args[:2] == ["get", "--json"]:
    if args[2] not in data:
        sys.exit(3)
    print(json.dumps(data[args[2]]))
elif args[:3] == ["ls", "--all", "--json"]:
    repo = str(Path.cwd())
    assert args[3:] == ["--label", "corral.repo=" + repo, "--label", "corral.batch=batch"]
    if "AT_LS" in os.environ:
        data = json.loads(os.environ["AT_LS"])
        Path(os.environ["MOCK"]).write_text(os.environ["AT_LS"])
    # hc ls returns summaries. Only hc get supplies identity fields.
    summaries = [dict(address=t["address"], agent="sh", cwd=repo, parent="t0",
                      state=t["state"], status=t.get("status", ""), template="fixture",
                      turn=1, where="local")
                 for t in data.values() if t["labels"].get("corral.repo") == repo
                 and t["labels"].get("corral.batch") == "batch"]
    listing = dict(terminals=summaries)
    if os.getenv("HIDDEN") != "absent":
        listing["hidden_finished"] = json.loads(os.getenv("HIDDEN", "0"))
    print(json.dumps(listing))
    if "AFTER_LS" in os.environ:
        Path(os.environ["MOCK"]).write_text(os.environ["AFTER_LS"])
else:
    Path(os.environ["MOCK"]).with_suffix(".unexpected").write_text(str(args))
    sys.exit("unexpected hc command: " + str(args))
''')
mock.chmod(0o755)

def git(*args, cwd=repo):
    return subprocess.check_output(["git", *args], cwd=cwd, env=env, text=True).strip()

git("init", "-q", "--template=", "-b", "main")
(repo / "tracked").write_text("base")
git("add", "tracked")
git("-c", "user.name=Fixture", "-c", "user.email=test@example.invalid",
    "commit", "-q", "--allow-empty", "-m", "base")
base = git("rev-parse", "HEAD")
wt = root / "worktree"
git("worktree", "add", "-q", "-b", "task/a", wt)
record = dict(repo=str(repo), batch="batch", task="A", attempt=2, terminal="t1",
              launch_status="launched", created_ms=42, worktree_status="created",
              worktree=str(wt), branch="task/a", hc_env=dict(HC_SOCKET=None, HC_SESSION=None))
labels = {"corral.repo": str(repo), "corral.batch": "batch", "corral.task": "A", "corral.attempt": "2"}
term = dict(address="t1", created_ms=42, labels=labels, state="live", status="working")

def check(records, terms, *reasons, args=(), extra=None):
    for old in tasks.iterdir():
        old.unlink()
    for r in records:
        (tasks / f"{r['task']}-{r['attempt']}.json").write_text(json.dumps(r))
    state.write_text(json.dumps(terms))
    def snapshot():
        return {p: (p.read_bytes(), p.stat().st_mtime_ns) for p in tasks.iterdir()}
    before = snapshot()
    result = subprocess.run([command, "--run-dir", run, *args], env=env | (extra or {}),
                            cwd=repo, capture_output=True, text=True)
    print(result.stdout + result.stderr, end="", flush=True)
    assert before == snapshot()
    assert not state.with_suffix(".unexpected").exists()
    lines = result.stdout.splitlines()
    assert result.returncode == int(bool(reasons)), result
    issues = [line for line in lines if line.startswith("RECONCILE ")]
    assert len(issues) == len(reasons), issues
    for reason in reasons:
        assert any(reason in issue for issue in issues), reason
    assert lines[-1] == (f"BLOCK status: {len(reasons)} to reconcile" if reasons
                         else f"PASS status tasks={len(records)}")
    rows = [line for line in lines if line.startswith("task=")]
    assert len(rows) == len(records)
    return rows

# An active recorded terminal must pass with an identity-free listing.
row, = check([record], {"t1": term})
for field in ("task=A/2", "launch_status=launched", "terminal=t1", "state=live", "status=working",
              f"worktree={wt} exists=yes HEAD={base} clean=yes", "branch=task/a exists=yes merged=yes",
              "teardown=no"):
    assert field in row, field

empty = root / "empty" / "batch"
empty.mkdir(parents=True)
for directory in (empty, run):
    result = subprocess.run([command, "--run-dir", directory], cwd=wt, env=env,
                            capture_output=True, text=True)
    print(result.stdout + result.stderr, end="", flush=True)
    assert result.returncode == 1 and "main checkout" in result.stdout, result
    assert "BLOCK status: 1 to reconcile" in result.stdout and "task=" not in result.stdout

for flag in ("assume-unchanged", "skip-worktree"):
    git("update-index", "--" + flag, "tracked", cwd=wt)
    for content in ("base", "hidden"):
        (wt / "tracked").write_text(content)
        row, = check([record], {"t1": term}, "tracked")
        assert "clean=no" in row and (wt / "tracked").read_text() == content
    (wt / "tracked").write_text("base")
    git("update-index", "--no-" + flag, "tracked", cwd=wt)
    row, = check([record], {"t1": term})
    assert "clean=yes" in row

# Active work can be dirty and not yet merged. Both are observations.
git("-c", "user.name=Fixture", "-c", "user.email=test@example.invalid",
    "commit", "-q", "--allow-empty", "-m", "candidate", cwd=wt)
(wt / "new").write_text("keep")
row, = check([record], {"t1": term})
assert "clean=no" in row and "merged=no" in row and git("rev-parse", "HEAD", cwd=wt) in row
row, = check([record], {"t1": term}, args=("--main", "refs/heads/task/a"))
assert "merged=yes" in row and (wt / "new").read_text() == "keep"

# Accumulate independent discrepancies on the same record.
missing = dict(record, worktree=str(root / "gone"), branch="gone")
check([missing], {}, "worktree missing", "branch missing", "terminal missing")
removed = dict(missing, worktree_removed=True, branch_removed=True, terminal_removed=True,
               torn_down_at="2026-01-01T00:00:00Z")
row, = check([removed], {})
assert "teardown=yes" in row and row.count("exists=no") == 2
# A torn-down attempt keeps its failed launch as history; a live one still needs reconciling.
row, = check([dict(removed, launch_status="incomplete")], {})
assert "launch_status=incomplete" in row
check([dict(record, resend_status="sending")], {"t1": term}, "resend outcome unknown")
check([dict(record, launch_status="incomplete", resend_status="unknown")], {"t1": term},
      "resend outcome unknown", "launch incomplete")
# --all must not hide finished terminals: one could be unrecorded.
check([record], {"t1": term}, "hidden_finished=2", extra={"HIDDEN": "2"})
check([record], {"t1": term}, "hidden_finished='0'", extra={"HIDDEN": '"0"'})
check([record], {"t1": term}, "hidden_finished=None", extra={"HIDDEN": "null"})
check([record], {"t1": term}, "hidden_finished=None", extra={"HIDDEN": "absent"})
check([record], {"t1": term}, "hidden_finished=None", extra={"BAD": "ls", "OUTPUT": '[{"address":"t1"}]'})
# Exit 3 only establishes absence for an individual get, never for ls.
check([removed], {}, "hc ls exit=3", extra={"FAIL": "ls", "CODE": "3"})
check([dict(record, worktree_removed=True, branch_removed=True, terminal_removed=True)],
      {"t1": term}, "worktree marked removed", "branch marked removed", "terminal marked removed")
check([dict(record, worktree_removing=True, branch_removing=True, terminal_removing=True)],
      {"t1": term}, "worktree_removing", "branch_removing", "terminal_removing")
check([dict(missing, worktree_removing=True)], {"t1": term},
      "worktree_removing", "worktree missing", "branch missing")
# A reused address is not evidence that the removed terminal survived.
check([removed], {"t1": dict(term, created_ms=43)}, "unrecorded terminal")
check([removed], {"t1": dict(term, labels=labels | {"corral.batch": "other"})})
row, = check([removed], {"t1": dict(term, created_ms=43, state="finished", status="done")},
             "unrecorded terminal")
assert "state=finished status=done" in row and "address=reused" in row and "absent" not in row, row
check([dict(removed, worktree=str(wt / "new"))], {}, "worktree marked removed")
check([removed], {"t1": {"address": "t1", "state": "live", "labels": labels}}, "identity")
review = dict(record, task="R", terminal="t2", worktree_status="none", worktree=None, branch=None)
review_term = dict(term, address="t2", labels=labels | {"corral.task": "R"}, state="finished")
rows = check([review, removed], {"t2": review_term})
assert "worktree=- branch=-" in rows[1] and "state=finished" in rows[1]

# Another active attempt can account for a reused address, but only with its exact identity.
replacement = dict(review_term, address="t1")
check([removed], {"t1": replacement}, "unrecorded terminal: t1")
check([removed, dict(review, terminal="t1")], {"t1": replacement})
check([removed], {"t1": term}, "terminal marked removed but still exists: t1 (unrecorded terminal")
for changed in (replacement, dict(term, created_ms=43),
                dict(term, labels=labels | {"corral.attempt": "3"})):
    check([record], {"t1": term}, "unrecorded terminal: t1",
          extra={"AFTER_LS": json.dumps({"t1": changed})})

pending = dict(record, launch_status="pending", worktree_status="creating")
del pending["terminal"], pending["created_ms"]
check([pending], {}, "pending", "creating")
check([dict(pending, launch_status="launching", worktree_status="created")], {}, "launching")
check([dict(pending, launch_status="launching", worktree_status="created", terminal="t1")],
      {"t1": term}, "launching")
check([dict(pending, launch_status="launching", worktree_status="created", terminal="t1")],
      {"t1": replacement}, "launching", "identity mismatch: t1 (unrecorded terminal")
check([dict(record, launch_status="incomplete")], {"t1": term}, "incomplete")
check([dict(record, repo=str(root / "other"))], {"t1": dict(term, labels=labels | {
    "corral.repo": str(root / "other")})}, "other repository")
for key in ("HC_SESSION", "HC_SOCKET"):
    check([record], {"t1": term}, key, extra={key: "different"})
check([record], {"t1": dict(term, created_ms=43)}, "identity mismatch")
for key in labels:
    check([record], {"t1": dict(term, labels=labels | {key: "different"})}, "identity mismatch")

# List finished terminals too. No records can remain after a lost task file.
orphan = dict(term, address="t7", state="finished")
unrelated = dict(term, address="t8", labels=labels | {"corral.batch": "different"})
check([record], {"t1": term, "t7": orphan, "t8": unrelated}, "unrecorded terminal: t7")
check([], {"t7": orphan}, "unrecorded terminal: t7")
check([], {"t8": unrelated})
# A listed address may disappear or move to a different batch before get.
check([], {"t7": orphan}, extra={"AFTER_LS": "{}"})
check([], {"t7": orphan}, extra={"AFTER_LS": json.dumps({"t7": dict(unrelated, address="t7")})})
check([], {"t7": orphan}, "hc get", extra={"FAIL": "get"})
for bad_labels in ({}, labels | {"corral.repo": None}, labels | {"corral.batch": ""}):
    check([], {"t7": orphan}, "hc get", extra={"AFTER_LS": json.dumps({
        "t7": dict(orphan, labels=bad_labels)})})
for output in ("{", "null", "{}", json.dumps(dict(orphan, address="wrong")),
               json.dumps(dict(orphan, labels=None)), json.dumps(dict(orphan, created_ms=None))):
    check([], {"t7": orphan}, "hc get", extra={"BAD": "get", "OUTPUT": output})

# Fail closed without losing the other observations or subsequent rows.
for action in ("get", "ls"):
    check([record], {"t1": term}, f"hc {action} exit=7", extra={"FAIL": action})
    for output in ("{", "null", "{}"):
        check([record], {"t1": term}, f"hc {action}", extra={"BAD": action, "OUTPUT": output})
check([missing, review], {"t2": review_term}, "hc get", "worktree missing", "branch missing", "hc get",
      extra={"FAIL": "get"})
check([record], {"t1": term}, "git merge-base", args=("--main", "absent"))
check([record], {"t1": term}, "hc ls", extra={"BAD": "ls", "OUTPUT": '[{"address":["t1"]}]'})
check([record], {"t1": term}, "hc get", extra={"BAD": "get", "OUTPUT": json.dumps(dict(term, state=1))})

# A directory left in place may resolve to a parent checkout or a different repository.
(repo / "sub").mkdir()
git("clone", "-q", "--no-local", repo, root / "other")
for path in (repo / "sub", root / "other"):
    check([dict(record, worktree=str(path))], {"t1": term}, "worktree missing")
check([dict(record, worktree=None)], {"t1": term}, "invalid record")
check([dict(record, branch=None)], {"t1": term}, "invalid record")
check([dict(record, worktree_removed="false", worktree=str(root / "gone"))], {"t1": term},
      "invalid record")
check([dict(record, created_ms=None)], {"t1": term}, "launch outcome unknown")
check([record], {"t1": term}, "unrecorded terminal: t7",
      extra={"AT_LS": json.dumps({"t7": orphan})})
# Restore the original mock terminal after the listing changed.
state.write_text(json.dumps({"t1": term}))
(tasks / "bad.json").write_text("{")
for directory in (run, root / "absent"):
    result = subprocess.run([command, "--run-dir", directory], cwd=repo, env=env,
                            capture_output=True, text=True)
    assert result.returncode == 1 and "BLOCK status: 1 to reconcile" in result.stdout, result
    assert "RECONCILE " in result.stdout and "Traceback" not in result.stderr
# Closure depends on actual resources, even when removal flags disagree.
closed = ("--closed",)
for entry in (record, dict(removed, branch="task/a", worktree=str(wt))):
    check([entry], {"t1": term}, "worktree remains", "branch remains", "terminal remains", args=closed)
check([removed], {}, args=closed)
row, = check([missing], {}, args=closed)
assert "WARN" in row and "cannot prove" in row
check([missing], {"t1": dict(term, created_ms=43, labels=labels | {"corral.batch": "other"})}, args=closed)
check([removed], {"t1": orphan | {"address": "t1", "created_ms": 43}}, "unrecorded", args=closed)
for action in ("get", "ls"):
    check([removed], {}, "hc " + action, args=closed, extra={"FAIL": action})
check([removed], {}, "hidden_finished", args=closed, extra={"HIDDEN": "1"})
git("branch", "task/only")
check([dict(removed, branch="task/only")], {}, "branch remains", args=closed)
check([dict(removed, worktree=str(wt))], {}, "worktree remains", args=closed)
check([removed], {"t1": term}, "terminal remains", args=closed)
check([removed], {"t7": orphan}, "unrecorded", args=closed)
check([dict(removed, created_ms=None)], {}, "unknown", args=closed)
check([removed], {}, "terminal remains", args=closed, extra={"AT_LS": json.dumps({"t1": term})})
check([dict(removed, branch="bad name")], {}, "git check-ref-format", args=closed)
# The directory is gone but its Git registration still counts.
stale = root / 'stale "tree" 雪\npath'
git("worktree", "add", "-q", "--detach", stale)
stale.rename(root / "moved")
check([dict(removed, worktree=str(stale))], {}, "worktree remains", args=closed)
# A task worktree may have moved since the record was written.
moved = root / "task moved"
git("worktree", "add", "-q", "-b", "task/moved", moved)
git("update-ref", "-d", "refs/heads/task/moved")
check([dict(removed, branch="task/moved")], {}, str(moved), args=closed)
git("branch", "integration/batch")
check([removed], {})
check([], {}, "integration/batch", args=closed)
integration = root / "integration tree"
git("worktree", "add", "-q", integration, "integration/batch")
integration.rename(root / "relocated")
check([removed], {}, str(integration), "branch remains: integration/batch", args=closed)
git("update-ref", "-d", "refs/heads/integration/batch")
check([removed], {}, str(integration), args=closed)
print("PASS status fixtures")
PY
