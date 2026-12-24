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
    done(dict(address=t, **terms[t]))
elif args[0] == "label":
    t = args[2]
    if t not in terms:
        missing(t)
    for kv in args[3:]:
        k, v = kv.split("=", 1)
        if v:
            terms[t]["labels"][k] = v
        else:
            terms[t]["labels"].pop(k, None)
    done(dict(address=t, **terms[t]))
elif args[0] == "send":
    if data.get("unsettled", 0) > 0:
        data["unsettled"] -= 1
        if data.get("reused"):
            terms[args[2]]["created_ms"] += 1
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


def term(state="live", parent=None, **labels):
    return dict(state=state, parent=parent, labels=labels, created_ms=42)


def run(verdict, name, terms, *args, cwd=repo, extra_env=None, **mock):
    state.write_text(json.dumps(dict(calls=[], sent=[], terms=terms, **mock)))
    result = subprocess.run([command, *args], cwd=cwd, env={**env, **(extra_env or {})},
                            capture_output=True, text=True)
    output = result.stdout + result.stderr
    print(f"{name}: {output.strip()}")
    assert result.returncode == (0 if verdict == "PASS" else 1), (name, result.returncode, output)
    assert output.startswith(f"{verdict} lead"), (name, output)
    return output, json.loads(state.read_text())


me = lambda **labels: term(**{"herdr.space": "sp1", **labels})

# Refusals before any change: no terminal, not opted in, linked worktree, dead terminal, a terminal
# another one started, a second Lead.
out, data = run("BLOCK", "no-terminal", dict(t20=me()), extra_env=dict(HC_TERMINAL_ID=""))
assert "no terminal" in out and data["calls"] == []
out, data = run("BLOCK", "disabled", dict(t20=me()), cwd=other)
assert "not enabled" in out and data["calls"] == []
out, data = run("BLOCK", "linked", dict(t20=me()), cwd=root / "linked")
assert "main checkout" in out and data["calls"] == []
out, data = run("BLOCK", "not-live", dict(t20=me(state="finished")))
assert "not live" in out and [c[0] for c in data["calls"]] == ["get"]
out, data = run("BLOCK", "child", dict(t20=me(parent="t9"), t9=term()))
assert "started by t9" in out and not any(c[0] == "label" for c in data["calls"])
out, data = run("BLOCK", "two-leads", dict(t20=me(), t11=term(**role("lead"))))
assert "t11" in out and "the user decides" in out and data["terms"]["t20"]["labels"] == {"herdr.space": "sp1"}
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
assert out.strip() == "PASS lead t20" and data["sent"] == []
assert data["terms"]["t20"]["labels"] == {"herdr.space": "sp1", **role("lead")}

# An Orchestrator left behind by a closed Lead is told the new address and gets its own tab.
orphan = term(parent="t1", **role("orchestrator"))
out, data = run("BLOCK", "unknown-orchestrator-parent", dict(t20=me(), t5=orphan), fail_get="t1")
assert not data["sent"] and data["terms"]["t5"] == orphan
out, data = run("PASS", "orphan", dict(t20=me(), t1=term(state="finished"), t5=orphan), unsettled=1)
assert data["sent"] == [["t5", "The Lead is now t20 (was t1). Send every report with hc send t20 "
                               "and record the new Lead address in STATE.md."]], data["sent"]
assert sum(c[0] == "send" for c in data["calls"]) == 2  # one refused while settling, then sent
labels = data["terms"]["t5"]["labels"]
assert labels["corral.lead"] == "t20" and labels["herdr.space"] == "sp1", labels
assert "now reports here (was t1)" in out and "closing that tab ends it" in out
assert "herdr-app do terminal.park --terminal t5" in out
actions = [c[0] for c in data["calls"] if c[0] == "send" or (c[0] == "label" and c[2] == "t5")]
assert actions[:3] == ["send", "send", "label"], actions

# Running it again changes nothing. A removed parent also counts as ended.
out, data = run("PASS", "again", data["terms"])
assert "already reports here" in out and data["sent"] == []
assert not any(c[0] in ("label", "send") for c in data["calls"]), data["calls"]
out, data = run("PASS", "removed-parent", dict(t20=me(), t5=term(parent="t1", **role("orchestrator"),
                                                                **{"corral.lead": "t20"})))
assert not data["sent"] and data["terms"]["t5"]["labels"]["herdr.space"] == "sp1"
out, data = run("PASS", "legacy-parent", dict(t20=me(), t5=term(parent="t20", **role("orchestrator"))))
assert not data["sent"] and not any(c[0] == "label" and c[2] == "t5" for c in data["calls"])

# A live parent controls visibility even when the recorded Lead is a different terminal.
out, data = run("PASS", "replace", dict(t20=me(), t9=term(), t5=term(parent="t9", **role("orchestrator"),
                                                                     **{"corral.lead": "t8"})))
assert data["sent"][0][0] == "t5" and "(was t8)" in data["sent"][0][1]
assert data["terms"]["t5"]["labels"]["corral.lead"] == "t20"
assert "herdr.space" not in data["terms"]["t5"]["labels"] and "own tab" not in out

# Without a Herdr space label there is no tab to join.
out, data = run("PASS", "no-space", dict(t20=term(), t5=term(parent="t1", **role("orchestrator"))))
assert "herdr.space" not in data["terms"]["t5"]["labels"] and data["terms"]["t5"]["labels"]["corral.lead"] == "t20"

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
assert sum(c[0] == "send" for c in data["calls"]) == 1 and data["terms"]["t5"] == orphan
out, data = run("BLOCK", "reused", dict(t20=me(), t5=orphan), unsettled=1, reused=True)
assert sum(c[0] == "send" for c in data["calls"]) == 1 and not data["sent"]
assert data["terms"]["t5"]["labels"] == orphan["labels"]
print("PASS corral-lead tests")
PY
