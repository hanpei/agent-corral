#!/bin/bash
# Test real Git commands in disposable repositories only.
set -euo pipefail
project=$(cd "$(dirname "$0")/.." && pwd -P)
exec python3 - "$project" "$@" <<'PY'
import hashlib
import os
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile

project = Path(sys.argv[1])
run = Path(tempfile.mkdtemp(prefix="ref-guard-tests."))
home = run / "home"
home.mkdir()
env = {
    "PATH": os.environ["PATH"], "HOME": str(home), "XDG_CONFIG_HOME": str(home),
    "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null",
    "GIT_TERMINAL_PROMPT": "0", "LC_ALL": "C", "PYTHONDONTWRITEBYTECODE": "1",
}
print(f"Fixture root: {run}", flush=True)
installer = project / "bin/corral-ref-guard"
guard = project / "hooks/reference-transaction"

def command(cwd, *args, expect=0, message=None, stdin=None, extra_env=None):
    argv = [str(a) for a in args]
    print(f"$ (cd {shlex.quote(str(cwd))} && {shlex.join(argv)})", flush=True)
    if stdin is not None:
        print(f"stdin: {stdin!r}", flush=True)
    p = subprocess.run(argv, cwd=cwd, env=env | (extra_env or {}), input=stdin,
                       stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    print(p.stdout, end="" if p.stdout.endswith("\n") else "\n", flush=True)
    print(f"exit={p.returncode}", flush=True)
    if any(x in p.stdout.lower() for x in ("operation not permitted", "permission denied", "sandbox")):
        raise SystemExit("BLOCK: possible sandbox denial; stop")
    assert (p.returncode in expect if isinstance(expect, tuple) else
            p.returncode == expect if expect is not None else p.returncode != 0), p
    if message is not None:
        assert message in p.stdout, p
    return p.stdout.strip()

def git(cwd, *args, **kwargs):
    return command(cwd, "git", *args, **kwargs)

def tip(cwd, ref="HEAD"):
    return git(cwd, "rev-parse", "--verify", ref)

def write(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)

def fixture(name):
    repo = run / name / "repo"
    repo.mkdir(parents=True)
    git(repo, "init", "-b", "main", "--template=")
    git(repo, "config", "--local", "user.name", "Fixture")
    git(repo, "config", "--local", "user.email", "fixture@example.invalid")
    git(repo, "commit", "--allow-empty", "-m", "initial")
    write(repo / "tracked", "base\n")
    write(repo / ".gitignore", "ignored*\n")
    write(repo / "docs/agents/workflow-profile.md", "agent-corral: enabled\n")
    git(repo, "add", ".")
    git(repo, "commit", "-m", "base")
    base = tip(repo)
    git(repo, "branch", "integration/held")
    git(repo, "branch", "integration/free")
    git(repo, "switch", "-c", "task/candidate")
    write(repo / "tracked", "candidate\n")
    write(repo / "new", "new\n")
    write(repo / "ignored-target", "candidate ignored\n")
    git(repo, "add", ".")
    git(repo, "add", "-f", "ignored-target")
    git(repo, "commit", "-m", "candidate")
    candidate = tip(repo)
    git(repo, "switch", "main")
    linked = repo.parent / "linked"
    git(repo, "worktree", "add", str(linked), "integration/held")
    return repo, linked, base, candidate

def identity(path):
    s = path.stat()
    return (s.st_ino, s.st_mode, s.st_mtime_ns, hashlib.sha256(path.read_bytes()).hexdigest())

def test_guard():
    repo, linked, base, candidate = fixture("guard")
    hook = repo / ".git/hooks/reference-transaction"
    hook.parent.mkdir()
    other = hook.parent / "pre-commit"
    write(other, "#!/bin/sh\nexit 0\n")
    other.chmod(0o755)
    other_before = identity(other)
    write(hook, "foreign hook\n")
    foreign = identity(hook)
    command(linked, installer, "install", expect=None, message="BLOCK")
    assert identity(hook) == foreign
    command(linked, installer, "uninstall", expect=None, message="BLOCK")
    assert identity(hook) == foreign
    hook.unlink()  # disposable placeholder, not an existing user hook
    command(linked, installer, "install", expect=None, message="BLOCK",
            extra_env={"GIT_CONFIG_COUNT": "1", "GIT_CONFIG_KEY_0": "core.hooksPath",
                       "GIT_CONFIG_VALUE_0": "elsewhere"})
    assert not hook.exists()
    command(linked, installer, "install", message="PASS")
    installed = identity(hook)
    assert hook.read_bytes() == guard.read_bytes() and os.access(hook, os.X_OK)
    command(repo, installer, "install", message="PASS")
    assert identity(hook) == installed and identity(other) == other_before

    # Root is permitted to commit directly on main.
    write(repo / "root-doc.md", "root docs\n")
    git(repo, "add", "root-doc.md")
    git(repo, "commit", "-m", "root docs")
    main = tip(repo, "refs/heads/main")
    assert main != base
    # Worker ref changes must be denied by the hook, not by another Git rule.
    free = "refs/heads/integration/free"
    git(linked, "update-ref", "refs/heads/main", candidate, main,
        expect=None, message="protected ref update rejected")
    assert tip(repo, "refs/heads/main") == main
    git(linked, "branch", "-f", "integration/free", candidate,
        expect=None, message="protected ref update rejected")
    assert tip(repo, free) == base

    git(linked, "switch", "-c", "task/worker")
    write(linked / "ordinary", "ordinary task\n")
    git(linked, "add", "ordinary")
    git(linked, "commit", "-m", "ordinary worker commit")
    assert tip(linked) != base
    assert tip(repo, "refs/heads/main") == main

    # Move root off main so Git allows checking it out in the linked worktree.
    git(repo, "switch", "task/candidate")
    git(linked, "switch", "main")
    git(linked, "commit", "--allow-empty", "-m", "worker main",
        expect=None, message="protected ref update rejected")
    assert tip(linked) == main and tip(repo, "refs/heads/main") == main
    command(repo, installer, "uninstall", message="PASS")
    assert not hook.exists() and identity(other) == other_before

def test_ff():
    repo, linked, base, candidate = fixture("ff")
    command(repo, installer, "install", message="PASS")
    tree = git(linked, "rev-parse", "HEAD^{tree}")
    parent = git(linked, "rev-parse", "HEAD^")
    divergent = git(repo, "commit-tree", tree, "-p", parent, "-m", "divergent candidate")
    command(linked, ff, candidate, candidate, expect=None, message="expected-old mismatch")
    assert tip(linked) == base
    command(linked, ff, base, divergent, expect=None, message="Not possible to fast-forward")
    assert tip(linked) == base and (linked / "tracked").read_text() == "base\n"

    # Assert a conflicting ignored (untracked) file is not overwritten.
    conflict = linked / "ignored-target"
    write(conflict, "user content\n")
    command(linked, ff, "--ref", "integration/held", base, candidate, expect=None, message="BLOCK")
    assert tip(linked) == base and conflict.read_text() == "user content\n"
    # Wrong --ref blocks even when HEAD SHA matches (e.g. main == integration/held at base).
    command(repo, ff, "--ref", "integration/held", base, candidate, expect=None, message="target ref mismatch")
    assert tip(repo, "refs/heads/main") == base
    # Preserve the synthetic file under a non-conflicting name for the success case.
    kept = linked / "ignored-unrelated"
    conflict.rename(kept)
    command(linked, ff, "--ref", "integration/held", base, candidate, message="PASS")
    assert tip(linked) == candidate and tip(repo, "refs/heads/main") == base
    assert (linked / "tracked").read_text() == "candidate\n"
    assert kept.read_text() == "user content\n"
    command(linked, ff, "--ref", "refs/heads/integration/held", candidate, candidate, message="PASS")
    assert tip(linked) == candidate
    try:
        command(linked, ff, candidate, base, expect=None, message="BLOCK")
    finally:
        assert tip(linked) == candidate

    # Detached HEAD must fail --ref verification.
    git(linked, "checkout", "--detach", candidate)
    command(linked, ff, "--ref", "integration/held", candidate, candidate, expect=None, message="target ref mismatch")
    git(linked, "switch", "integration/held")

    # Case-only rename on case-insensitive FS must succeed while blocking conflicting case aliases and hardlink ambiguity.
    c_repo, c_linked, c_base, _ = fixture("case-rename")
    write(c_repo / "readme.txt", "old\n")
    git(c_repo, "add", "readme.txt")
    git(c_repo, "commit", "-m", "add lowercase readme")
    c_base = tip(c_repo)
    git(c_linked, "reset", "--hard", c_base)
    command(c_repo, installer, "install", message="PASS")
    git(c_repo, "switch", "-c", "task/case-rename", c_base)
    git(c_repo, "mv", "-f", "readme.txt", "README.txt")
    write(c_repo / "README.txt", "new\n")
    write(c_repo / "FOO.txt", "candidate foo\n")
    git(c_repo, "add", "README.txt", "FOO.txt")
    git(c_repo, "commit", "-m", "case rename and add FOO")
    c_candidate = tip(c_repo)
    # Also craft a candidate that keeps readme.txt AND adds README.txt with different content.
    blob_upper = git(c_repo, "hash-object", "-w", "--stdin", stdin="different upper\n")
    git(c_repo, "switch", "-c", "task/case-coexist", c_base)
    git(c_repo, "update-index", "--add", "--cacheinfo", f"100644,{blob_upper},README.txt")
    coexist_tree = git(c_repo, "write-tree")
    c_coexist = git(c_repo, "commit-tree", coexist_tree, "-p", c_base, "-m", "keep readme.txt and add README.txt")
    git(c_repo, "reset", "--hard", c_base)
    git(c_repo, "switch", "main")
    probe = c_linked / ".case-probe"
    write(probe, "x")
    case_insensitive = (c_linked / ".CASE-PROBE").exists()
    probe.unlink()
    if case_insensitive:
        # Candidate keeping readme.txt while adding README.txt must be rejected on case-insensitive FS.
        command(c_linked, ff, "--ref", "integration/held", c_base, c_coexist, expect=None, message="untracked path collision")
        assert tip(c_linked) == c_base and (c_linked / "readme.txt").read_text() == "old\n"
        # Hardlink ambiguity (omega.txt linked to readme.txt) must be conservatively rejected.
        hardlink = c_linked / "omega.txt"
        os.link(c_linked / "readme.txt", hardlink)
        command(c_linked, ff, "--ref", "integration/held", c_base, c_candidate, expect=None, message="untracked path collision")
        assert tip(c_linked) == c_base
        hardlink.unlink()
        # Untracked lowercase alias foo.txt must block adding FOO.txt.
        untracked_alias = c_linked / "foo.txt"
        write(untracked_alias, "user foo\n")
        command(c_linked, ff, "--ref", "integration/held", c_base, c_candidate, expect=None, message="untracked path collision")
        assert tip(c_linked) == c_base and untracked_alias.read_text() == "user foo\n"
        untracked_alias.unlink()
    # Clean worktree with tracked readme.txt -> README.txt must pass on both case-insensitive and case-sensitive FS.
    command(c_linked, ff, "--ref", "integration/held", c_base, c_candidate, message="PASS")
    assert tip(c_linked) == c_candidate
    assert (c_linked / "README.txt").read_text() == "new\n"
    assert (c_linked / "FOO.txt").read_text() == "candidate foo\n"

def test_install_and_opt_in():
    global installer, ff
    # Install only into the fixture HOME. Exercise the actual symlinked commands.
    command(run, project / "install.sh")
    command(run, project / "install.sh")
    for source in (project / "bin").glob("corral-*"):
        link = home / ".local/bin" / source.name
        assert link.is_symlink() and link.resolve() == source and os.access(link, os.X_OK)
    installer = home / ".local/bin/corral-ref-guard"
    ff = home / ".local/bin/corral-ff"
    assert "rm -f" not in installer.read_text()

    repo, linked, base, candidate = fixture("not-enabled")
    profile = repo / "docs/agents/workflow-profile.md"
    profile.write_text("not agent-corral: enabled\n")
    linked_profile = linked / "docs/agents/workflow-profile.md"
    linked_profile.write_text("agent-corral: disabled\n")
    hook = repo / ".git/hooks/reference-transaction"
    command(repo, installer, "install", expect=None, message="not enabled")
    assert not hook.exists()
    command(linked, ff, base, candidate, expect=None, message="not enabled")
    assert tip(linked) == base
    # Alternate accepted profile path and blocked uninstall after opt-out.
    profile.write_text("agent-corral: disabled\n")
    alternate = repo / "docs/agents/orchestration.md"
    write(alternate, "agent-corral: enabled\n")
    command(repo, installer, "install", message="PASS")
    before = identity(hook)
    alternate.unlink()
    command(repo, installer, "uninstall", expect=None, message="not enabled")
    assert identity(hook) == before
    write(alternate, "agent-corral: enabled\n")
    command(repo, installer, "uninstall", message="PASS")
    assert not hook.exists()

ff = project / "bin/corral-ff"
tests = {"install-and-opt-in": test_install_and_opt_in, "guard": test_guard, "ff": test_ff}
for name in sys.argv[2:] or tests:
    tests[name]()
    print(f"PASS {name}", flush=True)
print("PASS ref-guard tests", flush=True)
PY
