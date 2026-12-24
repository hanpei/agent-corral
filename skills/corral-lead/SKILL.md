---
name: corral-lead
description: Register the current Herdr terminal as this project's Lead.
---

Run `corral-lead` from the project's main checkout and report the result to the user.
Add `--show` only if the user asks to see the Orchestrator. Relay the `terminal.park` command and warn that closing the tab ends the terminal.
If the Orchestrator is not ready, read its terminal and leave trust or permission dialogs to the user.
On BLOCK, relay the error verbatim and stop. Do not kill terminals or work around the refusal.
