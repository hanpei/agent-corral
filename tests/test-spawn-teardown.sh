#!/bin/bash
# Real disposable Git worktrees, fake HOME and fake hc (never start real workers).
set -euo pipefail
project=$(cd "$(dirname "$0")/.." && pwd -P)
exec python3 - "$project" <<'PY'
import json
import os
import shlex
import subprocess
import sys
import tempfile
from pathlib import Path

project = Path(sys.argv[1])
root = Path(tempfile.mkdtemp(prefix="corral-spawn-tests.")).resolve()
home = root / "home"
home.mkdir()
mock = root / "mock"
mock.mkdir()
state_file = root / "hc.json"
state_file.write_text(json.dumps(dict(calls=[], terms={}, next=1, sent=True, started=True)))
env = dict(PATH=f"{mock}:{home / '.local/bin'}:{os.environ['PATH']}", HOME=str(home),
           XDG_CONFIG_HOME=str(home), GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL="/dev/null",
           GIT_TERMINAL_PROMPT="0", MOCK_HC_STATE=str(state_file))
(mock / "hc").write_text('''#!/usr/bin/env python3
import json, os, re, sys
from pathlib import Path
path = Path(os.environ["MOCK_HC_STATE"])
state = json.loads(path.read_text())
args = sys.argv[1:]
state["calls"].append(args)
def save():
    path.write_text(json.dumps(state))
def fail(kind, code):
    save()
    print(json.dumps({"error": {"kind": kind, "message": kind}}), file=sys.stderr)
    sys.exit(code)
if args[0] == "run":
    if "--name" in args:
        name = args[args.index("--name") + 1]
        if not re.fullmatch("[a-z0-9][a-z0-9_.-]{0,31}", name) or re.fullmatch("t[0-9]+", name):
            fail("invalid_params", 1)
    code = 0
    if state.get("run_errors"):
        code, stdout, stderr = state["run_errors"].pop(0)
        sys.stderr.write(stderr)
        if stdout is not None:  # None keeps the normal address and terminal creation below.
            save()
            sys.stdout.write(stdout)
            sys.exit(code)
    if state.get("raw_run_stdout") is not None:
        if state.get("raw_run_create_term"):
            tid = f"t{state['next']}"; state["next"] += 1
            state["terms"][tid] = dict(state="live", created_ms=1000 + state["next"], labels={})
        save()
        print(state["raw_run_stdout"])
        sys.exit(state.get("raw_run_code", 1))
    assert "--bg" in args and "--json" in args and "--parent" in args
    assert "--outlive-parent" in args and "--no-notify" in args
    labels = dict(args[i+1].split("=", 1) for i, v in enumerate(args[:-1]) if v == "--label")
    n = state["next"]
    state["next"] += 1
    address = f"t{n}"
    fm = {"sent": state["sent"], "started": state["started"], "turn": 1 if state["started"] else 0}
    fm = state.pop("first_message", fm)
    cwd = args[args.index("--cwd")+1]
    parent = args[args.index("--parent")+1]
    term = dict(address=address, created_ms=1000+n, labels=labels, state="live", status={"state": "idle"},
                cwd=cwd, parent=parent, template=args[-2], turn=fm["turn"],
                argv=["sh", "-c", "codex-wt --no-daemon -m test-model -c model_reasoning_effort=high"],
                first_message=fm)
    state["terms"][address] = term
    save()
    # Match real `hc run --json` compact payload (omits created_ms, argv, labels).
    compact = dict(address=address, agent="sh", cwd=cwd, first_message=fm,
                   parent=parent, state="live", template=args[-2], turn=fm["turn"])
    print(json.dumps(compact))
    sys.exit(code)
elif args[:3] == ["ls", "--all", "--json"]:
    assert not state["terms"]
    print(json.dumps(dict(hidden_finished=0, terminals=[])))
elif args[0] == "get":
    if touch := state.pop("get_touch_file", None):
        Path(touch).write_text("concurrent write")
    if state.get("get_error"):
        fail(state["get_error"], 1)
    if args[-1] not in state["terms"]:
        fail("not_found", 3)
    if state.pop("break_after_get", False):
        Path(sys.argv[0]).rename(Path(sys.argv[0]).with_name("hc.off"))
    save()
    print(json.dumps(state["terms"][args[-1]]))
elif args[0] == "send":
    address, message = args[-2:]
    status = state["terms"][address]["status"]
    status["state"] = state.pop("status_at_send", status["state"])
    if "--if" in args and status["state"] != args[args.index("--if") + 1]:
        error = {"kind": "status_mismatch", "message": f"{address} is {status['state']}, not idle"}
        if not state.pop("omit_hint", False):
            error["hint"] = "nothing was typed"
        save()
        print(json.dumps({"error": error}), file=sys.stderr)
        sys.exit(10)
    if state.get("send_unsettled"):
        state["send_unsettled"] -= 1
        save()
        print(json.dumps({"error": {"kind": "unavailable", "message": "still starting",
                                    "hint": "nothing was typed; check hc read, then retry"}}), file=sys.stderr)
        sys.exit(5)
    state.setdefault("typed", []).append([address, message])
    save()
    print(json.dumps({"started": state.get("send_started", True), "status": "idle", "turn": 1}))
elif args[0] == "kill":
    state["terms"][args[-1]]["state"] = "finished"
    save()
elif args[0] == "rm":
    assert state["terms"][args[-1]]["state"] == "finished"
    del state["terms"][args[-1]]
    save()
else:
    fail("unexpected_command", 1)
''')
(mock / "hc").chmod(0o755)

