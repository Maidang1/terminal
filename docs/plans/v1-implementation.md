# V1 Implementation Plan

Status: Milestones 0 through 4 complete for local-only development; Milestone 5
automated release verification complete, with the stable-upgrade rehearsal and
ten-working-day dogfood gate pending. V1 release is not complete.

Scope update (2026-07-18): persistent Apple Development identities, Team ID
validation, notarization, and signed distribution are skipped by explicit user
decision. Local builds continue to use ad-hoc signing. Security checks that do
not require a developer identity remain required: peer UID, process ancestry,
bundle-contained executable path, current-build code hash, connection-bound
capabilities, authorization, Private Context, and bounded resource policies.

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
- Record the local ad-hoc signing decision and identity-dependent exclusions.

Exit evidence:

- A reproducible local build and test run.
- A baseline performance report.
- No Agent or Context changes in terminal behavior.

Current evidence (updated 2026-07-18): the upstream import, GhosttyKit and
ReleaseLocal builds, App launch, shared Zig tests, native macOS tests, and all
four performance measurements are verified with Xcode 26.2. Ad-hoc signing is
accepted for all local-only development. Persistent developer identity and
signed distribution work are excluded from this plan. See
[Milestone 0 Baseline](../baselines/milestone-0.md).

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

Completed evidence (2026-07-18): the App owns an on-demand, main-actor
`TerminalContextStore` that adapts existing AppKit window/tab state and Ghostty
split trees into immutable protocol-shaped snapshots. The pure topology model
assigns typed process-lifetime UUIDs, preserves IDs across reordering, prunes
closed identities, and prevents stale ID revival. Eight domain tests cover
those invariants and JSON shape.

The App also adapts libghostty's existing OSC 133 semantic actions into a
bounded per-pane Command Timeline before notification preference filtering.
Completed blocks are immutable, running content revisions are monotonic, closed
pane histories are discarded, and unavailable command/cwd fields remain null
rather than being inferred from prompt or output text. A bounded bidirectional
semantic-ID index maps exact completion events without allowing a stale event
to close another running command.

Topology and command changes now advance one monotonic App Instance Revision.
A 256-entry journal aggregates change categories with a 100-unique-pane bound,
reports history truncation explicitly, and supports cancellable one-shot
`wait_for_change` calls with a 30-second default and 60-second hard timeout.
The AppKit adapter checks topology only while a wait is pending, so no permanent
subscription or terminal hot-path work is introduced. Eleven domain tests cover
revision monotonicity, aggregation, truncation, bounds, timeout, cancellation,
future revisions, and protocol encoding.

Context enablement now defaults off and persists through macOS application
preferences, independently of Ghostty configuration. While disabled, the Store
does not sample topology, poll for changes, expose command summaries, or record
command-completion events. Private Context is process-local, rejects stale pane
IDs, advances the App Instance Revision, prunes with closed panes, clears retained
command history on entry, and suppresses command accumulation until exit. Seven
new tests cover preference persistence, disabled behavior, Revision changes,
privacy transitions, stale IDs, pruning, reset, and command-history removal. The
full native suite now passes with 221 tests passed, 1 skipped, and 0 failed.

The on-demand Context Inspector now acts as the Milestone 1 in-process client.
It refreshes from immutable snapshots, repeats only bounded one-shot waits while
its window is open, and stops on close. A compact titlebar shield and App menu
item open the Inspector without displacing terminal content. The Inspector owns
the persisted enablement control and per-pane Private Context controls. Two
model tests cover enablement and wait-loop lifetime, and a real macOS UI test
verifies the titlebar indicator, Inspector launch, enablement, Private Context,
and window layout.

Pane metadata now has a dedicated allowlist model and ordered snapshot API for
title, working directory, foreground executable, command state, last exit
status, focus, and sharing state. The App adapter uses existing semantic surface
title/cwd/focus state and the Command Timeline; unavailable foreground executable
data remains null. Existing pane metadata mutations advance the App Instance
Revision under the metadata category. Private panes discard retained metadata,
skip further sampling, and encode only their opaque ID and `sharing: private`.
Five domain tests cover the exact JSON allowlist, Private redaction, unknown
degradation, change detection, and Command Timeline metadata state.

libghostty now exposes generic, agent-neutral semantic-command tracking that is
disabled by default. OSC 133 boundaries create process-lifetime semantic IDs,
running revisions are counter-only on the ingestion path, completed boundaries
are immutable, and active-screen routing prevents alternate-screen boundaries
from mutating the wrong command. Content is formatted only during an authorized
read from live scrollback. Reads return a UTF-8-safe bounded tail, default to
256 KiB at the App layer, reject limits above 1 MiB, and report expiration
instead of retaining a second transcript. Private Context disables and clears
core tracking for the pane. The zsh integration sends a percent-encoded
`cmdline_url` field from `preexec`, including OSC cancellation bytes; neither
command text nor output is reconstructed from prompt text.

