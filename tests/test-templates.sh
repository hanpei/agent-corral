#!/bin/bash
# No project opt-in, real sessions, model catalog or template directory.
set -euo pipefail
cd "$(dirname "$0")/.."
exec python3 - <<'PY'
import json
import os
import subprocess
import tempfile
from pathlib import Path

tool = Path("bin/corral-templates").resolve()
examples = Path("templates/hc").resolve()
tmp = tempfile.TemporaryDirectory(prefix="corral-templates-")
root = Path(tmp.name).resolve()
os.chdir(root)
home = root / "home"
xdg = root / "config"
local = xdg / "herdr-core/templates"
local.mkdir(parents=True)
directory = root / "my templates"
directory.mkdir()
item = directory / "sample.md"
calls = root / "calls"
mock = root / "mock"
mock.mkdir()
env = dict(HOME=str(home), XDG_CONFIG_HOME=str(xdg), PATH=f"{mock}:{os.environ['PATH']}")
for name in ("hc", "codex"):
    exe = mock / name
    exe.write_text("""#!/bin/sh
echo "${0##*/} $*" >> calls
case "${0##*/} $*" in
    'hc templates --json') cat templates ;;
    'hc ls --json') cat terminals ;;
    'hc get --json t1') cat detail ;;
    'codex debug models') cat models ;;
    *) exit 77 ;;
esac
""")
    exe.chmod(0o755)


def data(file, **obj):
    Path(file).write_text(json.dumps(obj))


def run(*args, stdin="", ok=True, **options):
    calls.write_text("")
    result = subprocess.run([tool, *args], input=stdin, env=dict(env, **options),
                            text=True, capture_output=True, timeout=8)
    out = result.stdout + result.stderr
    assert result.returncode == (0 if ok else 1), (args, result.returncode, out)
    assert "Traceback" not in out and (ok or "BLOCK" in out), (args, out)
    return out


def template(command, desc="sample"):
    return f"---\r\ndescription: {desc}\r\ncommand:  {command}  \r\n---\r\nbody\r\n".encode()


def model(slug, *levels):
    return dict(slug=slug, supported_reasoning_levels=[dict(effort=x) for x in levels])


catalog = [model("example", "low", "high"), model("other", "low")]
data("models", models=catalog)
data("terminals", terminals=[])
data("templates", templates=[dict(name="sample", command="codex", description="core"),
                             dict(name="bad", error="broken")])
here = ["--dir", directory]
set_one = ["set", "sample", *here]
item.write_bytes(template("claude --permission-mode dontAsk"))
out = run(*here)
assert not calls.read_text() and all(x in out for x in ("sample", "claude", "default", "dontAsk")), out
out = run()
assert "broken" in out and "error" in out and "codex" in out and "default" in out, out
assert calls.read_text() == "hc templates --json\n"
print("PASS list sources")

command = ("codex --no-daemon -m 'other' -c service_tier=default -c model_reasoning_effort=low "
           "--search --sandbox workspace-write -c sandbox_workspace_write.network_access=true -a never")
item.write_bytes(template(command))
assert "sample\tcodex\tother\tlow\tsandbox=workspace-write approval=never" in run(*here)
run(*set_one, "model=example", "effort=high")
assert item.read_bytes() == template(command.replace("'other'", "'example'").replace("=low", "=high"))

prefix = "env GIT_OPTIONAL_LOCKS=0 claude --model opus --effort high --permission-mode dontAsk"
rules = ("""--allowedTools "Bash(git show *)" 'Edit(//example/**)' "Read(~/high/*)" """
         '--disallowedTools "Bash(git * --output*)"')
for sep, tools in [(" ", "Read,Grep,Glob,Bash,Write"), ("=", "'Read,Grep'"), (" ", '"Read, Grep"')]:
    suffix = f" --tools{sep}{tools}  {rules}"
    item.write_bytes(template(prefix + suffix))
    value = tools.strip("'\"")
    assert f"sample\tclaude\topus\thigh\tpermission=dontAsk tools={value} {rules}" in run(*here)
    run(*set_one, "model=sonnet", "effort=max")
    assert item.read_bytes() == template(prefix.replace("opus", "sonnet").replace("high", "max") + suffix)