def command(cwd, *args, ok=True, contains=None, extra_env=None):
    argv = list(map(str, args))
    run_env = env if extra_env is None else (env | extra_env)
    result = subprocess.run(argv, cwd=cwd, env=run_env, text=True, capture_output=True)
    print("$ " + shlex.join(argv), flush=True)
    print(result.stdout + result.stderr, end="")
    print(f"exit={result.returncode}", flush=True)
    assert (result.returncode == 0) == ok, result
    if contains:
        assert contains in result.stdout + result.stderr, result
    return result.stdout.strip()

def git(cwd, *args, **kwargs):
    return command(cwd, "git", *args, **kwargs)

def fixture(name, enabled=True):
    repo = root / name
    repo.mkdir()
    git(repo, "init", "-b", "main", "--template=")
    git(repo, "config", "user.name", "Fixture")
    git(repo, "config", "user.email", "fixture@example.invalid")
    if enabled:
        profile = repo / "docs/agents/workflow-profile.md"
        profile.parent.mkdir(parents=True)
        profile.write_text("agent-corral: enabled\n")
    (repo / "tracked").write_text("base\n")
    git(repo, "add", ".")
    git(repo, "commit", "-m", "base")
    return repo, git(repo, "rev-parse", "HEAD")

def state():
    return json.loads(state_file.read_text())

def change_state(data):
    state_file.write_text(json.dumps(data))

def actions():
    return [a for a in state()["calls"] if a[0] in ("run", "kill", "rm")]

print(f"Fixture root: {root}", flush=True)
command(root, project / "install.sh")
repo, base = fixture("project with space")
disabled, disabled_base = fixture("not-enabled", enabled=False)
other, _ = fixture("other-project")
run = root / "worktrees" / "project" / "_runs" / "batch"
contract = root / "approved contract.md"
contract.write_text("Allowed paths:\n- tracked\n")

def spawn(task, *args, cwd=repo, attempt=1, batch="batch", commit=base, **kwargs):
    return command(cwd, "corral-spawn", "--run-dir", run, "--batch", batch, "--task", task,
                   "--attempt", attempt, "--contract", contract, "--template", "impl-high",
                   "--parent", "tparent", "--base", commit, *args, **kwargs)

def record(task, attempt=1):
    return json.loads((run / "tasks" / f"{task}-{attempt}.json").read_text())

def teardown(task, *args, cwd=repo, attempt=1, **kwargs):
    return command(cwd, "corral-teardown", "--run-dir", run, "--task", task,
                   "--attempt", attempt, *args, **kwargs)

# Opt-in before any mutation or hc call; records from another repo are refused.
spawn("disabled", cwd=disabled, commit=disabled_base, ok=False, contains="not enabled")
teardown("disabled", cwd=disabled, ok=False, contains="not enabled")
assert not run.exists() and not actions()

