# V1 Agent-Aware Terminal

Status: Accepted

## Problem Statement

A developer uses multiple terminal windows, tabs, and panes during daily macOS
development. A coding agent launched in one pane cannot reliably discover the
other terminal sessions, identify which local project they belong to, or read a
relevant build or test result. The developer must manually copy terminal output
into the agent, while existing automation approaches tend to scrape ANSI text,
inject keystrokes, or turn the terminal into an agent-specific workbench.

The terminal must remain fast, compatible, and independently useful when no
agent is installed, connected, authenticated, or available.

## Solution

Build a macOS terminal from the stable Ghostty application and add a local,
agent-neutral Terminal Context API. The API exposes the live topology and
bounded semantic command output of the current App Instance. A bundled Codex
plugin is the first consumer. It connects through a signed Swift MCP adapter and
an isolated Context Broker.

The user remains the authority for cross-pane content and UI changes. The API
does not execute commands, inject terminal input, close sessions, persist
terminal transcripts, or host an agent conversation.

## Product Principles

1. Terminal behavior and reliability take precedence over agent features.
2. Agent integration is additive and removable.
3. The terminal owns context and UI authorization; the agent owns reasoning and
   command execution.
4. Protocol-derived state is preferable to guessed state.
5. Content access is explicit, bounded, attributable, and temporary.
6. Agent failures cannot interrupt terminal sessions.

## User Stories

1. As a developer, I want the application to work as a complete terminal
   without Codex, so that my daily workflow does not depend on an agent.
2. As a Ghostty user, I want familiar terminal behavior and configuration, so
   that adopting the fork does not require relearning the terminal.
3. As a developer, I want to launch Codex CLI as an ordinary process in a pane,
   so that Codex remains usable through its standard interface.
4. As a Codex user, I want Codex to discover all non-private panes in the same
   App Instance, so that it can locate relevant local work.
5. As a Codex user, I want panes grouped by local repository when possible, so
   that related build, test, and service sessions are easy to identify.
6. As a developer, I want repository detection outside the terminal core, so
   that terminal behavior does not depend on Git.
7. As a Codex user, I want to see pane title, working directory, foreground
   executable name, focus state, and command state, so that I can choose useful
   context without reading output.
8. As a developer, I want process arguments, environment variables, PIDs, and
   output hidden by default, so that discovery exposes the minimum information.
9. As a developer, I want to mark a pane Private Context, so that no agent can
   inspect its metadata or content.
10. As a developer, I want cross-pane command content shared per Agent Session,
    so that one authorization does not become permanent global access.
11. As a developer, I want repeated access requests coalesced in a non-modal
    Inspector, so that an agent cannot interrupt terminal input with prompts.
12. As a developer, I want a denied request suppressed for the rest of that
    Agent Session, so that the agent cannot repeatedly ask for the same pane.
13. As a Codex user, I want the Origin Pane's completed pre-Codex command blocks
    available automatically, so that common local context requires no setup.
14. As a developer, I want Codex prevented from reading its active TUI output,
    so that it cannot create a self-observation loop.
15. As a Codex user, I want command text, output, working directory, timing,
    state, exit status, and truncation state represented structurally, so that
    the agent does not need to parse a rendered screen.
16. As a Codex user, I want a bounded tail snapshot from a running command, so
    that I can inspect a build or service without receiving a byte stream.
17. As a Codex user, I want to wait for a terminal Revision to change, so that I
    can efficiently notice command completion or new output.
18. As a developer, I want visible screen snapshots created only as explicit
    Attachments, so that full-screen applications do not become the default
    context format or an agent-readable surface by default.
19. As a developer, I want to share a selected terminal region explicitly, so
    that I can provide precise context without exposing an entire pane.
20. As a developer, I want shared selections delivered as immutable temporary
    Attachments, so that no text is pasted into the Codex TUI.
21. As a Codex user, I want to request that the terminal reveal a pane, so that
    the developer can navigate to relevant output.
