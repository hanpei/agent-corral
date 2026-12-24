#!/bin/bash
# Register a Lead and repoint the Orchestrator against a mock hc shaped like real hc output.
set -euo pipefail
project=$(cd "$(dirname "$0")/.." && pwd -P)
exec python3 - "$project/bin/corral-lead" <<'PY'
import fcntl
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

command = sys.argv[1]
root = Path(tempfile.mkdtemp(prefix="corral-lead.")).resolve()
repo = root / "project with spaces"
(repo / "docs/agents").mkdir(parents=True)
other = root / "other"
other.mkdir()
state = root / "mock.json"
env = dict(HOME=str(root), PATH=f"{root}:{os.environ['PATH']}", MOCK=str(state),
           GIT_CONFIG_GLOBAL="/dev/null", GIT_CONFIG_NOSYSTEM="1", HC_TERMINAL_ID="t20")
mock = root / "hc"
mock.write_text('''#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
path = Path(os.environ["MOCK"])
data = json.loads(path.read_text())
args = sys.argv[1:]
assert args[1] == "--json"
data["calls"].append(args)
terms = data["terms"]
def done(out=None, code=0):
    path.write_text(json.dumps(data))
    if out is not None:
        print(json.dumps(out), file=sys.stderr if code else sys.stdout)
    sys.exit(code)
def missing(t):
    done(dict(error=dict(kind="not_found", message=f"no terminal {t}")), 3)
if args[0] == "ls":
    want = dict(args[i + 1].split("=", 1) for i, a in enumerate(args) if a == "--label")
    done(dict(hidden_finished=0, terminals=[dict(address=t, state="live") for t, v in terms.items()
         if v["state"] == "live" and all(v["labels"].get(k) == w for k, w in want.items())]))
elif args[0] == "get":
    t = args[-1]
    if t == data.get("fail_get"):
        done(dict(error=dict(kind="unavailable")), 5)
    if t not in terms:
        missing(t)
    if t == "t5" and data.get("observations"):
        terms[t]["status"]["state"] = data["observations"].pop(0)
        if data.get("reuse_after_done") and not data["observations"]:
            terms[t]["created_ms"] += 1
    done(dict(address=t, **terms[t]))
elif args[0] == "label":
    t = args[2]
    if t not in terms:
        missing(t)
    if t == data.get("fail_label"):
        done(dict(error=dict(kind="unavailable", message="label write failed")), 5)
    for kv in args[3:]:
        k, v = kv.split("=", 1)
        if v:
            terms[t]["labels"][k] = v
        else:
            terms[t]["labels"].pop(k, None)
    done(dict(address=t, **terms[t]))
elif args[0] == "send":
    target = terms[args[-2]]
    if not data.get("unsettled") and "status_at_send" in data:
        target["status"]["state"] = data.pop("status_at_send")
    if "--if" in args and args[args.index("--if") + 1] != target["status"]["state"]:
        done(dict(error=dict(kind="status_mismatch", hint="nothing was typed")), 10)
    if data.get("unsettled", 0) > 0:
        data["unsettled"] -= 1
        if data.get("reused"):
            target["created_ms"] += 1
        if "retry_state" in data:
            target["status"]["state"] = data["retry_state"]
        done(dict(error=data.get("error", dict(kind="unavailable", hint="nothing was typed; retry"))), 5)
    data["sent"].append(args[-2:])
    done(data.get("send", dict(started=True, status="working", turn=3)))
else:
    sys.exit("unexpected hc command: " + str(args))
''')
mock.chmod(0o755)


def git(*args, cwd=repo):
    return subprocess.check_output(["git", *args], cwd=cwd, env=env, text=True).strip()


git("init", "-q", "--template=", "-b", "main")
(repo / "docs/agents/workflow-profile.md").write_text("agent-corral: enabled\n")
git("add", ".")
git("-c", "user.name=Fixture", "-c", "user.email=test@example.invalid", "commit", "-q", "-m", "base")
git("worktree", "add", "-q", "-b", "side", str(root / "linked"))
git("init", "-q", "--template=", "-b", "main", cwd=other)
r = str(repo)
role = lambda name: {"corral.role": name, "corral.repo": r}


def term(state="live", parent=None, status_state="idle", **labels):
    return dict(state=state, parent=parent, labels=labels, created_ms=42, status=dict(state=status_state))


