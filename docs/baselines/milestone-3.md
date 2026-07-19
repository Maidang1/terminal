# Milestone 3 Codex Read Path Evidence

Date: 2026-07-18

Milestone 3 is complete for local-only development. The bundled Swift MCP
adapter, Codex plugin lifecycle, one-shot change wait, and explicit attachment
delivery are implemented and covered by focused tests. This is not a V1 release
claim: the Milestone 5 clean-install, upgrade rehearsal, full-suite, and ten-day
dogfood gates remain pending.

## Architecture Boundary

- The adapter uses the official Swift MCP SDK pinned to `0.12.1` and exposes
  exactly the seven V1 tools. It has no generic JSON-RPC passthrough.
- The adapter performs only MCP framing, strict argument validation, and
  repository grouping. It does not own terminal state, authorization, Share
  Grants, Attachments, or action policy.
- `TERMINAL_CONTEXT_SOCKET` and `TERMINAL_PANE_ID` are inherited only by a
  process launched from an enabled local pane. They are not written to plugin
  configuration. An adapter started outside this terminal returns a stable
  unavailable error.
- `wait_for_change` remains a bounded one-shot request. The App caps the timeout
  at 60 seconds, the response at 64 KiB, and the change summary at 100 unique
  pane IDs. Disconnect, session end, and explicit cancellation cancel the
  corresponding App-side task; there is no permanent subscription.
- Selection and visible-screen Attachments can be created only by a direct user
  action in the Inspector. The App reads the current live, non-private pane and
  passes bounded UTF-8 text over typed XPC; the service assigns the ID and
  timestamp. Attachments are scoped to one Agent Session, consumed once, and
  purged on privacy transition or session end. Each item is capped at 256 KiB,
  each session at 16 pending items, and an encoded consume response at 896 KiB.
  No MCP method can pull screen contents on demand.
- The plugin source never contains a compiled adapter. Install and upgrade create
  a regular executable launcher that `exec`s the current App-bundled adapter;
  the flow validates it in controlled staging and publishes atomically. Health
  rejects missing, changed, or symlinked launcher entries. Disable and uninstall
  remove only integration-owned registration and files.

These boundaries preserve the terminal-first process split from
[ADR 0003](../adr/0003-isolate-context-access-across-three-processes.md), the
ephemeral content policy from
[ADR 0004](../adr/0004-keep-context-live-and-capability-scoped.md), and the
command-injection prohibition from
[ADR 0005](../adr/0005-prevent-agent-command-and-input-injection.md).

## Reproducible Local Verification

Build the App, bundled adapter, plugin resources, and XPC service without an
Apple developer identity:

```sh
xcodebuild build \
  -project macos/Ghostty.xcodeproj \
  -scheme Ghostty \
  -configuration Debug \
  -destination 'platform=macOS' \
  -derivedDataPath /tmp/terminal-m3-derived \
  CODE_SIGN_IDENTITY=- \
  CODE_SIGNING_REQUIRED=NO

codesign --verify --deep --strict --verbose=2 \
  /tmp/terminal-m3-derived/Build/Products/Debug/Ghostty.app
```

Run the adapter and plugin contract suites offline:

```sh
(cd macos/TerminalContextMCPAdapter && swift test)
(cd integrations/codex/terminal-context && \
  python3 scripts/validate_plugin_contract.py && \
  python3 -m unittest discover -s scripts -p 'test_*.py')
```

Run the focused App suites:

```sh
xcodebuild test \
  -project macos/Ghostty.xcodeproj \
  -scheme Ghostty \
  -configuration Debug \
  -destination 'platform=macOS' \
  -derivedDataPath /tmp/terminal-m3-derived \
  -only-testing:'GhosttyTests/TerminalContextCodexIntegrationTests' \
  -only-testing:'GhosttyTests/TerminalContextAttachmentTests' \
  -only-testing:'GhosttyTests/TerminalContextAttachmentCoordinatorTests' \
  -only-testing:'GhosttyTests/TerminalContextInspectorTests' \
  CODE_SIGN_IDENTITY=- \
  CODE_SIGNING_REQUIRED=NO
```

Run the real Codex lifecycle smoke against the resulting App. It uses an
isolated `HOME`, `CODEX_HOME`, and XDG directories, requires no credentials or
network source, and removes the temporary state on exit:

```sh
integrations/codex/terminal-context/scripts/smoke_clean_codex.sh \
  /tmp/terminal-m3-derived/Build/Products/Debug/Ghostty.app \
  /opt/homebrew/bin/codex
```

## Recorded Test Evidence

The following runs passed on 2026-07-18:

| Evidence | Passed | Scope |
| --- | ---: | --- |
| `swift test` in `macos/TerminalContextMCPAdapter` | 11 | Seven-tool catalog, strict router arguments, repository grouping, broker negotiation, unavailable behavior, and full action confirmation timeout |
| Plugin Python contract suite | 10 | Source and installed package shape, clean smoke isolation, adapter-copy integrity, and symlink/tamper rejection |
| `/tmp/terminal-xpc-coordinator-derived/Logs/Test/Test-Ghostty-2026.07.18_06-10-08-+0800.xcresult` | 18 | Install, health, upgrade, disable, uninstall, rollback, ownership, executable resolution, and adapter integrity |
| `/tmp/terminal-m3-attachments-derived/Logs/Test/Test-Ghostty-2026.07.18_06-16-48-+0800.xcresult` | 16 | Attachment bounds, privacy, session isolation, consume-once semantics, direct-user coordinator, and Inspector session state |
| `/tmp/terminal-xpc-coordinator-derived/Logs/Test/Test-Ghostty-2026.07.18_06-17-22-+0800.xcresult` | 18 | Versioned JSON shape, all V1 methods, exact action keys, wait timeout bound, framing, and structured failures |

Each listed `xcresult` reports `Passed`, zero failures, and zero skips. Inspect a
bundle with:

```sh
xcrun xcresulttool get test-results summary --path /path/to/result.xcresult
xcrun xcresulttool get test-results tests --path /path/to/result.xcresult
```

The local App at
`/tmp/terminal-m3-attachments-derived/Build/Products/Debug/Ghostty.app` also
passed strict deep code-sign verification. Its adapter was an executable arm64
Mach-O file and its plugin manifest was present in the App resources.

The real `/opt/homebrew/bin/codex` smoke used `codex-cli 0.144.5`. It verified a
clean initial state, local marketplace registration, plugin availability and
installation, MCP stdio discovery, regular executable adapter content equality,
plugin removal, marketplace removal, and an empty final MCP list. The user's
real `~/.codex` was not read or modified.

## Known Limitations And Non-Claims

- Remote shells are unsupported. Discovery, peer ancestry, and Origin Pane
  validation require a local process tree.
- Apple Development identity, Team ID verification, hardened distribution
  signing, notarization, and distribution are intentionally excluded. All
  evidence is for a local ad-hoc build.
- Codex CLI behavior can change after `0.144.5`; rerun the clean lifecycle smoke
  when upgrading Codex.
- This milestone does not claim persistent terminal content, background screen
  capture, a remote broker, or any command execution capability.
- A full clean-user installation/removal pass and the ten-consecutive-working-day
  default-terminal dogfood period remain Milestone 5 work.
