# Design Document Index

## Product And Protocol

- [V1 Agent-Aware Terminal](specs/v1-agent-aware-terminal.md) defines the user
  problem, V1 scope, behavior, constraints, and acceptance criteria.
- [Terminal Context Protocol v1](protocol/terminal-context-v1.md) defines the
  process boundaries, authorization lifecycle, data model, MCP tools, and error
  semantics.
- [V1 Implementation Plan](plans/v1-implementation.md) sequences delivery and
  names the evidence required at each gate.

## Delivery Evidence

- [Milestone 0 Baseline](baselines/milestone-0.md) records the imported Ghostty
  release, reproducible commands, observed toolchain results, and remaining
  baseline gates.
- [Milestone 1 Context Core](baselines/milestone-1.md) records the semantic
  command, bounded content, privacy, UI, and Context-off/on performance evidence.
- [Milestone 2 Local Context Broker](baselines/milestone-2.md) records the typed
  XPC boundary, local peer rejection matrix, authority cleanup, quotas, and
  ad-hoc-only build limitations.
- [Milestone 3 Codex Read Path](baselines/milestone-3.md) records the Swift MCP
  adapter, Codex plugin lifecycle, bounded waits, explicit Attachments, clean
  Codex CLI smoke, and local-only limitations.
- [Milestone 4 Safe UI Requests](baselines/milestone-4.md) records exact action
  schemas, broker-owned admission and deadlines, non-modal approval, restricted
  Ghostty mutations, and action race evidence.
- [Milestone 5 Release And Dogfood Gate](baselines/milestone-5.md) records final
  verification, stable-tag availability, clean-user checks, and the required
  ten-working-day daily-use log. It remains in progress.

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