def run(verdict, name, terms, *args, cwd=repo, extra_env=None, **mock):
    state.write_text(json.dumps(dict(calls=[], sent=[], terms=terms, **mock)))
    result = subprocess.run([command, *args], cwd=cwd, env={**env, **(extra_env or {})},
                            capture_output=True, text=True)
    output = result.stdout + result.stderr
    print(f"{name}: {output.strip()}")
    assert result.returncode == (0 if verdict == "PASS" else 1), (name, result.returncode, output)
    assert output.startswith(f"{verdict} lead"), (name, output)
    data = json.loads(state.read_text())
    for i, call in enumerate(data["calls"]):
        if call[0] == "send":
            assert len(call) == 6 and call[:3] == ["send", "--json", "--if"], call
            assert call[3] in ("idle", "working") and "--force" not in call
            assert data["calls"][i-1] == ["get", "--json", call[-2]]
    return output, data


me = lambda **labels: term(**{"herdr.space": "sp1", **labels})

orphan = term(parent="t1", **role("orchestrator"))
for registered, observed, changed, refused in (
        (False, "idle", None, 0), (True, "working", "idle", 0),
        (False, "idle", "blocked", 0), (False, "working", None, 1)):
    lead = me(**role("lead")) if registered else me()
    out, data = run("BLOCK", "changed-at-send", dict(t20=lead, t5=orphan), "--show",
                    observations=["idle"] * (1 + refused) + [observed], status_at_send=changed, unsettled=refused)
    assert "status_mismatch" in out and not data["sent"]
    assert [c[3] for c in data["calls"] if c[0] == "send"] == ["idle"] * refused + [observed]
    assert not any(c[0] == "label" for c in data["calls"])

for timeout in ("0", "0.3"):
    out, data = run("BLOCK", "done-timeout", dict(t20=me(), t5=orphan), "--timeout", timeout,
                    observations=["idle", "done"])
    assert "done" in out and "timed out" in out and "idle" in out and "working" in out
    assert not any(c[0] in ("label", "send") for c in data["calls"])
    if timeout == "0":
        assert data["calls"].count(["get", "--json", "t5"]) == 2
out, data = run("PASS", "done-then-idle", dict(t20=me(), t5=orphan),
                observations=["done", "done", "idle"])
assert len(data["sent"]) == 1 and [c[3] for c in data["calls"] if c[0] == "send"] == ["idle"]
out, data = run("BLOCK", "reused-after-done", dict(t20=me(), t5=orphan),
                observations=["done", "done", "idle"], reuse_after_done=True)
assert "changed" in out and not any(c[0] in ("label", "send") for c in data["calls"])
for created in (None, True, "42"):
    out, data = run("BLOCK", "bad-identity", dict(t20=me(), t5=dict(orphan, created_ms=created)))
    assert "created_ms" in out and not any(c[0] in ("label", "send") for c in data["calls"])
out, data = run("PASS", "no-wait-idle", dict(t20=me(), t5=orphan), "--timeout", "0")
assert len(data["sent"]) == 1

# Refusals before any change: no terminal, not opted in, linked worktree, dead terminal, a terminal
# another one started, a second Lead.
out, data = run("BLOCK", "no-terminal", dict(t20=me()), extra_env=dict(HC_TERMINAL_ID=""))
assert "no terminal" in out and data["calls"] == []
state.write_text(json.dumps(dict(calls=[], sent=[], terms=dict(t20=me(), t5=term(**role("orchestrator"))))))
abbreviated = subprocess.run([command, "--sh"], cwd=repo, env=env, capture_output=True, text=True)
assert abbreviated.returncode == 2 and not json.loads(state.read_text())["calls"], abbreviated
out, data = run("BLOCK", "disabled", dict(t20=me()), cwd=other)
assert "not enabled" in out and data["calls"] == []
out, data = run("BLOCK", "linked", dict(t20=me()), cwd=root / "linked")
assert "main checkout" in out and data["calls"] == []
out, data = run("BLOCK", "not-live", dict(t20=me(state="finished")))
assert "not live" in out and [c[0] for c in data["calls"]] == ["get"]
out, data = run("BLOCK", "child", dict(t20=me(parent="t9"), t9=term()))
assert "started by t9" in out and not any(c[0] == "label" for c in data["calls"])
for parent, others in (("t9", dict(t9=term(state="finished"))), ("t9", {}), ("", {}), (False, {}), ([], {})):
    out, data = run("BLOCK", "child-or-invalid-parent", dict(t20=me(parent=parent), **others))
    assert "t20" in out and data["calls"] == [["get", "--json", "t20"]]
out, data = run("BLOCK", "two-leads", dict(t20=me(), t11=term(**role("lead"))))
assert "t11" in out and "the user decides" in out and data["terms"]["t20"]["labels"] == {"herdr.space": "sp1"}
assert not any(c[0] in ("label", "send") for c in data["calls"])
for labels in ({"corral.role": "worker"}, {"corral.role": ""}, role("orchestrator"),
               {"corral.batch": ""}, {"corral.task": ""}, {**role("lead"), "corral.task": "A"},
               {"corral.role": "lead", "corral.repo": "/elsewhere"}):
    terms = dict(t20=me(**labels), t5=term(**role("orchestrator")))
    out, data = run("BLOCK", "conflicting-labels", terms)
    assert "t20" in out and data["terms"] == terms
    assert not any(c[0] in ("label", "send") for c in data["calls"])
