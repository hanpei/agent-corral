---
name: corral-lead
description: Register the current Herdr terminal as this project's Lead only at the user's request.
---

Run `corral-lead` from the project's main checkout only when the user asks. Never guess arguments or retry automatically.
Add `--show` only if the user asks to see the Orchestrator. Relay the `terminal.park` command and warn that closing the tab ends the terminal.

- On CONFIRM, relay the full output verbatim. Highlight every terminal that will end, especially working sessions and programs with unknown status. A change between working, reported non-working and unknown requires fresh confirmation. Closing interrupts their work and cannot undo in-flight side effects. Wait for explicit approval of this exact list before running the printed `corral-lead --replace <addr>@<created_ms> --affected <sha8>` command unchanged.
- On BLOCK, relay the full output including any affected terminals and stop. If the old Lead has no reported status, ask the user to check it for a trust prompt or incomplete startup. A fresh CONFIRM requires fresh approval. Never kill terminals by hand or work around a refusal. If the Orchestrator is not ready or delivery is uncertain, read its terminal and leave trust or permission dialogs to the user.
- On PASS, report registration and remind the user that the new Lead must first read STATE.md, the approved requirements and `corral-status` output, consulting the previous session if needed. Report handover complete only after verifying STATE.md and receiving all Orchestrator acknowledgements, including manual sessions.
