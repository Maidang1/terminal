# V1 Implementation Plan

Status: Accepted sequence; implementation not started

## Delivery Strategy

Build the terminal baseline first, then prove read-only Context behavior before
adding any safe UI action. Every milestone must leave the application usable as
a terminal and produce evidence that can be rerun after an upstream Ghostty
upgrade.

## Milestone 0: Repository And Baseline

Deliverables:

- Establish the repository as a fork of the latest verified stable Ghostty tag.
- Configure an `upstream` remote and document the stable-release upgrade flow.
- Build and run the unmodified macOS application in release-equivalent mode.
- Record upstream unit, integration, and macOS test commands.
- Capture startup, input-to-render, idle memory, and sustained-output baselines.
- Establish a development signing identity for the App and future helpers.

Exit evidence:

- A reproducible local build and test run.
- A baseline performance report.
- No Agent or Context changes in terminal behavior.

## Milestone 1: Context Core

Deliverables:

- Add the canonical surface topology and ephemeral ID model.
- Convert existing shell-integration markers into Command Blocks without prompt
  parsing.
- Produce immutable topology and bounded content snapshots off hot paths.
- Implement Revision tracking and bounded wait semantics.
- Add Context preferences, Private Context, status indication, and the Context
  Inspector using an in-process fake client.
- Validate full semantics on local zsh and explicit `unknown` degradation.

Exit evidence:

- Domain and UI tests pass without an XPC service or Codex.
- Context off matches the Ghostty baseline.
- Context on satisfies the initial performance budget.

## Milestone 2: Secure Context Broker

Deliverables:

- Add the bundled XPC broker and typed App interface.
- Add the per-App-Instance Unix socket and JSON-RPC version handshake.
- Verify peer process and bundled-code signature.
- Issue connection-bound capabilities after authorization.
- Implement Share Grants, denial suppression, request coalescing, revocation,
  rate limiting, overload behavior, and in-memory metadata audit.
- Add a protocol test client independent of MCP.

Exit evidence:

- Unsigned, stale, cross-instance, and disconnected clients are rejected.
- Broker termination does not interrupt a live shell or foreground process.
- Private Context and content boundaries pass security tests.

## Milestone 3: Codex Read Path

Deliverables:

- Build the signed Swift MCP adapter using a pinned official Swift SDK.
- Implement `list_surfaces`, `list_commands`, `read_command`,
  `wait_for_change`, and `list_attachments`.
- Perform repository grouping only in the adapter.
- Add the minimal `terminal-context` Skill and package it with MCP configuration
  as a local Codex plugin.
- Add explicit install, health check, upgrade, disable, and uninstall flows.
- Add Share Selection or Visible Screen with Agent and ephemeral Attachment
  delivery.

Exit evidence:

- MCP contract and Inspector tests pass offline.
- A real local Codex CLI can complete the accepted read-only multi-window flow.
- Codex running outside this terminal receives a clear unavailable result.
- Plugin removal leaves no active Context access.

## Milestone 4: Safe UI Requests

Deliverables:

- Implement `reveal_surface` as a non-focusing, non-modal Reveal Request.
- Implement `create_surface` with per-request confirmation, placement selection,
  rate limiting, and existing-pane directory cloning only.
- Serialize UI actions and surface accepted, denied, expired, and failed states.
- Prove that tool schemas cannot carry command text or arbitrary paths.

Exit evidence:

- Focus never changes without direct user action.
- Repeated or denied requests cannot spam the UI.
- New surfaces launch only the normal configured shell in a cloned directory.
- No Terminal Context route can execute an agent-provided command.

## Milestone 5: Release And Dogfood Gate

Deliverables:

- Run all upstream, domain, protocol, security, UI, failure, and performance
  suites.
- Perform a stable Ghostty tag upgrade rehearsal.
- Perform installation and removal tests from a clean user configuration.
- Use the application as the default terminal for ten consecutive working days.
- Record crashes, input interruptions, process loss, permission confusion,
  performance regressions, and false semantic state during dogfooding.

Exit evidence:

- No Context-caused crash, input interruption, or process loss during the
  dogfood period.
- All budgets and V1 acceptance criteria pass.
- Known limitations and upgrade instructions are documented.

## Verification Matrix

| Concern | Highest test seam | Required evidence |
| --- | --- | --- |
| Terminal compatibility | Full App against Ghostty baseline | Upstream tests and behavior smoke |
| Semantic context | App snapshot API | zsh command fixtures and expiration cases |
| Authorization | Broker protocol boundary | Peer, grant, private, denial, revoke tests |
| MCP behavior | Adapter stdio boundary | Schema and MCP Inspector contract tests |
| UI safety | Full App UI | Non-modal share, reveal, create, revoke tests |
| Failure isolation | Full process graph | Forced adapter and broker termination |
| Performance | Release App benchmark | Baseline comparison with Context off/on |
| Real integration | Local Codex smoke | Accepted multi-window workflow |

## Performance Gates

- No Context IPC, disk access, protocol parsing, or content copying on input,
  PTY ingestion, or rendering hot paths.
- Context off has near-zero measurable runtime overhead.
- Context on adds no more than 1 ms to p95 input-to-render latency.
- Context adds no more than 50 ms to App startup.
- Content reads default to 256 KiB and never exceed 1 MiB.
- Overload produces a structured error instead of terminal backpressure.

## Open Bootstrap Details

These are intentionally deferred until implementation starts because they do
not alter the accepted architecture:

- Product name, bundle identifiers, and signing identity
- Exact Ghostty stable tag verified on the bootstrap date
- Context Inspector shortcut and final macOS copy
- Proposed pagination and timeout defaults in the protocol draft
- Benchmark harness details after the upstream test layout is present