for command in ("codex --search=yes", "codex --search extra", "codex --search --search",
                "claude --search", "codex --tools Read",
                "claude --tools", "claude --tools=", 'claude --tools ""', "claude --tools Read Grep",
                "claude --tools --effort high", "claude --tools --model=opus", "claude --tools=--effort",
                "claude --tools '--model=opus'", 'claude --tools="--allowedTools"', "claude --tools Read --tools Edit"):
    item.write_bytes(template(command))
    arg = "model=opus" if command.startswith("claude") else "model=example"
    run(*set_one, arg, ok=False)
    assert not calls.read_text() and item.read_bytes() == template(command)
print("PASS search and single tools value")


def wrapped(value, model_name):
    return (f"---\r\ndescription:\tco ［{model_name} low］ \t\r\ncommand:\t {value}\t \r\n"
            "---\r\ncommand: co\r\n").encode()


for command, expected in [("co", "co -m other -c model_reasoning_effort=low"),
                          ("co -m example", "co -c model_reasoning_effort=low -m other")]:
    item.write_bytes(wrapped(command, "example"))
    run(*set_one, "model=other", "effort=low", CORRAL_TEMPLATE_WRAPPERS="co=codex")
    assert item.read_bytes() == wrapped(expected, "other")
print("PASS wrapper command offsets")

for command in ("my-wrapper -m example", "env -i codex", "codex; echo",
                'A="$HOME" codex', "A=$(echo) codex", 'A="\x60echo\x60" codex',
                "A=* codex", "A=? codex", "A=[a] codex", "A=~/dir codex",
                "env -S/codex", "env 'VAR=something'/codex"):
    item.write_bytes(template(command))
    out = run(*here)
    assert f"sample\tunknown\t{command}\n" in out, (command, out)
    run(*set_one, "model=example", ok=False)
    assert item.read_bytes() == template(command)

for command in ("codex -m example -c=model=other", "codex -- --model other",
                "codex -m example -c model=other", "codex -cmodel=other --model=example",
                "codex -cmodel_reasoning_effort=low -c model_reasoning_effort=high",
                "claude --effort high --effort=low", "claude --model opus --model=sonnet",
                'codex -m "example"', "codex -m", "codex --model --no-daemon",
                "codex -mexample", "codex --config=model=other", "codex -c 'model = other'",
                "codex -c", "codex --mystery", "codex exec", "codex '", "codex -c model.extra=x",
                "codex | cat", "codex && true", "codex > log", "codex (x)", "codex # comment",
                'claude --allowedTools Read "--model" opus', "claude --allowedTools '--'"):
    item.write_bytes(template(command))
    out = run(*here)
    assert f"sample\t{command.split()[0]}?\t" in out, (command, out)
    error = run(*set_one, "model=example", ok=False)
    assert error.replace("BLOCK: ", "\tunparsed: ", 1) in out, (command, out, error)
    assert not calls.read_text()
    assert item.read_bytes() == template(command)
print("PASS unsupported commands")

wrappers = dict(CORRAL_TEMPLATE_WRAPPERS="co=codex,helper=claude")
for command, summary in [
        ("env A=1 bin/co -m 'other' --extra -c model_reasoning_effort=low", "codex?\tother\tlow"),
        ("codex --extra -c 'model=example' -c=model_reasoning_effort=high", "codex?\texample\thigh"),
        ('codex --model="other" -cmodel_reasoning_effort=low --extra', "codex?\tother\tlow"),
        ("A=1 env B=2 helper --effort=high --extra --model opus", "claude?\topus\thigh"),
        ("claude --extra --model=sonnet --effort 'low'", "claude?\tsonnet\tlow"),
        ("codex -m example | echo --effort high", "codex?\texample\tdefault"),
        ("codex -m example $(touch executed)", "codex?\texample\tdefault")]:
    item.write_bytes(template(command))
    data("templates", templates=[dict(name="sample", command=command)])
    arg = "model=opus" if summary.startswith("claude") else "model=example"
    error = run(*set_one, arg, ok=False, **wrappers)
    assert not calls.read_text() and item.read_bytes() == template(command)
    reason = error.replace("BLOCK: ", "unparsed: ", 1).strip()
    row = f"sample\t{summary}\t{reason}\n"
    assert row in run(*here, **wrappers) and not calls.read_text(), command
    assert row in run(**wrappers) and calls.read_text() == "hc templates --json\n", command
    out = run("edit", *here, stdin="1\n1\n1\nyes\n", ok=False, **wrappers)
    assert reason in out.split("template: ")[0] and error in out, out
    assert not calls.read_text() and item.read_bytes() == template(command)
    assert not Path("executed").exists()