# Contract-only gate, full SHA and existing path/branch conflicts before launch.
spawn("bad-base", commit=base[:7], ok=False, contains="full commit SHA")
contract.write_text("Allowed paths:\n- *\n")
spawn("bad-contract", ok=False, contains="BLOCK scope")
contract.write_text("Allowed paths:\n- tracked\n")
occupied = root / "occupied"
occupied.mkdir()
spawn("collision", "--worktree", occupied, ok=False, contains="already exists")
git(repo, "branch", "task/existing")
spawn("existing", "--branch", "task/existing", ok=False)
assert not actions()
git(repo, "branch", "-d", "task/existing")

# A clear collision permits one unnamed run for the same task and first message.
taken = json.dumps(dict(error=dict(kind="name_taken", hint="pick another name, or kill the one holding it",
                                   message='a live terminal is already named "batch-taken-1"')))
collision = (1, "", taken)
change_state(state() | dict(run_errors=[collision]))
spawn("taken", contains="retrying without --name")
first, retry, inspect = state()["calls"]
assert first[:5] == ["run", "--bg", "--json", "--name", "batch-taken-1"], first
assert retry == first[:3] + first[5:], retry
task = record("taken")
assert task["worktree_status"] == "created" and Path(task["worktree"]).is_dir()
assert task["launch_status"] == "launched" and task["message"] == retry[-1]
assert list(state()["terms"]) == [task["terminal"]] and inspect == ["get", "--json", task["terminal"]]
teardown("taken", contains="PASS teardown")
command(repo, "corral-status", "--run-dir", run, "--closed", contains="PASS status tasks=1")

# A full attempt suffix needs at least one leading alphanumeric character.
for batch, task_id, attempt, expected in (
        ("_ops", "Ops_A", 1, "ops-ops_a-1"),
        ("x" * 1000, "long", 12, "x" * 29 + "-12"),
        ("7batch", "fits", 10**29, "7-" + str(10**29)),
        ("batch", "full", 10**30, None),
        ("batch", "overflow", 10**40, None),
        ("__-.", "__", 1, None)):
    before = len(state()["calls"])
    spawn(task_id, "--no-worktree", batch=batch, attempt=attempt,
          contains="without --name" if expected is None else "PASS spawn")
    launch, inspect = state()["calls"][before:]
    assert launch[0] == "run"
    if expected is None:
        assert "--name" not in launch
    else:
        assert launch[3:5] == ["--name", expected], launch
    task = record(task_id, attempt)
    term = state()["terms"][task["terminal"]]
    assert inspect == ["get", "--json", task["terminal"]] and task["launch_status"] == "launched"
    assert task["batch"] == batch and task["attempt"] == attempt and task["message"] == launch[-1]
    assert task["created_ms"] == term["created_ms"] and task["argv"] == term["argv"]
    assert term["labels"]["corral.attempt"] == str(attempt)
    teardown(task_id, attempt=attempt, contains="PASS teardown")

before = len(state()["calls"])
change_state(state() | dict(run_errors=[collision]))
spawn("unnamed", "--no-worktree", attempt=10**31, ok=False, contains="without --name")
launch, = state()["calls"][before:]
assert launch[0] == "run" and "--name" not in launch and not state()["terms"]
task = record("unnamed", 10**31)
assert task["launch_status"] == "launching" and "terminal" not in task

for case, responses in (
        ("ordinary", [(1, "", '{"error":{"kind":"unavailable"}}')]),
        ("text", [(1, "", "name_taken")]),
        ("unknown", [(1, "partial", taken)]),
        ("mixed", [(1, "", '{"address":"t5","error":{"kind":"name_taken"}}')]),
        ("extra", [(1, "", '{"error":{"kind":"name_taken","address":"t5"}}')]),
        ("duplicate", [(1, "", '{"error":{"kind":"other","kind":"name_taken"}}')]),
        ("zero", [(0, taken, "")]),
        ("twice", [(1, taken, ""), collision])):
    before = len(state()["calls"])
    change_state(state() | dict(run_errors=responses))
    spawn(case, "--no-worktree", ok=False, contains="BLOCK spawn")
    calls = state()["calls"][before:]
    assert [c[0] for c in calls] == ["run"] * len(responses) and not state()["terms"], calls
    if case == "twice":
        assert calls[1] == calls[0][:3] + calls[0][5:], calls
    task = record(case)
    assert task["launch_status"] == "launching" and "terminal" not in task

