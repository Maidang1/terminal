---
status: accepted
---

# Build an agent-aware terminal

Build a terminal that exposes an agent-neutral context and control boundary, not
an application that hosts an agent conversation. Codex CLI remains an ordinary
terminal process and is integrated through MCP; the terminal does not use Codex
App Server, own agent tasks, configure models, or reserve permanent Agent UI.
This preserves terminal independence and prevents Codex-specific lifecycle and
protocol concerns from shaping the terminal core.