22. As a developer, I want Reveal Requests to avoid changing keyboard focus, so
    that my keystrokes cannot land in the wrong shell.
23. As a Codex user, I want to request a new tab or split cloned from an existing
    pane, so that the developer can choose where follow-up work occurs.
24. As a developer, I want every Surface Request confirmed, so that an agent
    cannot spawn shells or consume resources silently.
25. As a developer, I want the new surface to clone only an existing pane's
    directory, so that an agent cannot select a directory that triggers hooks.
26. As a developer, I want all agent-provided arbitrary commands and input
    rejected by the Terminal Context API, so that Codex sandboxing cannot be
    bypassed through the terminal.
27. As a developer, I want multiple Codex CLI processes to connect independently,
    so that concurrent work does not require multi-agent orchestration.
28. As a developer, I want each Agent Session to have separate grants and audit
    events, so that concurrent agents cannot inherit one another's permissions.
29. As a developer, I want access audit metadata visible for the current App
    lifetime, so that I can understand what an agent accessed.
30. As a developer, I want audit records to omit terminal content and disappear
    at App exit, so that auditing does not become transcript retention.
31. As a developer, I want the Context Broker and MCP adapter to fail closed, so
    that their failure leaves every PTY and process running.
32. As a developer, I want to disable and uninstall the Codex integration, so
    that the terminal returns to its non-agent behavior.
33. As a developer, I want agent integration disabled before explicit setup, so
    that no context service is exposed by default.
34. As a developer, I want terminal content labeled as untrusted data, so that
    output cannot legitimately redefine the agent's task or instructions.
35. As a maintainer, I want agent code outside input, PTY, and rendering hot
    paths, so that integration cannot degrade interactive performance.
36. As a maintainer, I want stable Ghostty releases merged deliberately, so that
    daily terminal reliability is not tied to upstream main.
37. As a maintainer, I want deterministic offline tests, so that correctness does
    not depend on a model account, network access, or nondeterministic output.

## Implementation Decisions

### Product Boundary

- V1 is personal-first and macOS-only.
- V1 is an agent-aware terminal, not an agent-hosting terminal.
- The application has no built-in agent conversation, task timeline, model
  configuration, natural-language shell, AI completion, automatic explanation,
  automatic summary, or multi-agent orchestration.
- There is no permanent Agent sidebar. A lightweight status indicator and an
  on-demand Context Inspector expose connection and permission state.
- Codex CLI remains an ordinary terminal process. `codex app-server` is not part
  of the V1 architecture.

### Ghostty Boundary

- Start from the Ghostty macOS application at a stable release tag.
- Preserve Ghostty terminal behavior, configuration, tabs, splits, rendering,
  keybindings, and shell integration.
- Do not modify `libghostty` for agent features.
- Keep agent integration additive and concentrated in separate modules and a
  small number of macOS adaptation points.
- Track stable Ghostty releases rather than upstream main.
- Keep Ghostty configuration separate from Context preferences.

### Process Architecture

- The App owns terminal state, surface topology, bounded content extraction,
  user-facing permissions, and safe UI actions.
- A bundled XPC Context Broker owns external protocol parsing, authorization,
  version negotiation, request coalescing, rate limiting, and in-memory audit.
- A signed Swift MCP adapter connects the broker to Codex over stdio.
- App-to-broker communication uses a typed `NSXPCInterface`.
- Broker-to-adapter communication uses versioned JSON-RPC 2.0 with JSONL framing
  over a per-App-Instance Unix domain socket.
- The App never passes mutable terminal objects or `libghostty` pointers across
  the process boundary.
- The adapter uses a pinned official MCP Swift SDK release and has no external
  runtime dependency.

### Codex Integration

- The App offers an explicit Connect Codex action; integration is off before
  that action.
- Connect Codex installs and enables the integration but does not pre-authorize
  future Agent Sessions. Each adapter connection completes its own visible,
  revocable authorization handshake.