# Nonzero exit with an address still follows the identity and incomplete-delivery path.
before = len(state()["calls"])
change_state(state() | dict(run_errors=[(1, None, taken)]))
spawn("address", "--no-worktree", ok=False, contains="delivery incomplete")
task = record("address")
assert [c[0] for c in state()["calls"][before:]] == ["run", "get"]
term = state()["terms"][task["terminal"]]
assert task["launch_status"] == "incomplete" and task["first_message"] == term["first_message"]
assert task["created_ms"] == term["created_ms"] and task["argv"] == term["argv"]
teardown("address", contains="PASS teardown")

# Default path/branch, launch label/argv, exact attempt and cleanup checks.
spawn("A", contains="PASS spawn")
a = record("A")
wt = Path(a["worktree"])
assert wt == run.parent.parent / a["branch"] and wt.is_dir() and a["cwd"] == str(wt)
assert a["base"] == base and a["repo"] == str(repo) and a["attempt"] == 1
assert a["contract"] == str(contract) and a["launch_config"] == dict(model="test-model", effort="high")
term = state()["terms"][a["terminal"]]
assert term["cwd"] == str(wt)
assert term["labels"] == {"corral." + k: str(a[k]) for k in ("repo", "batch", "task", "attempt")}
assert str(contract) in actions()[-1][-1] and base in actions()[-1][-1] and str(run) in actions()[-1][-1]
run_args = actions()[-1]
assert run_args[run_args.index("--name") + 1] == "batch-a-1", run_args
# Preserve the naming style and reject names that look like terminal addresses after truncation.
import importlib.machinery, importlib.util
sys.dont_write_bytecode = True
loader = importlib.machinery.SourceFileLoader("corral_spawn", str(project / "bin/corral-spawn"))
module = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
loader.exec_module(module)
name = module.terminal_name
assert name("T7") is None and name("T" + "1" * 31 + "-tail") is None
assert name("Alpha.Beta-T12", "-3") == "alpha-beta-t12-3"
long = name("x" * 40 + "-Task", "-12")
assert len(long) == 32 and long.endswith("-12") and long.startswith("x"), long
before = actions()
spawn("A", ok=False, contains="already recorded")
teardown("A", cwd=other, ok=False, contains="does not belong")
assert actions() == before

(wt / "new untracked").write_text("preserve\n")
teardown("A", ok=False, contains="dirty worktree")
assert (wt / "new untracked").exists() and actions() == before
(wt / "new untracked").unlink()
# Ignored files must also block teardown rather than being silently deleted.
exclude = repo / ".git/info/exclude"
exclude.parent.mkdir(parents=True, exist_ok=True)
exclude.write_text("*.secret\n")
(wt / "keep.secret").write_text("user secret\n")
teardown("A", ok=False, contains="dirty worktree")
assert (wt / "keep.secret").exists() and actions() == before
(wt / "keep.secret").unlink()
(wt / "tracked").write_text("candidate\n")
teardown("A", ok=False, contains="dirty worktree")
assert wt.exists() and actions() == before
git(wt, "add", "tracked")
git(wt, "commit", "-m", "candidate")
candidate = git(wt, "rev-parse", "HEAD")
git(repo, "branch", "integration/batch", candidate)
teardown("A", ok=False, contains="not merged")
teardown("A", "--main", "integration/batch", ok=False, contains="not integration")
assert wt.exists() and actions() == before
command(repo, "corral-ff", base, candidate, contains="PASS ff")
teardown("A", contains="PASS teardown")
assert not wt.exists() and record("A")["torn_down_at"]
assert actions()[-2:] == [["kill", a["terminal"]], ["rm", a["terminal"]]]
git(repo, "show-ref", "--verify", "--quiet", "refs/heads/" + a["branch"], ok=False)

