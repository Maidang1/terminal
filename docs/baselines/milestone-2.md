# Milestone 2 Local Context Broker Evidence

Date: 2026-07-18

Milestone 2 is complete for local-only development. The App and bundled XPC
broker build and run with ad-hoc signing; no Apple developer identity is used.
This evidence covers the agent-neutral local broker boundary, not the Codex MCP
read path or distribution trust.

## Architecture Boundary

- The App remains the sole owner of PTYs, input, rendering, terminal state, and
  user-facing prompts. It publishes only bounded immutable values over a typed
  XPC interface.
- The bundled XPC service owns the private Unix socket, external JSON framing,
  protocol negotiation, peer validation, authorization, Share Grants, quotas,
  and metadata-only audit records. External JSON is never forwarded to the App.
- The local protocol client is independent of MCP. The Swift MCP adapter and
  Codex integration remain Milestone 3 work.
- Each enabled App instance publishes one socket in a per-run directory. Tests
  verify directory mode `0700`, socket mode `0600`, unique paths, bounded active
  connections, and removal of both socket and directory on stop.
- Context remains live and ephemeral. The broker does not add a transcript,
  search index, embedding store, or agent memory. Pane content still requires a
  temporary connection-owned Share Grant, and Private Context is unshareable.

This implements the process and privacy boundaries accepted in
[ADR 0003](../adr/0003-isolate-context-access-across-three-processes.md) and
[ADR 0004](../adr/0004-keep-context-live-and-capability-scoped.md).

## Local Ad-Hoc Build

The local application can be built and opened without a development team or
certificate:

```sh
xcodebuild build \
  -project macos/Ghostty.xcodeproj \
  -scheme Ghostty \
  -destination 'platform=macOS' \
  -derivedDataPath /tmp/terminal-m2-derived \
  SYMROOT=/tmp/terminal-m2-products \
  OBJROOT=/tmp/terminal-m2-obj \
  CODE_SIGN_IDENTITY=- \
  CODE_SIGNING_REQUIRED=YES
open /tmp/terminal-m2-products/Debug/Ghostty.app
```

Xcode reports `Sign to Run Locally` and disables hardened runtime for this
ad-hoc build. This is intentional for local development and is not a
distribution-grade signature.

Focused tests use the same signing settings. For example, the resource and
authority lifecycle run was reproduced with:

```sh
xcodebuild test \
  -project macos/Ghostty.xcodeproj \
  -scheme Ghostty \
  -destination 'platform=macOS' \
  -derivedDataPath /tmp/terminal-m2-derived \
  SYMROOT=/tmp/terminal-m2-products \
  OBJROOT=/tmp/terminal-m2-obj \
  -only-testing:'GhosttyTests/TerminalContextBrokerTests' \
  -only-testing:'GhosttyTests/TerminalContextUnixSocketTests' \
  CODE_SIGN_IDENTITY=- \
  CODE_SIGNING_REQUIRED=YES
```

## Targeted Test Evidence

All fixed result bundles below report `Passed`, with zero failures and zero
skips. They can be inspected without rerunning tests:

```sh
xcrun xcresulttool get test-results summary \
  --path macos/build/TestResults/Milestone2ResourceLifecycle.xcresult
xcrun xcresulttool get test-results tests \
  --path macos/build/TestResults/Milestone2ResourceLifecycle.xcresult
```

| Fixed result bundle | Passed | Verified scope |
| --- | ---: | --- |
| `Milestone2Peer.xcresult` | 10 | Socket peer facts, UID, exact adapter path, current-build identity, App instance, shell ancestry, PID birth identity |
| `Milestone2Protocol.xcresult` | 13 | Versioned request/response shape, bounds, decoding, and failure responses for the recorded M2 protocol |
| `Milestone2Core.xcresult` | 29 | Typed XPC boundary, broker authorization/content policy, transport deadlines, framing, overload, and fail-closed limits |
| `Milestone2Lifecycle.xcresult` | 13 | Broker configure/start/refresh/disable ordering, stale callbacks, XPC interruption/invalidation, bounded retry, and resolution isolation |
| `Milestone2ResourceLifecycle.xcresult` | 14 | Connection authority, Share Grant lifecycle, denial/revocation, rate and state quotas, private socket permissions, overload, and stop cleanup |