data("templates", templates=[dict(name="sample", command="codex")])
print("PASS read-only fallback in both listings and edit menu")

for flag in ("-m 'other'", "--model other", "-m=other", "--model='other'", "-c model=other",
             "-c=model=other", "-cmodel='other'", "-c 'model=other'"):
    command = f"A='$HOME' env B=1 bin/codex  {flag}\t-c=model_reasoning_effort='low' -s read-only -a never"
    item.write_bytes(template(command, "other remains ［档位 x：other low］"))
    out = run(*here)
    assert all(x in out for x in ("codex", "other", "low", "read-only", "never")), out
    out = run(*set_one, "model=example", "effort=high")
    assert "人工核对" in out
    assert item.read_bytes() == template(command.replace("other", "example").replace("low", "high"),
                                         "other remains ［example high］")
    assert calls.read_text().splitlines() == ["codex debug models", "hc ls --json"]
for config in ("-c model_reasoning_effort=low", "-cmodel_reasoning_effort='low'",
               "-c='model_reasoning_effort=low'"):
    command = f'codex {config} -m example --sandbox "read-only"'
    item.write_bytes(template(command))
    run(*set_one, "effort=high")
    assert item.read_bytes() == template(command.replace("low", "high"))
item.write_bytes(template("my-wrapper  --no-daemon"))
run(*set_one, "model=example", "effort=low", CORRAL_TEMPLATE_WRAPPERS="my-wrapper=codex")
assert item.read_bytes() == template("my-wrapper -m example -c model_reasoning_effort=low  --no-daemon")
rules = """ --allowedTools "Read(~/dir/*)"   'Bash(git status --short)' "Bash(git diff *)" """
for flag in ("--model=opus  --effort 'high'", "--model opus  --effort=high"):
    command = "claude " + flag + rules
    item.write_bytes(template(command, "sample ［opus high］"))
    run(*set_one, "model=sonnet", "effort=max")
    assert item.read_bytes() == template(command.replace("opus", "sonnet").replace("high", "max"),
                                         "sample ［sonnet max］")
item.write_bytes(template("claude"))
run(*set_one, "effort=xhigh")
assert item.read_bytes() == template("claude --effort xhigh")
item.write_bytes(template('claude --permission-mode "dontAsk"'))
run(*set_one, "model=opus")
assert item.read_bytes() == template('claude --model opus --permission-mode "dontAsk"')
for command, arg in [("claude", "model=example"), ("claude", "effort=bad"),
                     ("codex", "effort=low"), ("codex", "model=missing"),
                     ("codex -m example", "effort=bad"), ("codex -m example -cmodel_reasoning_effort=high", "model=other"),
                     ("codex", "model=foo;echo"), ("codex", "model=../bar")]:
    item.write_bytes(template(command))
    run(*set_one, arg, ok=False)
    assert item.read_bytes() == template(command)
Path("models").unlink()
run(*set_one, "model=example", ok=False)
Path("models").write_text(json.dumps(catalog))
run(*set_one, "model=example")
assert item.read_bytes() == template("codex -m example")
data("models", models=catalog)
run(*set_one, "model=example", "model=other", ok=False)
run("set", "../sample", "model=example", *here, ok=False)
for bad in (b"command: codex", b"---\ncommand: codex\ncommand: claude\n---\n",
            b"---\ncommand: codex\n  --model other\n---\n", b"---\ncommand: codex\n"):
    item.write_bytes(bad)
    run(*set_one, "model=example", ok=False)
    assert item.read_bytes() == bad
print("PASS argument forms and final model validation")

