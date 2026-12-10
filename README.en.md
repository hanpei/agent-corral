# agent-corral

[中文](README.md) | English

A lightweight multi-agent workflow spec and Git/CLI guardrail toolkit for solo local development with Herdr. Built for projects using Git worktrees and clear boundaries across local coding agents without heavy frameworks or repo clutter. It covers only **contracts, isolation, verification, and delivery**, stays methodology-agnostic, defaults to single-session work, and activates only when explicitly authorized in an opted-in repo; see [`workflow.md`](workflow.md) for full rules.

## Quick Start

- **Requirements**: `git`, `bash`, `python3`, `shasum` (macOS / Unix); `hc` (`herdr-core`, only for `corral-spawn`/`corral-teardown`); `~/.local/bin` on `PATH`.

### 1. Install from a Stable Clone

Do not install from your dev checkout or a task worktree—edits there immediately affect running tools and rules. Clone a separate copy to a long-lived path, check out a verified commit (at minimum, one where the tests pass), and install from there. Replace `VERIFIED_SHA` with that commit's full SHA first; if any step fails, installation does not proceed:

```sh
git clone https://github.com/hanpei/agent-corral.git ~/.local/share/agent-corral &&
cd ~/.local/share/agent-corral &&
git checkout VERIFIED_SHA &&
./install.sh
```

`install.sh` only symlinks `bin/corral-*` into `~/.local/bin/` and never touches dotfiles, global rules, Herdr templates, or Git config. Any existing entry pointing elsewhere exits with `BLOCK` without overwriting.

### 2. Opt a Project In (3 Steps)

Mutating commands require explicit opt-in and refuse to run otherwise. Before first use, open the target repo's main checkout with each agent so the user can confirm folder trust.

1. Copy [`templates/project-profile.md`](templates/project-profile.md) to `docs/agents/workflow-profile.md` (or reuse `docs/agents/orchestration.md`), fill in every item for your project, and keep `agent-corral: enabled` on line 1; in `AGENTS.md`, tell agents to read the stable clone's `workflow.md` (absolute path) and the project profile only when the user explicitly asks for Herdr orchestration; then commit these changes.
2. With authorization, run `corral-ref-guard install` from the repo root. The hook guards against linked worktrees accidentally moving `main` or `integration/*` while leaving the primary checkout unaffected; **it is an accident guard, not a security boundary**, never overwriting external hooks or bypassing `core.hooksPath`.
3. Smoke-test spawn, checks, fast-forward merge, and teardown with one small ticket.

## Roles at a Glance

| Role | Responsibility |
| --- | --- |
| **Lead** | Works with the user on goals, scope, acceptance criteria, and delivery; never splits technical tickets, spawns workers, or writes code. |
| **Orchestrator** | Splits approved work, writes contracts, dispatches workers, verifies scope/reports, fast-forward merges, and cleans up; never changes scope unilaterally. |
| **Worker** | `implementer` commits within allowed paths and writes a report; `reviewer`/`verifier` verify read-only and write reports; no sub-agents. |
| **Advisor** *(optional)* | Read-only second opinion (design reviews, workflow audits, UX walkthroughs) outside the dispatch/approval path. |

See [`workflow.md`](workflow.md) for details.

## CLI Reference

| Command | Opt-in | Purpose |
| --- | :---: | --- |
| `corral-ref-guard` | Yes | Install/uninstall the hook protecting `main` and `integration/*`. |
| `corral-spawn` | Yes | Validate contract & base SHA, create worktree, atomically write JSON, and launch/verify a worker via `hc` (`--no-worktree` is for reviewers/verifiers only). |
| `corral-scope` | No | Validate `Allowed paths:` in a contract, or check that `base..candidate` stays in scope. |
| `corral-report` | No | Validate exact `base`/`candidate` SHAs, `verdict=PASS`, and the three required report sections. |
| `corral-ff` | Yes | Verify target branch (`--ref` recommended), old SHA, and untracked/ignored collisions before `--ff-only`. |
| `corral-teardown` | Yes | Verify terminal identity, `hc` session, clean worktree (no ignored files), and merge into main before removing one task's resources (never `--force`/`-D`). |

Run `--help` on `corral-spawn` and `corral-teardown` for flags; see [`workflow.md`](workflow.md) for other usage.

## External Workspace

```text
<worktrees>/<repo>/              # Plain directory, kept long-term
├── _notes/                      # Plain directory, private long-term notes (never cleaned with batches)
├── _runs/<batch>/               # Plain directory, deleted after batch (manual: STATE.md/contracts/messages/reports; CLI: tasks/)
├── integration/<batch>/         # git worktree add (optional), removed after batch
└── task/<batch>-<id>-<attempt>/ # git worktree add (created by corral-spawn), removed after batch
```

Workers may write reports to another sandbox-authorized root before the Orchestrator archives them into `reports/`. Once a task is merged into `main`, its report and evidence are collected, and nothing is using its resources, remove its terminal, worktree, and branch via `corral-teardown` (this ends a worker that is still running); if `integration/<batch>` was used, once clean and unused, remove its worktree with `git worktree remove` and delete the branch with `git branch -d` (never delete directories directly or force-delete). Once the summary and evidence are collected, move long-term notes into `_notes/` and delete `_runs/<batch>/`; the main repo, stable clone, and `_notes/` are never cleaned with batches.

## Maintenance & Troubleshooting

- **Updating the stable clone**: Update to a verified commit only when no opted-in project has an active batch (record the SHA in `STATE.md`); re-run `./install.sh` if new `corral-*` commands were added.
- **Hook changes**: Run `corral-ref-guard uninstall` in every opted-in project with the old version first, update the stable clone, then run `corral-ref-guard install`.
- **Moving the install location**: Verify and remove only old `corral-*` symlinks in `~/.local/bin/` (leave other files untouched), then run `./install.sh` from the new clone and update the stable-clone path in each opted-in project's `AGENTS.md`.
- **First message did not start**: For `sent=false`, read the terminal to confirm it never arrived; for `sent=true` and `started=false` (a trust dialog is only a possible cause, not confirmed), read the terminal to confirm it has not started. Clear any blocker, resend once, and verify—never spawn a duplicate.
- **Opting out**: With authorization, run `corral-ref-guard uninstall` from the repo root first, then remove the opt-in marker.

## Running Tests

Tests run in disposable temp dirs with isolated Git repos and mock `hc`—never launching real workers or modifying the current repo:

```sh
for t in tests/test-*.sh; do "$t" || exit 1; done
```
