---
name: corral-lead
description: Register the current Herdr terminal as this project's Lead only at the user's request.
---

Run `corral-lead` from the project's main checkout only when the user asks. Never guess arguments or retry automatically.
Add `--show` only if the user asks to see the Orchestrator. Relay the `terminal.park` command and warn that closing the tab ends the terminal.

- On CONFIRM, relay the full output verbatim. Highlight every terminal that will end, especially working sessions and programs with unknown status. A change between working, reported non-working and unknown requires fresh confirmation. Closing interrupts their work and cannot undo in-flight side effects. Wait for explicit approval of this exact list before running the printed `corral-lead --replace <addr>@<created_ms> --affected <sha8>` command unchanged.
- On BLOCK, relay the full output including any affected terminals and stop. If the old Lead has no reported status, ask the user to check it for a trust prompt or incomplete startup. A fresh CONFIRM requires fresh approval. Never kill terminals by hand or work around a refusal. If the Orchestrator is not ready or delivery is uncertain, read its terminal and leave trust or permission dialogs to the user.
- The Lead promptly records the user’s authorization verbatim and any scope changes in `STATE.md` or the requirements file, without waiting for context to run low. On PASS, list only the names in the project's `_runs/` directory. With no active batch, report registration, ask about any manually started Orchestrator or old Lead session, and stop. Otherwise the new Lead first reads `STATE.md`, the approved requirements file and `corral-status` output, relies on the two files for authorization and flags conflicts for confirmation. Read `workflow.md`, notes and other documents later, only the sections a task needs. Use the previous Lead session only as a reference when needed, exclude Advisor, review and other sessions in the same directory, and ask the user to identify the Lead session if unsure. Report handover complete only after verifying STATE.md and receiving all Orchestrator acknowledgements, including manual sessions.
