---
status: accepted
---

# Prevent agent command and input injection

The Terminal Context API never executes an agent-provided command, sends keys or
text, pastes clipboard data, changes focus automatically, closes a surface, or
terminates a process. Codex remains responsible for command execution under its
own sandbox and approval policy. V1 permits only non-modal Reveal Requests and
confirmed Surface Requests that clone an existing pane's directory, preventing
the terminal integration from becoming a sandbox escape or input-confusion path.