# Failed initial delivery still records terminal/worktree; no automatic resend.
data = state()
data["sent"] = False
change_state(data)
spawn("B", attempt=2, commit=candidate, ok=False, contains="delivery incomplete")
b = record("B", 2)
assert b["terminal"] in state()["terms"] and Path(b["worktree"]).is_dir() and b["created_ms"]
before = actions()
spawn("B", attempt=2, commit=candidate, ok=False, contains="already recorded")
assert actions() == before
teardown("B", attempt=2, contains="PASS teardown")
assert not Path(b["worktree"]).exists()

# No-worktree launch uses the caller's exclusive cwd but never deletes it.
data = state()
data["sent"] = True
change_state(data)
# A read-only worker may only start in a checkout of this repository.
before = actions()
plain = root / "plain dir"
plain.mkdir()
foreign = root / "foreign repo"
git(root, "init", "-q", "--template=", str(foreign))
for directory in (plain, foreign):
    spawn("stray", "--no-worktree", "--worktree", directory, commit=candidate,
          ok=False, contains="not a checkout of this repository")
assert actions() == before and not (run / "tasks/stray-1.json").exists()

isolated = root / "exclusive verifier"
git(repo, "worktree", "add", "-q", "--detach", str(isolated), candidate)
(isolated / "evidence").write_text("retain\n")
spawn("review", "--no-worktree", "--worktree", isolated, "--message", "review candidate",
      commit=candidate, contains="PASS spawn")
r = record("review")
assert r["worktree"] is None and r["branch"] is None and r["cwd"] == str(isolated)
assert state()["terms"][r["terminal"]]["cwd"] == str(isolated)
assert actions()[-1][-1] == "review candidate"
t = r["terminal"]
before = actions()
for key in ("repo", "batch", "task", "attempt"):
    data = state()
    data["terms"][t]["labels"]["corral." + key] = "wrong"
    change_state(data)
    teardown("review", ok=False, contains="identity mismatch")
    assert actions() == before
    data = state()
    data["terms"][t]["labels"]["corral." + key] = str(r[key])
    change_state(data)
data = state()
data["terms"][t]["created_ms"] += 1
change_state(data)
teardown("review", ok=False, contains="identity mismatch")
assert actions() == before
data = state()
data["terms"][t]["created_ms"] = r["created_ms"]
data["get_error"] = "socket_error"
change_state(data)
teardown("review", ok=False, contains="socket_error")
assert actions() == before
data = state()
del data["get_error"]
del data["terms"][t]  # explicit not_found is safe to skip
change_state(data)
teardown("review", contains="terminal not found")
assert record("review")["torn_down_at"] and (isolated / "evidence").exists() and actions() == before

spawn("finished", "--no-worktree", commit=candidate, contains="PASS spawn")
f = record("finished")
data = state()
data["terms"][f["terminal"]]["state"] = "finished"
change_state(data)
before = actions()
teardown("finished", contains="PASS teardown")
assert actions() == before + [["rm", f["terminal"]]]

# Non-JSON hc run output leaves launch_status=launching; teardown must refuse to drop worktree.
data = state()
data["raw_run_stdout"] = "plain error text"
data["raw_run_code"] = 2
data["raw_run_create_term"] = True
change_state(data)
spawn("badjson", commit=candidate, ok=False, contains="invalid JSON (exit=2)")
bad = record("badjson")
assert bad["launch_status"] == "launching" and "terminal" not in bad and Path(bad["worktree"]).is_dir()
teardown("badjson", ok=False, contains="launch outcome unknown")
assert Path(bad["worktree"]).is_dir()
git(repo, "worktree", "remove", bad["worktree"])
git(repo, "branch", "-d", bad["branch"])

# Failing post-checkout hook still leaves task/attempt recorded before worktree creation.
data = state()
del data["raw_run_stdout"]
del data["raw_run_code"]
del data["raw_run_create_term"]
change_state(data)
post_checkout = repo / ".git/hooks/post-checkout"
post_checkout.parent.mkdir(parents=True, exist_ok=True)
post_checkout.write_text("#!/bin/sh\nexit 1\n")
post_checkout.chmod(0o755)
before = actions()
spawn("hookfail", commit=candidate, ok=False)
post_checkout.unlink()
hf = record("hookfail")
assert hf["worktree_status"] == "creating" and hf["launch_status"] == "pending" and actions() == before
spawn("hookfail", commit=candidate, ok=False, contains="already recorded")
teardown("hookfail", ok=False, contains="worktree creation outcome unknown")
git(repo, "worktree", "remove", hf["worktree"])
git(repo, "branch", "-d", hf["branch"])