# Both listings can refer to a different file than the one being edited.
xdg_item = local / item.name
xdg_item.write_bytes(template("codex"))
item.write_bytes(template("claude"))
run(*set_one, "model=opus")
assert xdg_item.read_bytes() == template("codex") and item.read_bytes() == template("claude --model opus")
run("set", "sample", "model=example")
assert xdg_item.read_bytes() == template("codex -m example") and "templates" not in calls.read_text()
assert "另一个目录" in run()
fallback = home / ".config/herdr-core/templates/sample.md"
fallback.parent.mkdir(parents=True)
fallback.write_bytes(template("claude"))
run("set", "sample", "model=sonnet", XDG_CONFIG_HOME="")
assert fallback.read_bytes() == template("claude --model sonnet")
print("PASS XDG, explicit directory and stale core")

# Check every write path, with the compact summary as returned by hc ls.
summary = dict(address="t1", state="live", agent="claude-code", status="working", turn=1)
detail = dict(address="t1", state="live", status=dict(app="claude", state="working"), labels={})
confirm = "--confirm-unlabeled"
install_dir = root / "install"
install = ["install-examples", "--dir", install_dir]
edit = ["edit", *here]
yes = "1\n1\n1\nyes\n"
item.write_bytes(template("claude"))
data("terminals", terminals=[summary])
for labels in ({"corral.batch": "batch"}, {"corral.role": "orchestrator"}):
    data("detail", **dict(detail, labels=labels))
    for args in ([*set_one, "model=opus", confirm], edit, [*install, confirm]):
        out = run(*args, stdin=yes + "yes\n", ok=False)
        assert "t1" in out and "hc get --json t1" in calls.read_text(), out
        assert item.read_bytes() == template("claude") and not install_dir.exists()
for invalid in (dict(address="t2"), dict(state="finished"), dict(labels=None), dict(labels=[])):
    data("detail", **dict(detail, **invalid))
    run(*install, confirm, ok=False)
data("detail", address="t1", state="live")
run(*install, confirm, ok=False)
Path("detail").unlink()
run(*install, confirm, ok=False)
data("terminals", terminals=[dict(address="t1", state="live")])
data("detail", address="t1", state="live", labels={})
run(*install, confirm, ok=False)
data("detail", address="t1", state="live", labels={}, status=dict(app="codex", state="working"))
assert "codex" in run(*install, ok=False)
for invalid in ("bad", "{}", '{"terminals":[{}]}', '{"terminals":[],"terminals":null}'):
    Path("terminals").write_text(invalid)
    run(*install, confirm, ok=False)
Path("terminals").unlink()
run(*install, confirm, ok=False)
data("terminals", terminals=[dict(summary, labels={"corral.batch": "batch"}),
                             dict(summary, address="t2", labels={"corral.role": "orchestrator"})])
out = run(*install, confirm, ok=False)
assert "t1" in out and "t2" in out
data("terminals", terminals=[summary, dict(summary, address="t2", agent="codex", labels={})])
data("detail", **detail)
for args in ([*set_one, "model=sonnet"], edit, install):
    out = run(*args, stdin=yes + "no\n", ok=False)
    assert "t1" in out and "t2" in out and "claude-code" in out and "codex" in out, out
assert not install_dir.exists()
run(*edit, stdin="1\n1\n1\nno\n", ok=False)
assert not calls.read_text() and item.read_bytes() == template("claude")
out = run(*edit, stdin=yes + "yes\n")
assert "-command:  claude" in out and "+command:  claude --model opus --effort low" in out, out
assert item.read_bytes() == template("claude --model opus --effort low")
run(*set_one, "model=sonnet", confirm)
assert item.read_bytes() == template("claude --model sonnet --effort low")
out = run(*install, confirm)
assert "installed researcher.md" in out, out
assert {p.name: p.read_bytes() for p in install_dir.iterdir()} == {
    p.name: p.read_bytes() for p in examples.glob("*.md")}
data("terminals", terminals=[dict(summary, state="finished", labels={"corral.batch": "batch"})])
for path in install_dir.iterdir():
    if path.stem == "reviewer":
        args = ["model=sonnet", "effort=medium"]
        head = b"claude --model sonnet --effort medium"
    else:
        args = ["model=example", "effort=high"]
        head = b"codex -m example -c model_reasoning_effort=high"
    before = path.read_bytes()
    run("set", path.stem, *args, "--dir", install_dir)
    assert path.read_bytes() == before.replace(head.split()[0], head, 1)