The bundles are stored under `macos/build/TestResults/`. The protocol bundle is
the recorded 13-test M2 contract run; later additions to the same source suite
are not part of this completion claim.

## Peer Rejection Matrix

The local peer policy is tied to facts collected from the connected Unix socket,
not to fields supplied by the JSON request.

| Peer case | Expected result | Recorded test |
| --- | --- | --- |
| Current bundled adapter, descended from the claimed pane shell | Accept | `acceptsCurrentBundledAdapterFromClaimedPaneShell` |
| Different effective UID | Reject | `rejectsPeerWithAnotherEffectiveUID` |
| Executable outside the App bundle | Reject | `rejectsNonBundledExecutable` |
| Another executable inside the same bundle | Reject | `rejectsAnotherExecutableInsideBundle` |
| Different running code identity, including a stale local build | Reject | `rejectsDifferentRunningCodeIdentity` |
| Claim for another App instance | Reject | `rejectsClaimForAnotherAppInstance` |
| Process outside the claimed pane shell ancestry | Reject | `rejectsPeerOutsideClaimedPaneShellAncestry` |
| Reused PID with a different process birth identity | Reject | `exitMonitorRejectsReusedProcessIDIdentity` |

`collectsFactsFromConnectedUnixSocket` verifies collection of the connected
peer's kernel facts. `peerPolicyRequiresAuditBoundCurrentAdHocExecutable` and
`signingRequirementUsesExactValidatedCDHash` cover the XPC-side audit-bound PID,
executable URL, and exact current-build CDHash checks. These checks establish
same-user, current-local-build equivalence; they do not establish an Apple Team
ID or notarized distribution identity.

## Authority And Quota Cleanup

- A capability belongs to one live connection. Disconnect removes the broker
  snapshot, revokes authority before the App receives the session-ended callback,
  rejects later use, and ends the session exactly once.
- Authorization rejection and Private Context revocation clear the session before
  notification. A later disconnect cannot produce a second end event.
- Revoking an inactive session removes pending Share Requests. Entering Private
  Context removes grants and pending requests; closing a shared pane drops its
  grant, while closing or privatizing the origin revokes the whole session.
- Share prompts coalesce per pane/session. Denial is remembered for that session,
  so retrying cannot recreate prompt state.
- Session count, pending Share Request count, request rate, audit records,
  origin-command IDs, frame sizes, payload sizes, and listener connections have
  hard bounds. Overload and rate-limit paths fail closed without adding state.
- Listener slots are reclaimable. Unix socket overload closes the excess client
  without invoking the handler, and stop closes all clients, sets the active
  count to zero, and removes the private runtime directory.

The cleanup assertions are recorded in `Milestone2Core.xcresult`,
`Milestone2ResourceLifecycle.xcresult`, and the reclaimable listener test in
`Milestone2Core.xcresult`.

## Failure Isolation

The XPC broker is not the shell's parent and owns no PTY, input, render state, or
terminal window. Coordinator tests verify that disable, XPC interruption, and
XPC invalidation first unpublish the socket, then stop and invalidate the broker
client. Stale configure callbacks cannot restart it. A failed prompt resolution
is contained to that request and leaves an otherwise running broker active.

This is structural and coordinator-level evidence that broker failure stays
outside terminal ownership. A manual forced-kill smoke test while a real
foreground process is running has not yet been preserved as an `xcresult`; that
end-to-end check remains part of the final dogfood/failure gate.

## Known Limitations And Non-Claims

- Apple Development identity, Team ID validation, hardened distribution signing,
  notarization, and public distribution are intentionally skipped. Local ad-hoc
  hashes change when the relevant executable is rebuilt.
- Remote shells are unsupported. The peer policy requires a local process tree
  and an exact local pane-shell birth identity.
- This baseline does not claim the Codex CLI MCP read path, MCP delivery of
  `wait_for_change`, attachment delivery, or safe action workflows as complete.
  Those remain later-milestone work, regardless of partial code or tests present
  in the worktree.
- The M2 test client proves the agent-neutral protocol only; it is not evidence
  of a completed Codex workflow, plugin lifecycle, or external distribution.
