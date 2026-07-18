# Milestone 0: Ghostty v1.3.1 Baseline

Status: Complete for local development. Repository bootstrap, release build,
launch, upstream tests, performance baselines, and the local signing decision
are verified.

Captured: 2026-07-17 (Asia/Shanghai)
Updated: 2026-07-18 (Asia/Shanghai)

## Fork Base

| Item | Value |
| --- | --- |
| Upstream | `https://github.com/ghostty-org/ghostty.git` |
| Stable tag | `v1.3.1` |
| Upstream commit | `332b2aefc6e72d363aa93ab6ecfc86eeeeb5ed28` |
| Local import commit | `01049c932d6b0bf43a93d4c370a4831524732818` |
| Verification date | 2026-07-17 |

The `upstream` remote is configured. The stable tag was verified against the
upstream tag refs before import. At import time, the fork differed from the tag
only in design documents and local agent-development files; no files under
`src/` or `macos/` had product changes. Agent and Context behavior therefore
remain absent from this baseline.

An `origin` remote is intentionally not configured yet because the destination
repository has not been selected. This does not affect local baseline work, but
must be completed before the fork is published.

## Required Toolchain

Ghostty v1.3.1 pins Zig in `build.zig.zon`, and its macOS CI selects Xcode 26.2.
The local baseline should use the same major Apple SDK generation as CI.

| Tool | Required baseline | Observed locally | Result |
| --- | --- | --- | --- |
| Host | Apple silicon macOS | macOS 26.5.1, arm64 | Ready |
| Zig | 0.15.2 | 0.15.2 | Ready |
| Nushell | Able to run `macos/build.nu` | 0.114.1 | Ready |
| Xcode | 26.2 | 26.2 (17C52) | Ready |
| macOS SDK | 26.x | 26.2 | Ready |
| iOS SDK | 26.x | 26.2 | Ready |
| Code signing | Local runnable signature | Ad-hoc signature verified | Ready |

The upstream project uses ad-hoc signing (`CODE_SIGN_IDENTITY = "-"`) for local
Ghostty configurations. The resulting App launches normally and its deep,
strict signature verification passes. A persistent Apple Development identity
is therefore not required for the local terminal or the in-process Context Core.

The Xcode account was reauthenticated on 2026-07-18. Its remote Apple
Development certificates were not present in this Mac's keychain, and no
existing certificate was revoked. The later explicit local-only scope decision
removed the persistent-signing gate instead of requiring certificate changes.
Milestone 2 therefore uses current-build ad-hoc code hashes and local process
validation rather than a Team ID trust anchor.

## Reproduction Commands

Use Zig 0.15.2 explicitly if another Zig version is first on `PATH`.

```sh
git fetch upstream --tags
git rev-parse 'v1.3.1^{commit}'

zig build \
  -Doptimize=ReleaseFast \
  -Demit-macos-app=false

nu macos/build.nu \
  --scheme Ghostty \
  --configuration ReleaseLocal \
  --action build

zig build test
nu macos/build.nu --scheme Ghostty --configuration Debug --action test
```

For a faster development check, use a targeted Zig test:

```sh
zig build test -Dtest-filter='<test name>'
```

The expected local release artifact is
`macos/build/ReleaseLocal/Ghostty.app`.

The manual performance cases live in
`macos/GhosttyUITests/GhosttyBaselinePerformanceTests.swift`. Build the UI test
bundle once, then run the explicitly selected cases without rebuilding the
release scheme:

```sh
xcodebuild -quiet \
  -project macos/Ghostty.xcodeproj \
  -target GhosttyUITests \
  -configuration ReleaseLocal \
  SYMROOT="$PWD/macos/build" \
  build

IDE_DISABLED_OS_ACTIVITY_DT_MODE=1 xcodebuild \
  -project macos/Ghostty.xcodeproj \
  -scheme Ghostty \
  -configuration ReleaseLocal \
  SYMROOT="$PWD/macos/build" \
  -skip-testing:GhosttyTests \
  -only-testing:GhosttyUITests/GhosttyBaselinePerformanceTests \
  test-without-building
```