link = install_dir / "advisor.md"
link.unlink()
link.symlink_to("missing")
run("set", "advisor", "model=example", "--dir", install_dir, ok=False)
(install_dir / "verifier.md").unlink()
out = run(*install)
assert "skip advisor.md" in out and "skip reviewer.md" in out and "installed verifier.md" in out, out
assert link.is_symlink() and not link.exists() and b"sonnet" in (install_dir / "reviewer.md").read_bytes()
assert (install_dir / "verifier.md").read_bytes() == (examples / "verifier.md").read_bytes()
data("terminals", terminals=[])
item.write_bytes(template("codex"))
run(*edit, stdin="1\n2\n1\nyes\n")
assert item.read_bytes() == template("codex -m other -c model_reasoning_effort=low")
print("PASS maintenance checks, menu and install-examples")

# The hc check happens after confirmation, so a mock can change the file
# or retarget an alias deterministically between the preview and the write.
real = root / "target"
real.write_bytes(template("claude"))
real.chmod(0o640)
item.unlink()
item.symlink_to(real)
alias = root / "alias"
alias.symlink_to(directory)
args = ["set", "sample", "model=opus", "--dir", alias]
backups = home / ".local/state/agent-corral/template-backups"
before = set(backups.iterdir())
run(*args)
backup, = set(backups.iterdir()) - before
assert backup.name.startswith("sample.") and backup.suffix == ".md"
assert backup.read_bytes() == template("claude") and real.stat().st_mode & 0o777 == 0o640
assert real.read_bytes() == template("claude --model opus") and item.is_symlink() and alias.is_symlink()
assert list(directory.iterdir()) == [item]
hc = mock / "hc"
original = hc.read_text()
for change in ('echo changed > target',
               'unlink "my templates/sample.md"; ln -s ../target "my templates/sample.md"',
               'unlink alias; ln -s "my templates" alias'):
    real.write_bytes(template("claude"))
    hc.write_text("#!/bin/sh\n" + change + "\ncat terminals\n")
    out = run("edit", "--dir", alias, stdin=yes, ok=False)
    assert "changed" in out and real.read_bytes() == (b"changed\n" if change.startswith("echo") else template("claude")), out
hc.write_text(original)
print("PASS file and directory symlinks, stale preview and backups")

# Pause inside the real replace while a separate CLI process tries a
# different alias. Faults are injected only in this disposable test process.
import runpy
import sys
from unittest.mock import patch
os.environ.update(env)
module = runpy.run_path(str(tool))
replace = os.replace
read = Path.read_bytes
for fault in ("busy", "validation", "third-party", "redirect"):
    real.write_bytes(template("claude"))
    before = set(backups.iterdir())
    writes = []
    fail_read = False

    def replace_and_interrupt(src, dst):
        global fail_read
        replace(src, dst)
        writes.append(Path(dst))
        if len(writes) != 1:
            return
        assert Path(src).parent == real.parent and Path(dst) == real
        if fault == "busy":
            other = root / "other.md"
            other.symlink_to(real)
            out = run("set", "other", "model=sonnet", "--dir", root, ok=False)
            assert "lock" in out, out
        elif fault == "validation":
            fail_read = True
        elif fault == "third-party":
            real.write_bytes(b"third party")
        else:
            item.unlink()
            item.symlink_to(xdg_item)

    def interrupted_read(path):
        global fail_read
        if fail_read and path == real:
            fail_read = False
            raise OSError("injected validation failure")
        return read(path)

    with patch.object(os, "replace", replace_and_interrupt), patch.object(Path, "read_bytes", interrupted_read), \
            patch.object(sys, "argv", [str(tool), *map(str, args)]):
        try:
            module["main"]()
        except ValueError as e:
            assert fault != "busy", e
            if fault in ("third-party", "redirect"):
                backup, = set(backups.iterdir()) - before
                assert str(backup) in str(e) and backup.read_bytes() == template("claude"), e
        else:
            assert fault == "busy"
    assert writes == [real] * (2 if fault == "validation" else 1), writes
    if fault == "validation":
        assert real.read_bytes() == template("claude")
    elif fault == "third-party":
        assert real.read_bytes() == b"third party"
    else:
        assert real.read_bytes() == template("claude --model opus")
assert item.resolve() == xdg_item and xdg_item.read_bytes() == template("codex -m example")
print("PASS alias locking, guarded rollback and external changes")
PY