# Teardown from a checkout behind main must block before removing worktree, and resume cleanly if interrupted.
spawn("C", commit=candidate, contains="PASS spawn")
c = record("C")
c_wt = Path(c["worktree"])
(c_wt / "tracked").write_text("candidate-c\n")
git(c_wt, "add", "tracked")
git(c_wt, "commit", "-m", "candidate c")
cand_c = git(c_wt, "rev-parse", "HEAD")
command(repo, "corral-ff", "--ref", "main", candidate, cand_c, contains="PASS ff")
git(repo, "checkout", "--detach", base)
before = actions()
teardown("C", ok=False, contains="git branch -d")
assert c_wt.is_dir() and actions() == before
git(repo, "switch", "main")
# Simulate interruption after worktree removal BEFORE worktree_removed was persisted (worktree_removing=True).
data = state()
# Wrong HC_SESSION must block teardown before touching terminal or worktree.
teardown("C", ok=False, contains="hc session/socket mismatch", extra_env={"HC_SESSION": "wrong-session"})
assert c_wt.is_dir() and c["terminal"] in state()["terms"]
# not_found must NOT persist terminal_removed=True if teardown later fails.
saved_term = data["terms"].pop(c["terminal"])
data["get_touch_file"] = str(c_wt / "later-dirty")
change_state(data)
teardown("C", ok=False, contains="terminal not found")
assert (c_wt / "later-dirty").exists() and not record("C").get("terminal_removed")
(c_wt / "later-dirty").unlink()
# Restore terminal to prove retry still checks and removes the live terminal.
data = state()
data["terms"][c["terminal"]] = saved_term
change_state(data)
# Simulate crash right after git worktree remove succeeded (worktree_removing=True, worktree_removed absent).
git(repo, "worktree", "remove", str(c_wt))
c["worktree_removing"] = True
(run / "tasks/C-1.json").write_text(json.dumps(c, indent=2) + "\n")
teardown("C", contains="PASS teardown")
assert record("C")["terminal_removed"] is True and record("C")["worktree_removed"] is True
assert record("C")["branch_removed"] is True and record("C")["torn_down_at"]
git(repo, "show-ref", "--verify", "--quiet", "refs/heads/" + c["branch"], ok=False)

# Simulate crash right after git branch -d succeeded (branch_removing=True, branch_removed absent).
spawn("D", commit=cand_c, contains="PASS spawn")
d = record("D")
d_wt = Path(d["worktree"])
git(repo, "worktree", "remove", str(d_wt))
git(repo, "branch", "-d", d["branch"])
d["worktree_removed"] = True
d["branch_removing"] = True
(run / "tasks/D-1.json").write_text(json.dumps(d, indent=2) + "\n")
teardown("D", contains="PASS teardown")
assert record("D")["branch_removed"] is True and record("D")["torn_down_at"]

# sent=True with started=False must mark incomplete (BLOCK) while recording full identity for clean teardown.
data = state()
data["sent"] = True
data["started"] = False
change_state(data)
spawn("E", commit=cand_c, ok=False, contains="delivery incomplete")
e = record("E")
assert e["launch_status"] == "incomplete" and e["terminal"] in state()["terms"] and e["created_ms"]
assert e["first_message"] == {"sent": True, "started": False, "turn": 0}
assert e["launch_config"] == dict(model="test-model", effort="high")
teardown("E", contains="PASS teardown")
assert not Path(e["worktree"]).exists()