with open(repo / ".git" / "corral-lead.lock", "w") as lock:
    fcntl.flock(lock, fcntl.LOCK_EX)
    out, data = run("BLOCK", "locked", dict(t20=me()))
    assert "another corral-lead" in out and not data["calls"]
for value in ("nan", "inf", "-1"):
    out, data = run("BLOCK", "bad-timeout", dict(t20=me()), "--timeout", value)
    assert not data["calls"]
for parent, failure in ((term(), dict(fail_get="t9")), (term(state=None), {})):
    out, data = run("BLOCK", "unknown-parent", dict(t20=me(parent="t9"), t9=parent), **failure)
    assert not any(c[0] == "label" for c in data["calls"])

# A finished old Lead and another project's Lead do not count; no Orchestrator means nothing to repoint.
out, data = run("PASS", "alone", dict(t20=me(), t1=term(state="finished", **role("lead")),
                                      t12=term(**{"corral.role": "lead", "corral.repo": "/elsewhere"})))
assert out.splitlines()[0] == "PASS lead t20" and data["sent"] == []
assert "no tagged Orchestrator" in out and "manually" in out and "new address" in out
assert data["terms"]["t20"]["labels"] == {"herdr.space": "sp1", **role("lead")}
out, data = run("PASS", "manual", dict(t20=me(), t5=term(), t6=term(**{"corral.role": "orchestrator",
                                                                    "corral.repo": "/elsewhere"})))
assert "no tagged Orchestrator" in out and not data["sent"]
assert [c[2] for c in data["calls"] if c[0] == "label"] == ["t20"]

# Without an old Lead, omit the entire parenthetical in both places.
out, data = run("PASS", "no-old-lead", dict(t20=me(), t5=term(**role("orchestrator"))))
assert data["sent"] == [["t5", "The Lead is now t20. Send every report with hc send t20 "
                               "and record the new Lead address in STATE.md."]]
assert "now reports here" in out and "(was" not in out

# An orphan is notified by default, but only --show gives it its own tab.
out, data = run("BLOCK", "lead-label-failed", dict(t20=me(), t5=orphan), fail_label="t20")
assert "hc label t20 exit=5" in out and "delivered" in out and "duplicate" not in out
assert len(data["sent"]) == 1 and data["terms"]["t5"]["labels"]["corral.lead"] == "t20"
out, data = run("PASS", "finish-registration", data["terms"])
assert not data["sent"] and data["terms"]["t20"]["labels"] == {"herdr.space": "sp1", **role("lead")}
out, data = run("BLOCK", "delivered-label-failed", dict(t20=me(), t5=orphan), "--show", fail_label="t5")
assert "delivered" in out and "corral.lead" in out and "rerun" in out and "duplicate" in out
assert "hc label t5 exit=5" in out and "label write failed" in out
assert len(data["sent"]) == 1 and data["terms"]["t5"] == orphan
for status in (None, "idle", {}, dict(state=None), dict(state="unknown"), dict(state="blocked"), dict(state="error")):
    unready = dict(orphan, status=status)
    out, data = run("BLOCK", "not-ready", dict(t20=me(), t5=unready))
    assert "read the terminal" in out and "trust or permission dialogs to the user" in out
    assert not any(c[0] in ("send", "label") and c[2] == "t5" for c in data["calls"])
    assert data["terms"]["t5"] == unready
out, data = run("BLOCK", "not-ready-on-retry", dict(t20=me(), t5=orphan), unsettled=1, retry_state=None)
assert "read the terminal" in out and "trust or permission dialogs to the user" in out
assert sum(c[0] == "send" for c in data["calls"]) == 1 and not data["sent"]
assert data["terms"]["t5"]["labels"] == orphan["labels"]
out, data = run("BLOCK", "unknown-orchestrator-parent", dict(t20=me(), t5=orphan), fail_get="t1")
assert not data["sent"] and data["terms"]["t5"] == orphan
out, data = run("PASS", "default-hidden", dict(t20=me(), t5=orphan))
assert len(data["sent"]) == 1 and data["terms"]["t5"]["labels"] == {**role("orchestrator"), "corral.lead": "t20"}
assert "--show" in out and "closing that tab ends its terminal" in out
assert "herdr-app do terminal.park --terminal t5" in out
out, data = run("PASS", "again-hidden", data["terms"])
assert "already reports here" in out and "--show" in out
assert not any(c[0] in ("label", "send") for c in data["calls"])
out, data = run("PASS", "show-after-notify", data["terms"], "--show")
assert not data["sent"] and data["terms"]["t5"]["labels"]["herdr.space"] == "sp1"
assert [c for c in data["calls"] if c[0] == "label"] == [["label", "--json", "t5", "herdr.space=sp1"]]
out, data = run("PASS", "orphan", dict(t20=me(), t1=term(state="finished"), t5=orphan),
                "--show", unsettled=1, retry_state="done", observations=["idle", "idle", "done", "working"])