The two-step invocation avoids compiling the debug-only `@testable` unit-test
bundle in `ReleaseLocal`. The benchmark target remains opt-in and does not add
these measurements to the normal test run.

## Observed Results

### Zig And GhosttyKit

The release GhosttyKit build and the complete Zig test graph both exited with
status 0 using Zig 0.15.2:

```sh
zig build -Doptimize=ReleaseFast -Demit-macos-app=false
zig build test -Demit-macos-app=false
```

The generated `macos/GhosttyKit.xcframework` contains macOS arm64 and x86_64,
iOS arm64, and iOS Simulator arm64 slices.

### Native macOS App

The repository-prescribed `ReleaseLocal` build succeeded. The resulting
`macos/build/ReleaseLocal/Ghostty.app` is a 65 MB universal arm64 and x86_64
application. It launched as a native macOS process, and
`codesign --verify --deep --strict` accepted its local ad-hoc signature.

The normal native test command also succeeded:

```text
170 tests executed
169 passed
1 skipped
0 failed
```

The result bundle is
`~/Library/Developer/Xcode/DerivedData/Ghostty-bfpbbvvuuzijpogaxcfwgubqfyes/Logs/Test/Test-Ghostty-2026.07.17_22-38-32-+0800.xcresult`.

### Performance

Measurements used the locally built v1.3.1 `ReleaseLocal` artifact on a
MacBook Pro (MacBookPro18,1), Apple M1 Pro with 10 CPU cores and 16 GB memory.

| Metric | Samples | Mean | Median | Maximum |
| --- | ---: | ---: | ---: | ---: |
| Launch to responsive automation idle | 10 | 0.595 s | 0.593 s | 0.634 s |
| Input injection to captured rendered frame | 10 | 0.342 s | 0.333 s | 0.455 s |
| Idle absolute physical memory | 5 | 72.336 MB | 72.336 MB | 72.336 MB |
| 13 MB sustained output completion | 3 | 3.773 s | 3.756 s | 3.846 s |

The launch number measures `XCUIApplication.launch()` from a terminated process
until XCTest reports the App automation-idle. The input number measures XCTest
text injection through completion of a changed terminal screenshot. Both are
conservative UI-test proxies that include automation overhead; the input value
is not a hardware-to-photon latency claim.

The sustained workload writes 200,000 65-byte lines and waits until a trailing
marker is visible through the terminal accessibility surface. The mean derived
end-to-marker rate is 3.446 MB/s (53,008 lines/s). During this workload, the
mean hitch ratio was 3.424 ms/s, mean total hitch duration was 0.014 s, mean App
CPU time was 0.936 s, and mean absolute physical memory was 93.510 MB. The
completion time includes XCTest command injection and accessibility polling, so
it is a reproducible end-to-end baseline rather than raw PTY throughput.

All four cases passed together in 63.285 seconds. The result bundle is
`~/Library/Developer/Xcode/DerivedData/Ghostty-bfpbbvvuuzijpogaxcfwgubqfyes/Logs/Test/Test-Ghostty-2026.07.17_22-59-23-+0800.xcresult`.

## Local Signing Decision

The deferred Apple Development identity gate was removed by explicit user
decision on 2026-07-18. Local development, tests, and dogfooding use ad-hoc
signing only. `ReleaseLocal` keeps hardened runtime enabled and uses
`GhosttyReleaseLocal.entitlements`, including the local library-validation
exception required to load the bundled ad-hoc Sparkle framework.

Team ID validation, persistent developer certificates, notarization, and signed
distribution are out of scope. The broker still enforces the local security
checks that do not require a developer identity: peer UID, process ancestry,
bundle-contained executable path, current-build code hash, App instance, and
connection-bound authorization.

## Stable Upgrade Flow

For each later stable Ghostty release:

```sh
git fetch upstream --tags
git tag --list 'v[0-9]*' --sort=-version:refname
git switch -c upgrade/ghostty-vX.Y.Z
git merge --no-ff vX.Y.Z
```

Review the upstream release notes and the production-source diff before the
merge. After resolving conflicts, rerun the exact build, test, launch, and
performance procedure from this document. Compare Context-off results to the
previous accepted baseline before merging the upgrade branch.