# A zero turn can accompany a confirmed start. Only a boolean true confirms it.
for name, fields in (("missing", {}), ("null", {"started": None}), ("number", {"started": 1}),
                     ("confirmed", {"started": True})):
    fm = dict(sent=True, turn=0, **fields)
    before = len(state()["calls"])
    change_state(state() | dict(first_message=fm))
    confirmed = name == "confirmed"
    spawn(name, "--no-worktree", commit=cand_c, ok=confirmed,
          contains="PASS spawn" if confirmed else "read the terminal to confirm the task did not start")
    task = record(name)
    assert task["launch_status"] == ("launched" if confirmed else "incomplete")
    assert json.dumps(task["first_message"]) == json.dumps(fm) and "resend_status" not in task
    term = state()["terms"][task["terminal"]]
    assert task["created_ms"] == term["created_ms"] and task["argv"] == term["argv"]
    assert task["launch_config"] == dict(model="test-model", effort="high")
    assert [c[0] for c in state()["calls"][before:]] == ["run", "get"]
    teardown(name, contains="PASS teardown")

# If hc get fails after hc run returns address, known terminal must still be recorded and teardown must block.
data = state()
data["started"] = True
data["get_error"] = "socket_error"
change_state(data)
spawn("F", commit=cand_c, ok=False, contains="hc get")
f_rec = record("F")
assert f_rec["terminal"] in state()["terms"] and f_rec["launch_status"] == "launching" and "created_ms" not in f_rec
data = state()
del data["get_error"]
change_state(data)
teardown("F", ok=False, contains="launch outcome unknown")
assert Path(f_rec["worktree"]).is_dir()
git(repo, "worktree", "remove", f_rec["worktree"])
git(repo, "branch", "-d", f_rec["branch"])

# A failed first message can be resent once, to the recorded terminal only, and the record follows.
def resend(task, attempt=1, **kwargs):
    return command(repo, "corral-spawn", "--resend", "--run-dir", run, "--task", task,
                   "--attempt", attempt, **kwargs)

def sends():
    return [c for c in state()["calls"] if c[0] == "send"]

data = state()
data["started"] = False
change_state(data)
spawn("G", commit=cand_c, ok=False, contains="delivery incomplete")
g = record("G")
assert g["launch_status"] == "incomplete" and str(contract) in g["message"]
resend("A", ok=False, contains="only an incomplete launch")
assert not sends()
data = state()
term_g = data["terms"][g["terminal"]]
without_turn = {k: v for k, v in term_g.items() if k != "turn"}
for change, reason in ((dict(state="finished"), "not ready (state=finished status=idle)"),
                       (dict(status={"state": "working"}), "not ready (state=live status=working)"),
                       ({}, "not ready (turn=None)")):
    data["terms"][g["terminal"]] = without_turn | change
    change_state(data)
    resend("G", ok=False, contains=reason)
    assert not sends() and record("G") == g and "resend_status" not in g
    data = state()
for change, reason in ((dict(status={"state": "working"}), "not ready"),
                       (dict(status={}), "not ready"),
                       (dict(turn=1), "first message may have arrived"),
                       (dict(turn=False), "do not resend"),
                       (dict(turn=0.0), "do not resend"),
                       (dict(turn="0"), "do not resend"),
                       (dict(turn=None), "do not resend")):
    data["terms"][g["terminal"]] = term_g | change
    change_state(data)
    resend("G", ok=False, contains=reason)
    assert not sends() and record("G") == g
    data = state()
data["terms"][g["terminal"]] = term_g
data["started"] = True
data["send_unsettled"] = 1
change_state(data)
resend("G", ok=False, contains="typed nothing")
assert "resend_status" not in record("G") and len(sends()) == 1 and not state().get("typed")
resend("G", contains="PASS resend")
g = record("G")
assert g["launch_status"] == "launched" and g["resend_status"] == "launched"
assert sends()[-1] == ["send", "--json", "--if", "idle", g["terminal"], g["message"]] and len(sends()) == 2
resend("G", ok=False, contains="only an incomplete launch")
assert len(sends()) == 2
teardown("G", contains="PASS teardown")