assert data["sent"] == [["t5", "The Lead is now t20 (was t1). Send every report with hc send t20 "
                               "and record the new Lead address in STATE.md."]], data["sent"]
assert sum(c[0] == "send" for c in data["calls"]) == 2  # one refused while settling, then sent
assert [c[3] for c in data["calls"] if c[0] == "send"] == ["idle", "working"]
labels = data["terms"]["t5"]["labels"]
assert labels["corral.lead"] == "t20" and labels["herdr.space"] == "sp1", labels
assert "now reports here (was t1)" in out and "closing that tab ends its terminal" in out
assert "herdr-app do terminal.park --terminal t5" in out
actions = [c[0] for c in data["calls"] if c[0] == "send" or (c[0] == "label" and c[2] == "t5")]
assert actions[:3] == ["send", "send", "label"], actions

# Running it again changes nothing. A removed parent also counts as ended.
out, data = run("PASS", "again", data["terms"], "--show")
assert "already reports here" in out and data["sent"] == []
assert not any(c[0] in ("label", "send") for c in data["calls"]), data["calls"]
out, data = run("PASS", "removed-parent", dict(t20=me(), t5=term(parent="t1", **role("orchestrator"),
                                                                **{"corral.lead": "t20"})), "--show")
assert not data["sent"] and data["terms"]["t5"]["labels"]["herdr.space"] == "sp1"
out, data = run("PASS", "legacy-parent", dict(t20=me(), t5=term(parent="t20", **role("orchestrator"))))
assert not data["sent"] and not any(c[0] == "label" and c[2] == "t5" for c in data["calls"])

# A live parent controls visibility even when the recorded Lead is a different terminal.
working = term(parent="t9", status_state="working", **role("orchestrator"), **{"corral.lead": "t8"})
out, data = run("PASS", "replace", dict(t20=me(), t9=term(), t5=working), "--show")
assert data["sent"][0][0] == "t5" and "(was t8)" in data["sent"][0][1]
assert data["terms"]["t5"]["labels"]["corral.lead"] == "t20"
assert "herdr.space" not in data["terms"]["t5"]["labels"] and "own tab" not in out
assert "not shown" in out and "parent t9 is live" in out

# Without a Herdr space label there is no tab to join.
out, data = run("PASS", "no-space", dict(t20=term(), t5=term(parent="t1", **role("orchestrator"))), "--show")
assert "herdr.space" not in data["terms"]["t5"]["labels"] and data["terms"]["t5"]["labels"]["corral.lead"] == "t20"
assert "not shown" in out and "Lead has no herdr.space" in out
out, data = run("PASS", "has-space", dict(t20=me(), t5=term(**role("orchestrator"),
                                                           **{"herdr.space": "sp2"})), "--show")
assert "not shown" in out and "already has herdr.space" in out
assert data["terms"]["t5"]["labels"] == {**role("orchestrator"), "herdr.space": "sp2", "corral.lead": "t20"}

# A refused message leaves the Orchestrator's recorded Lead unchanged.
for response in ({}, dict(started=False), dict(started=1), dict(started="true")):
    out, data = run("BLOCK", "not-started", dict(t20=me(), t5=orphan), send=response)
    assert "not started" in out and len(data["sent"]) == 1 and data["terms"]["t5"] == orphan
for error in (None, dict(kind="unavailable", hint=["nothing was typed"]),
              dict(kind="unavailable", hint="cannot confirm nothing was typed"),
              dict(kind="unavailable", hint="unknown"), dict(kind="other", hint="nothing was typed")):
    out, data = run("BLOCK", "uncertain", dict(t20=me(), t5=orphan), unsettled=1, error=error)
    assert sum(c[0] == "send" for c in data["calls"]) == 1 and data["terms"]["t5"] == orphan
out, data = run("BLOCK", "still-settling", dict(t20=me(), t5=orphan), "--timeout", "0", unsettled=5)
assert "hc send t5 exit=5" in out and "nothing was typed" in out
assert sum(c[0] == "send" for c in data["calls"]) == 1 and data["terms"]["t5"] == orphan
out, data = run("BLOCK", "reused", dict(t20=me(), t5=orphan), unsettled=1, reused=True)
assert sum(c[0] == "send" for c in data["calls"]) == 1 and not data["sent"]
assert data["terms"]["t5"]["labels"] == orphan["labels"]
print("PASS corral-lead tests")
PY