Final verification is 221 native tests passed, 1 skipped, and 0 failed, plus the
real Context Inspector UI test and all eight ReleaseFast performance cases. In
paired measurements, Context added 8 ms to mean launch time, increased the
noisy mean input screenshot proxy by 23 ms, reduced idle absolute physical
memory by 197 KB, and reduced the 200,000-line completion time by 0.95%. The
XCTest input proxy cannot resolve a 1 ms hardware-to-photon threshold; the direct
ReleaseFast measurement of the newly introduced terminal hot path was 4 ns
added p95. The exact commands, samples, limitations, and fixed result bundles
are recorded in
[Milestone 1 Context Core](../baselines/milestone-1.md).

## Milestone 2: Local Context Broker

Deliverables:

- Skip persistent development identity and Team ID verification.
- Add the bundled XPC broker and typed App interface.
- Add the per-App-Instance Unix socket and JSON-RPC version handshake.
- Verify peer UID, process ancestry, bundle-contained executable path, and the
  current local build's code hash. This is local-build validation, not a
  distribution-grade identity guarantee.
- Issue connection-bound capabilities after authorization.
- Implement Share Grants, denial suppression, request coalescing, revocation,
  rate limiting, overload behavior, and in-memory metadata audit.
- Add a protocol test client independent of MCP.

Exit evidence:

- Non-bundled, stale-build, cross-instance, and disconnected clients are
  rejected.
- Broker termination does not interrupt a live shell or foreground process.
- Private Context and content boundaries pass security tests.

Completed evidence (2026-07-18): the bundled XPC broker exposes a bounded typed
App interface and a private per-App-instance Unix socket. Kernel-derived peer
facts, exact adapter path, current ad-hoc build identity, App instance, process
ancestry, and shell birth identity are validated before issuing a
connection-owned capability. Focused protocol, peer, broker, transport, XPC,
lifecycle, privacy, overload, and cleanup runs pass with fixed result bundles.
The exact commands, rejection matrix, cleanup behavior, failure-isolation
evidence, and local-only limitations are recorded in
[Milestone 2 Local Context Broker](../baselines/milestone-2.md).

## Milestone 3: Codex Read Path

Deliverables:

- Build the local ad-hoc Swift MCP adapter using a pinned official Swift SDK.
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

Completed evidence (2026-07-18): the pinned Swift MCP adapter exposes exactly
the seven V1 tools, performs strict argument validation, and keeps repository
grouping outside the terminal domain. The bundled Codex plugin has explicit
install, health, upgrade, disable, rollback, and uninstall behavior tied to a
regular executable copy of the current App helper. Bounded one-shot waits cross
the full broker/XPC/App path with cancellation, while selection and visible
screen text can enter an Agent Session only through a direct user Attachment
action and is consumed once. Adapter, plugin, lifecycle, protocol, attachment,
and Inspector suites pass, as does an isolated real Codex CLI 0.144.5
marketplace/plugin/MCP lifecycle smoke. Commands, result bundles, boundaries,
and limitations are recorded in
[Milestone 3 Codex Read Path](../baselines/milestone-3.md).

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

Completed evidence (2026-07-18): exact-key action schemas reject command, path,
cwd, text, environment, and all other unknown fields. The broker owns
authorization, limits, coalescing, denial suppression, global serialization,
deadlines, and typed final results. The App presents one non-modal Inspector
request, reveal invokes highlight only, and confirmed create obtains the live
source directory, forces it into a trusted Ghostty surface configuration with a
nil command, and returns the exact created surface ID. Focused action and
protocol runs pass with 81 and 18 tests respectively, and the MCP adapter's 14
tests independently cover tool schemas, routing, and interruptible transport
cancellation. The broker execution grant is the mutation linearization point;
after it is issued, caller timeout remains non-terminal `pending` and cleanup
cannot falsely expire an in-flight App mutation. Commands, race evidence, and
remaining release-gate work are recorded in
[Milestone 4 Safe UI Requests](../baselines/milestone-4.md).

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
- Developer identity, notarization, and signed distribution remain explicitly
  out of scope.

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

## Release-Gate Follow-Ups

The implementation architecture is fixed through Milestone 4. These remaining
items belong to the Milestone 5 release and dogfood gate:

- rehearse the next verified stable Ghostty tag upgrade;
- validate final Inspector copy and interaction under daily use;
- tune protocol values still marked Proposed only from measured dogfood
  evidence, without widening the accepted capability boundary.
