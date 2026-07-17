---
status: accepted
---

# Isolate context access across three processes

Split integration across the Ghostty-based App, a bundled XPC Context Broker,
and a signed Swift MCP adapter. The App owns terminal state and user-facing UI,
the broker owns untrusted protocol parsing and authorization, and the adapter
translates the agent-neutral local protocol to MCP. The extra IPC boundary is
accepted so adapter or broker failure cannot interrupt PTYs, input, or rendering.

## Consequences

Terminal state crosses processes only as bounded immutable values. The design
requires protocol versioning, process lifecycle tests, and code-signing checks,
but it keeps agent connectivity outside the terminal's failure domain.

