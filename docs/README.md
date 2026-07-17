# Design Document Index

## Product And Protocol

- [V1 Agent-Aware Terminal](specs/v1-agent-aware-terminal.md) defines the user
  problem, V1 scope, behavior, constraints, and acceptance criteria.
- [Terminal Context Protocol v1](protocol/terminal-context-v1.md) defines the
  process boundaries, authorization lifecycle, data model, MCP tools, and error
  semantics.
- [V1 Implementation Plan](plans/v1-implementation.md) sequences delivery and
  names the evidence required at each gate.

## Accepted Architecture Decisions

- [ADR 0001](adr/0001-fork-ghostty-and-track-stable-releases.md): fork Ghostty
  and track stable releases.
- [ADR 0002](adr/0002-build-an-agent-aware-terminal.md): build an agent-aware
  terminal rather than an agent host.
- [ADR 0003](adr/0003-isolate-context-access-across-three-processes.md):
  isolate context access across the App, broker, and adapter.
- [ADR 0004](adr/0004-keep-context-live-and-capability-scoped.md): keep context
  live, ephemeral, and capability-scoped.
- [ADR 0005](adr/0005-prevent-agent-command-and-input-injection.md): prevent
  agent command and input injection.

