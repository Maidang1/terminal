# Milestone 4 Safe UI Requests Evidence

Date: 2026-07-18

Milestone 4 is complete for local-only development. `reveal_surface` and
`create_surface` now cross the adapter, broker, typed XPC, non-modal Inspector
request UI, and a restricted Ghostty action executor. This completes the V1
implementation milestones, not the V1 release gate; Milestone 5 remains pending.

## Safety Boundary

- The adapter and broker accept exact-key schemas only. `reveal_surface` accepts
  only `pane_id`; `create_surface` accepts only `source_pane_id` and one of
  `tab`, `split_horizontal`, or `split_vertical`. Unknown `command`, `cwd`,
  `path`, `text`, `env`, and other fields fail before presentation.
- The broker owns admission, connection authorization, current-pane and Private
  Context validation, per-session rate limits, coalescing, denial suppression,
  request deadlines, global presentation serialization, and final result
  recording. Defaults are at most 8 pending requests, 6 requests per session
  per 60 seconds, and a 30-second request lifetime.
- Typed XPC carries only an Agent Session ID, request ID, ephemeral pane IDs,
  and the placement enum. The broker alone may expire a request before it grants
  execution. After a grant, the App may complete only with `accepted`, `denied`,
  or `failed`; a created pane ID is valid only for an accepted create request.
- Approval first acquires a broker execution grant. Before that linearization
  point, deadline, cancellation, session end, privacy transition, and stale
  panes may expire or fail the request. After the grant, ordinary invalidation
  cannot report a false final result while the mutation is running. If the
  bounded caller wait ends first, the caller receives non-terminal `pending`
  and the App completion records the eventual final result exactly once.
- The Inspector embeds one compact non-modal request at a time. Rendering never
  resolves a request. Approve and deny are explicit user actions, while timeout,
  cancellation, session end, privacy transition, and stale panes fail closed
  and complete at most once.
- Reveal calls only the existing pane highlight operation. It has no focus API
  and does not send a key, text, paste, or mouse event.
- Create obtains the live source surface's current working directory only after
  approval. An unavailable or empty directory fails without creating anything.
  The executor builds a trusted `Ghostty.SurfaceConfiguration`, forces that
  working directory, sets `command = nil`, and invokes the normal tab or split
  creation API. It returns the exact new surface ID directly; it never infers a
  result by observing unrelated panes.
- No action route can close a surface, terminate a process, change configuration,
  choose an arbitrary directory, or execute agent-provided input.

## Reproducible Local Verification

Run the complete focused action stack with local ad-hoc signing:

```sh
xcodebuild test \
  -project macos/Ghostty.xcodeproj \
  -scheme Ghostty \
  -configuration Debug \
  -destination 'platform=macOS' \
  -derivedDataPath /tmp/terminal-m4-derived \
  -only-testing:'GhosttyTests/TerminalContextActionTests' \
  -only-testing:'GhosttyTests/TerminalContextActionCoordinatorTests' \
  -only-testing:'GhosttyTests/TerminalContextActionRequestPresenterTests' \
  -only-testing:'GhosttyTests/TerminalContextActionRequestViewTests' \
  -only-testing:'GhosttyTests/TerminalContextGhosttyActionExecutorTests' \
  -only-testing:'GhosttyTests/TerminalContextBrokerCoreTests' \
  -only-testing:'GhosttyTests/TerminalContextInspectorTests' \
  CODE_SIGN_IDENTITY=- \
  CODE_SIGNING_REQUIRED=NO
```

Run the exact external schema contract separately:

```sh
xcodebuild test \
  -project macos/Ghostty.xcodeproj \
  -scheme Ghostty \
  -configuration Debug \
  -destination 'platform=macOS' \
  -derivedDataPath /tmp/terminal-m4-protocol-derived \
  -only-testing:'GhosttyTests/TerminalContextBrokerProtocolTests' \
  CODE_SIGN_IDENTITY=- \
  CODE_SIGNING_REQUIRED=NO

(cd macos/TerminalContextMCPAdapter && swift test)
```

Build and verify the integrated App:

```sh
xcodebuild build \
  -project macos/Ghostty.xcodeproj \
  -scheme Ghostty \
  -configuration Debug \
  -destination 'platform=macOS' \
  -derivedDataPath /tmp/terminal-m4-derived \
  CODE_SIGN_IDENTITY=- \
  CODE_SIGNING_REQUIRED=NO

codesign --verify --deep --strict --verbose=2 \
  /tmp/terminal-m4-derived/Build/Products/Debug/Ghostty.app
```

## Recorded Test Evidence

The following focused runs passed on 2026-07-18:

| Evidence | Passed | Scope |
| --- | ---: | --- |
| `/tmp/terminal-m4-final-derived/Logs/Test/Test-Ghostty-2026.07.18_07-08-20-+0800.xcresult` | 81 | Final action model/coordinator, typed XPC App/provider boundary, broker core, Inspector integration, execution-grant linearization, and cancellation/deadline races |
| `/tmp/terminal-m4-root-derived/Logs/Test/Test-Ghostty-2026.07.18_06-31-04-+0800.xcresult` | 18 | Exact-key request decoding, unknown-field rejection, all V1 methods, framing limits, and stable structured protocol results |
| `swift test` in `macos/TerminalContextMCPAdapter` | 14 | Exact seven-tool catalog, `additionalProperties: false`, router rejection before broker access, action confirmation lifetime, and interruptible socket cancellation with fresh-connection recovery |

Both listed `xcresult` bundles report `Passed`, zero failures, and zero skips.
The 81-test final action run includes these high-risk assertions:

- action presentation is globally serialized across Agent Sessions;
- identical requests coalesce and denied requests are suppressed;
- deadline, disconnect, privacy, cancellation, and execution races publish one
  terminal result;
- the broker execution grant is the mutation linearization point, caller timeout
  after that grant remains `pending`, and an executing request cannot be falsely
  expired by session or deadline cleanup;
- reveal only invokes highlight for an actionable live pane;
- all three create placements force the trusted source working directory, set
  no command, and return the exact created pane ID;
- missing working directory, stale/private pane, controller failure, and an
  unrelated new pane cannot produce a successful create result.

The integrated App under `/tmp/terminal-m4-final-derived/Build/Products/Debug/`
passed strict deep ad-hoc signature verification. The bundled XPC service, MCP
adapter, and protocol-client helper also passed individual strict verification.

## Known Limitations And Non-Claims

- Remote shells are unsupported. Source panes and their working directories
  must be local and live in the current App instance.
- Apple developer identity, Team ID verification, notarization, hardened signed
  distribution, and public distribution remain out of scope.
- These actions deliberately do not automate terminal input. Starting work in a
  newly created surface remains a user or normal shell workflow.
- The focused tests establish the no-focus-mutation API boundary and exact
  executor calls. Extended real-window observation under daily use remains part
  of the Milestone 5 dogfood gate.
- The stable-tag upgrade rehearsal, full upstream and performance suites, clean
  user configuration checks, and ten consecutive working days of dogfooding are
  not complete. V1 release acceptance must not be claimed until Milestone 5 is
  recorded.
