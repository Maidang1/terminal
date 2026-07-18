# Milestone 1 Context Core Evidence

Date: 2026-07-18

Milestone 1 is complete for local development. It uses only in-process App and
libghostty APIs; no XPC service, external adapter, or Codex process is required.
The build remains ad-hoc signed. Persistent developer identity and signed
distribution are excluded from the later local-only milestones by user choice.

## Implemented Boundary

- Canonical App-instance topology uses process-lifetime UUIDs and immutable
  snapshots. Closed IDs are pruned and never revived.
- Command Blocks come only from supported OSC 133 shell-integration semantics.
  Missing command, cwd, process, or state data remains unknown.
- The App keeps a bounded bidirectional semantic-ID index. Exact finish events
  cannot close a different running command, and libghostty routes changes and
  completion only to the active screen's command.
- Generic libghostty semantic-command tracking is disabled by default and keeps
  at most 100 boundary records. It retains live scrollback pins, not output.
- Running output advances a counter. Completion is O(1) on the PTY ingestion
  path; logical-text formatting, bounding, and integrity hashing happen only on
  an authorized content read.
- Content responses default to 256 KiB, reject requests above 1 MiB, preserve
  UTF-8 boundaries, label output untrusted, and return expiration after live
  scrollback is unavailable or a completed boundary has changed.
- zsh `preexec` sends command text through percent-encoded OSC 133
  `cmdline_url`. Tests cover percent, semicolon, BEL, CAN, SUB, ESC, and C1 ST
  escaping. Prompt and output text are never parsed to guess a command.
- Context defaults off. Private Context clears retained pane state and disables
  core semantic tracking until the pane leaves Private Context.
- Revision waits are cancellable one-shot operations with a 30-second default,
  60-second hard limit, 256-entry journal, and 100-unique-pane response bound.

## Verification Commands

The repository requires Zig 0.15.2. On this machine it was placed first on
`PATH` because the installed Homebrew Zig was newer.

```sh
PATH=/tmp/zig-0.15.2:$PATH zig build test -Dtest-filter=SemanticCommands
PATH=/tmp/zig-0.15.2:$PATH zig build test \
  -Dtest-filter='cmdline_url decodes zsh integration escapes'
PATH=/tmp/zig-0.15.2:$PATH zig build test -Doptimize=ReleaseFast \
  -Dtest-filter='SemanticCommands changed hot path stays below input budget'
PATH=/tmp/zig-0.15.2:$PATH zig build -Demit-macos-app=false
PATH=/tmp/zig-0.15.2:$PATH nu macos/build.nu --action test
```

The native macOS run completed with:

```text
221 passed
1 skipped
0 failed
```

Its fixed result bundle is
`macos/build/TestResults/Milestone1Native.xcresult`.

The Context Inspector UI test was built and run independently. Building the UI
target first avoids compiling the unrelated native-test target in the
ReleaseLocal scheme:

```sh
xcodebuild \
  -project macos/Ghostty.xcodeproj \
  -target GhosttyUITests \
  -configuration ReleaseLocal \
  SYMROOT="$PWD/macos/build" \
  ARCHS=arm64 ONLY_ACTIVE_ARCH=YES \
  build
xcodebuild \
  -project macos/Ghostty.xcodeproj \
  -scheme Ghostty \
  -configuration ReleaseLocal \
  SYMROOT="$PWD/macos/build" \
  ARCHS=arm64 ONLY_ACTIVE_ARCH=YES \
  -destination 'platform=macOS,arch=arm64' \
  -only-testing:GhosttyUITests/GhosttyTerminalContextUITests/testInspectorEnablementAndPrivateContext \
  test-without-building
```

It passed with zero failures and verified the in-window status control,
Inspector launch, persisted enablement, Private Context transition, and layout.
Its fixed result bundle is
`macos/build/TestResults/Milestone1UI.xcresult`.

## Release Performance Comparison

The performance run used a ReleaseFast GhosttyKit linked into the ReleaseLocal
App. Each case starts a separate defaults suite and explicitly passes
`TerminalContext.Enabled` as `YES` or `NO`. Both sides otherwise use the same
App, local zsh, terminal dimensions, UI automation, and machine state.

```sh
PATH=/tmp/zig-0.15.2:$PATH zig build \
  -Doptimize=ReleaseFast -Demit-macos-app=false
PATH=/tmp/zig-0.15.2:$PATH nu macos/build.nu \
  --scheme Ghostty --configuration ReleaseLocal --action build
xcodebuild -project macos/Ghostty.xcodeproj -scheme Ghostty \
  -configuration ReleaseLocal SYMROOT="$PWD/macos/build" \
  ARCHS=arm64 ONLY_ACTIVE_ARCH=YES \
  -destination 'platform=macOS,arch=arm64' \
  test-without-building \
  -only-testing:GhosttyUITests/GhosttyBaselinePerformanceTests
```

| Metric | Samples | Context off | Context on | Difference |
| --- | ---: | ---: | ---: | ---: |
| Launch to automation idle, mean | 10 each | 0.847 s | 0.855 s | +0.008 s |
| Launch to automation idle, p95 | 10 each | 0.940 s | 0.924 s | -0.016 s |
| Input injection to captured frame, mean | 10 each | 0.495 s | 0.518 s | +0.023 s |
| Input injection to captured frame, p95 | 10 each | 0.571 s | 0.574 s | +0.003 s |
| Idle absolute physical memory, mean | 5 each | 72.943 MB | 72.746 MB | -0.197 MB |
| 200,000-line output completion, mean | 3 each | 1.368 s | 1.355 s | -0.95% |
| Sustained-output App CPU time, mean | 3 each | 0.543 s | 0.522 s | -3.9% |
| Sustained-output absolute memory, mean | 3 each | 95.323 MB | 93.805 MB | -1.6% |

For ten samples, the nearest-rank p95 is the maximum sample. Mean input proxy
time increased by 23 ms, while its p95 increased by only 3 ms; the discrepancy
shows the noise in XCTest event synthesis, accessibility lookup, and screenshot
capture. Because the measurement includes all three operations, it cannot
resolve or prove a 1 ms hardware-to-photon threshold. It remains useful as a
paired full-App smoke test, but its p95 must not be treated as the hot-path gate.

The implementation adds only a disabled-state branch when Context is off;
while enabled, terminal changes update a counter and perform no IPC, disk
access, protocol parsing, content formatting, or copying. The focused
ReleaseFast test directly measures that newly introduced path. It measured 4 ns
p95 with Context off and 8 ns p95 with a running command, for 4 ns of added p95
time across 100 batches of 10,000 calls. This is the gate-relevant incremental
cost; the full-App proxy remains within the accepted budget but is not an
end-to-end latency instrument.

All eight performance cases are preserved in
`macos/build/TestResults/Milestone1Performance.xcresult`.

## Later-Milestone Scope

Later milestones continue with ad-hoc local builds. Apple Development identity,
Team ID validation, notarization, and signed distribution are skipped. Local
peer UID, ancestry, bundle path, current-build code hash, capability, privacy,
and resource-bound checks remain required.