data = state()
data["started"] = False
change_state(data)
spawn("H", commit=cand_c, ok=False, contains="delivery incomplete")
h = record("H")
data = state()
term_h = data["terms"][h["terminal"]]
for change, reason in ((dict(created_ms=1), "not this task's terminal"),
                       (dict(created_ms=float(term_h["created_ms"])), "not this task's terminal"),
                       (dict(address="t999"), "not this task's terminal"),
                       (dict(labels={}), "not this task's terminal"),
                       (dict(status={"state": "blocked"}), "not ready"),
                       (dict(state="finished"), "not ready")):
    data["terms"][h["terminal"]] = term_h | change
    change_state(data)
    resend("H", ok=False, contains=reason)
    assert len(sends()) == 2 and record("H") == h
    data = state()
assert "resend_status" not in record("H") and len(sends()) == 2
data["terms"][h["terminal"]] = term_h
change_state(data)
# One command at a time per record: a held lock refuses both resend and teardown.
import fcntl
with open(run / "tasks" / ".H-1.json.lock", "w") as held:
    fcntl.flock(held, fcntl.LOCK_EX)
    resend("H", ok=False, contains="in use")
    teardown("H", ok=False, contains="in use")
assert "resend_status" not in record("H") and len(sends()) == 2
data = state()
data["send_started"] = False
change_state(data)
resend("H", ok=False, contains="not started")
assert record("H")["resend_status"] == "failed" and record("H")["launch_status"] == "incomplete"
resend("H", ok=False, contains="already resent once")
assert len(sends()) == 3
data = state()
data["send_started"] = True
data["started"] = True
change_state(data)
teardown("H", contains="PASS teardown")
resend("H", ok=False, contains="already resent once")
assert len(sends()) == 3

# If hc cannot even start after the record is marked, the outcome is unknown and teardown waits.
data = state()
data["started"] = False
change_state(data)
spawn("I", commit=cand_c, ok=False, contains="delivery incomplete")
data = state()
data["break_after_get"] = True
change_state(data)
# Once the mock is gone no other hc may be found: never reach a real hc from a test.
import shutil
tool_dirs = [os.path.dirname(os.path.realpath(shutil.which(c))) for c in ("git", "python3")]
safe_dirs = list(dict.fromkeys([str(home / ".local/bin"), "/usr/bin", "/bin", *tool_dirs]))
assert not any(shutil.which("hc", path=d) for d in safe_dirs), safe_dirs
safe_path = os.pathsep.join([str(mock), *safe_dirs])
resend("I", ok=False, contains="No such file or directory", extra_env={"PATH": safe_path})
(mock / "hc.off").rename(mock / "hc")
assert record("I")["resend_status"] == "unknown" and len(sends()) == 3
teardown("I", ok=False, contains="resend outcome unknown")
resend("I", ok=False, contains="already resent once")
assert len(sends()) == 3
i_rec = record("I")
for name in ("sending", "unknown"):
    (run / "tasks" / "I-1.json").write_text(json.dumps(i_rec | {"resend_status": name}))
    teardown("I", ok=False, contains="resend outcome unknown")
(run / "tasks" / "I-1.json").write_text(json.dumps({k: v for k, v in i_rec.items() if k != "resend_status"}))
data = state()
data["started"] = True
change_state(data)
teardown("I", contains="PASS teardown")

# A change after get must prevent input. Only an explicit no-input hint permits another try.
for task, omit_hint in (("J", False), ("K", True)):
    change_state(state() | dict(started=False))
    spawn(task, commit=cand_c, ok=False, contains="delivery incomplete")
    original = record(task)
    address = original["terminal"]
    typed = state()["typed"]
    count = len(sends())
    change_state(state() | dict(status_at_send="silent", omit_hint=omit_hint))
    resend(task, ok=False, contains="not started (exit=10)" if omit_hint else "typed nothing")
    assert state()["typed"] == typed and len(sends()) == count + 1
    data = state()
    data["terms"][address]["status"]["state"] = "idle"
    change_state(data)
    if omit_hint:
        assert record(task)["resend_status"] == "unknown"
        resend(task, ok=False, contains="already resent once")
        assert len(sends()) == count + 1 and state()["typed"] == typed
    else:
        assert record(task) == original
        resend(task, contains="PASS resend")
        assert state()["typed"] == typed + [[address, original["message"]]] and len(sends()) == count + 2
        assert record(task)["resend_status"] == "launched"
        teardown(task, contains="PASS teardown")
print("PASS spawn/teardown fixtures")
PY