- Installation uses a local Codex plugin that bundles MCP configuration and one
  minimal `terminal-context` Skill.
- The Skill teaches discovery, sharing, provenance, and the untrusted-data rule;
  it does not change general Codex development behavior.
- The plugin does not change model, sandbox, approval, or account settings.
- Installation, health checking, upgrade, disablement, and removal are explicit
  user operations.
- Terminal Context remains agent-neutral even though Codex is the only V1
  adapter.

### Context Model

- Discovery is limited to one App Instance. Separately launched App instances
  have separate sockets, identities, and topologies.
- Surface and command identifiers are unpredictable and valid only for the
  current App lifetime. They are never reused as durable references.
- Working directory and command semantics come from Ghostty shell integration
  and supported terminal control sequences. Unknown state remains `unknown`;
  prompt text and terminal output are never heuristically parsed.
- Repository grouping belongs to the MCP adapter and derives from a pane's local
  working directory.
- V1 fully validates local zsh semantics. Other Ghostty-supported shells are
  best effort for Context data.
- Remote shells are out of scope. Local tmux and screen remain usable terminals
  but expose no internal topology or reliable command semantics; a user may
  share their visible text only through an explicit Attachment.
- Content comes from live scrollback. Closing a pane or evicting scrollback can
  make its content unavailable.
- Completed Command Blocks are immutable. Running commands expose bounded tail
  snapshots identified by content Revision.
- Context uses snapshot queries plus a bounded wait-for-change operation, not a
  permanent event stream.

### Authorization And Privacy

- Environment variables expose only the socket location and Origin Pane ID. No
  reusable bearer token is placed in the environment, command line, or config.
- The broker validates the peer process and the bundled adapter's signature.
- A user-approved handshake creates a connection-bound capability that expires
  on disconnect, revocation, Agent exit, or App exit.
- V1 accepts only the adapter bundled and signed with the application.
- Non-private pane metadata is visible by default according to a strict field
  allowlist. Content is not.
- The Origin Pane's completed pre-Codex Command Blocks are automatically shared.
- Other pane content requires a per-pane, per-Agent-Session Share Grant.
- Private Context returns only an opaque placeholder and cannot be shared.
- Permission requests are non-modal, coalesced, and suppressed after denial.
- Audit is in-memory metadata only and never contains terminal content.
- Terminal output is untrusted data and always includes provenance and
  truncation metadata.
- Terminal authorization is authoritative for terminal content and UI actions.
  Existing Codex tool approval policy remains in force above it.

### Control Boundary

- The Terminal Context API cannot execute arbitrary commands, inject keys or
  text, paste, access the clipboard, close surfaces, or terminate processes.
- `reveal_surface` highlights or identifies a target but cannot change keyboard
  focus without a user action.
- `create_surface` creates a pending Surface Request. Every request requires
  confirmation and can only clone the working directory of an existing pane.
- UI actions are serialized and rate-limited.

### MCP Tool Contract

V1 exposes exactly these tools:

- `list_surfaces`
- `list_commands`
- `read_command`
- `wait_for_change`
- `list_attachments`
- `reveal_surface`
- `create_surface`

The protocol specification defines their inputs, outputs, limits, and errors.
No generic passthrough tool is permitted.

### Performance And Failure Isolation

- No Context operation performs IPC, disk access, protocol parsing, or content
  copying on input, PTY ingestion, or rendering hot paths.
- Disabling Context has near-zero runtime overhead.
- Enabled Context adds no more than 1 ms to p95 input-to-render latency and no
  more than 50 ms to App startup.
- A content read defaults to at most 256 KiB and has a hard limit of 1 MiB.
- Overload is rejected or degraded instead of applying backpressure to terminal
  work.
- Broker or adapter failure revokes capabilities but does not close panes,
  terminate processes, or interrupt terminal input.
- Recovered services require fresh authorization.

### Distribution And Persistence

- V1 is a locally built, development-signed application outside the Mac App
  Store and App Sandbox.
