#!/bin/bash
# Inspect the public examples without starting an agent.
set -euo pipefail
cd "$(dirname "$0")/.."
python3 - <<'PY'
import re
import shlex
from pathlib import Path

templates = Path("templates/hc")
workflow = Path("workflow.md").read_text(encoding="utf-8")
report_header = "candidate=<full-sha> verdict=PASS\nbase=<full-sha>"
headings = ["## What changed", "## How it is proven", "## Remaining risk"]
assert report_header in workflow
assert re.findall(r"`(## [^`]+)`", workflow.split(report_header, 1)[1])[:3] == headings
roles = {"implementer", "reviewer", "verifier", "advisor"}
assert {p.stem for p in templates.glob("*.md")} == roles, "expected four hc role examples"
for role in sorted(roles):
    source = (templates / f"{role}.md").read_text(encoding="utf-8")
    assert not re.search(r"(?<![a-zA-Z0-9_.])/|[A-Za-z]:\\", source), role
    header, end, body = source.partition("\n---\n")
    assert header.startswith("---\n") and end and body.strip(), role
    fields = {}
    for line in header.splitlines()[1:]:
        key, sep, value = line.partition(":")
        assert sep and value.strip() and key not in fields, (role, line)
        fields[key] = value.strip()
    assert fields.keys() == {"description", "command"}, role
    args = shlex.split(fields["command"])
    # Exact argv also rules out wrappers, fixed models, effort and extra grants.
    if role == "reviewer":
        assert args[:4] == ["claude", "--permission-mode", "dontAsk", "--allowedTools"], args
        assert sorted(args[4:]) == sorted([
            "Bash(git rev-parse HEAD)", "Bash(git status --short)",
            "Bash(git diff *)", "Bash(git show *)",
        ]), args
    else:
        mode = "read-only" if role == "advisor" else "workspace-write"
        assert args == ["codex", "--no-daemon", "-s", mode, "-a", "never"], args

    for rule in ("AGENTS.md", "profile", "合同", "BLOCK", "不重试", "不绕过沙箱",
                 "不派子 agent", "不开其他终端", "不启动真实 App", "unknown"):
        assert rule in body, (role, rule)
    if role == "advisor":
        assert "candidate=" not in body and "base=" not in body, role
        continue
    assert f"```text\n{report_header}\n" in body, role
    report = body.split("```text\n", 1)[1].split("\n```", 1)
    assert len(report) == 2 and re.findall(r"^## .+$", report[0], re.M) == headings, role
    for section in report[0].split("\n## ")[1:]:
        assert section.partition("\n")[2].strip(), (role, section)
    if role == "reviewer":
        assert "hc read" in body and "Orchestrator" in body, role

print("PASS hc role templates")
PY