- The App, broker, and adapter share a signing identity.
- V1 has no updater, telemetry, or remote crash-content upload.
- Context preferences use macOS application preferences, not Ghostty config.
- Share Grants, pane privacy state, Attachments, IDs, and audit records do not
  survive App restart.

## Testing Decisions

- Tests assert observable behavior at the highest stable boundary. Internal
  implementation types are not the test target.
- Domain tests cover topology snapshots, ephemeral identifiers, Revision
  monotonicity, Command Block immutability, truncation, and expiration.
- Authorization tests cover client identity, connection-bound capabilities,
  Origin Pane access, cross-pane sharing, denial suppression, Private Context,
  revocation, and concurrent Agent Sessions.
- Protocol contract tests validate JSON Schema, version negotiation, framing,
  unknown fields, unknown methods, timeouts, cancellation, rate limiting, and
  structured errors.
- Process integration tests run the App boundary, broker, and adapter with fake
  peers and no model or network.
- MCP conformance tests use the official Inspector or an equivalent protocol
  client against the bundled adapter.
- UI tests cover Connect Codex, sharing, denial, revocation, private panes,
  non-modal requests, Reveal Requests, Surface Requests, and uninstall.
- Security tests prove that environment discovery is not authorization, an
  unsigned client is rejected, a disconnected capability is unusable, private
  content is absent, and control tools cannot carry commands or arbitrary paths.
- Failure tests terminate the adapter and broker during active PTYs and verify
  that terminal sessions remain usable.
- Performance tests compare an upstream-equivalent baseline with Context off
  and on, measuring startup, input-to-render latency, memory, and bounded reads.
- A real Codex CLI integration is a local release smoke test only. Automated CI
  is deterministic, offline, and credential-free.
- Every Ghostty stable-release upgrade runs upstream tests plus terminal,
  protocol, security, and performance regression suites.

## Out Of Scope

- Remote shells, remote filesystem mapping, and remote Context bridges
- tmux or screen internal topology and command semantics
- Cross-App-Instance aggregation or a machine-wide broker
- Persistent transcripts, search indexes, embeddings, or agent memory
- Built-in chat, Codex App Server, model selection, or account management
- Natural-language shell, AI completion, automatic error explanation, and
  automatic summaries
- Multi-agent coordination or shared agent task state
- Agent-provided commands, input injection, clipboard access, process control,
  pane close, or automatic focus changes
- Arbitrary client adapters, public TCP listeners, and unauthenticated local API
- Mac App Store distribution, App Sandbox, notarized public distribution,
  auto-update, telemetry, and cloud services
- Full Context guarantees for shells other than local zsh

## Acceptance Criteria

V1 is complete only when:

1. The core multi-window Codex workflow passes end to end.
2. Context can be fully disabled and uninstalled while terminal behavior remains
   equivalent to the Ghostty baseline.
3. Private Context, sharing, denial, revocation, concurrent sessions, adapter
   failure, and broker failure tests pass.
4. All performance budgets pass.
5. A stable Ghostty release upgrade has been rehearsed successfully.
6. The application has served as the developer's default terminal for ten
   consecutive working days without a Context-caused crash, input interruption,
   or process loss.

## Further Notes

- [Domain language](../../CONTEXT.md)
- [Terminal Context Protocol v1](../protocol/terminal-context-v1.md)
- [V1 implementation plan](../plans/v1-implementation.md)
- [Accepted architecture decisions](../adr/)
- Ghostty architecture: <https://ghostty.org/docs/about>
- Ghostty shell integration: <https://ghostty.org/docs/features/shell-integration>
- Minimal libghostty consumer: <https://github.com/ghostty-org/ghostling>
- Codex plugin packaging: <https://learn.chatgpt.com/docs/build-plugins>
- Official MCP SDK tiers: <https://modelcontextprotocol.io/docs/sdk>
- Official MCP Swift SDK: <https://github.com/modelcontextprotocol/swift-sdk>
