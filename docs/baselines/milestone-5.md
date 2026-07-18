# Milestone 5: Release And Dogfood Gate

Status: In progress. V1 release acceptance is not complete.

Started: 2026-07-18 (Asia/Shanghai)

## Scope

This gate verifies the completed local-only implementation as a daily terminal.
Apple Development identities, Team ID validation, notarization, and signed
distribution remain out of scope. Local artifacts use ad-hoc signing. Remote
shell support is not part of V1.

## Automated Verification

The final run must record all of the following before this gate can close:

- the full upstream Zig and native macOS suites;
- Terminal Context domain, protocol, broker security, adapter, plugin lifecycle,
  UI action, cancellation, failure-isolation, and performance suites;
- a clean-user Codex install, health, use, disable, upgrade, and uninstall pass;
- strict ad-hoc signature verification of the App, XPC service, and helpers.

Do not replace a missing result with an earlier milestone result. The following
post-review checks are complete on 2026-07-18; the remaining rows must pass
before this gate can close.

| Check | Result | Evidence |
| --- | --- | --- |
| Full Zig suite | Passed | `PATH=/tmp/zig-0.15.2:$PATH zig build test -Dtest-filter=""`: 2,576 passed, 7 skipped, exit 0 |
| libghostty library build | Passed | `PATH=/tmp/zig-0.15.2:$PATH zig build lib-vt`: exit 0 |
| Direct semantic hot path | Passed | ReleaseFast p95 samples: Context disabled 4 ns, enabled 7 ns, added 3 ns; below the 1 ms budget |
| MCP adapter | Passed | `swift test` in `macos/TerminalContextMCPAdapter`: 14 passed, 0 failed |
| Plugin contract and isolated lifecycle | Passed | Contract validator plus Python unittest discovery: 10 passed, 0 failed |
| Real Codex clean lifecycle | Passed | `smoke_clean_codex.sh` against the final Debug App and `/opt/homebrew/bin/codex` 0.144.5; marketplace, plugin, MCP, removal, and temporary-state cleanup passed |
| Full native macOS suite | Passed | 460 total, 457 passed, 3 skipped, 0 failed; `/tmp/terminal-m5-evidence/full-native-debug.xcresult` |
| Full ReleaseLocal native macOS suite | Passed | ReleaseFast libghostty loaded successfully; 460 total, 457 passed, 3 skipped, 0 failed; `/tmp/terminal-m5-evidence/full-native-release-local.xcresult` |
| Runtime-stop race regression | Passed | Transport default-parallel and serial suites each passed 12/12; the cancel-before-handler Core regression passed 1/1 |
| Local artifact signatures | Passed | `codesign --verify --strict --deep` passed for the final ReleaseLocal App, UI runner, bundled XPC service, MCP adapter, and protocol-client helper using local ad-hoc signatures |
| Process failure isolation | Passed | The ReleaseLocal/ReleaseFast opt-in suite killed the bundled XPC broker and MCP adapter independently while a live shell remained responsive: 2 passed, 0 skipped, 0 failed; `/tmp/terminal-m5-evidence/process-isolation.xcresult` |
| arm64 ReleaseLocal test preflight | Passed | `build-for-testing` completed with ReleaseFast GhosttyKit for the App, native tests, UI/performance runner, XPC service, and helpers; `/tmp/terminal-m5-release-local-derived/Build/Products/Ghostty_Ghostty_macosx26.2-arm64.xctestrun` |
| Full UI and ReleaseLocal performance | Blocked | The Mac login session is locked; automation cannot inspect or operate the real windows until it is unlocked |

The process-level checks intentionally stay disabled in normal runs because the
XPC broker is shared by the test host. Run them alone with a temporary marker,
then remove the marker before returning to the normal suite:

```sh
touch /tmp/ghostty-terminal-context-failure-isolation.enabled
xcodebuild test-without-building \
  -xctestrun /tmp/terminal-m5-release-local-derived/Build/Products/\
Ghostty_Ghostty_macosx26.2-arm64.xctestrun \
  -destination 'platform=macOS,arch=arm64' \
  -only-testing:GhosttyTests/TerminalContextProcessIsolationTests \
  -parallel-testing-enabled NO
unlink /tmp/ghostty-terminal-context-failure-isolation.enabled
```

The performance artifact uses a ReleaseFast GhosttyKit inside the repository's
optimized `ReleaseLocal` App. `ReleaseLocal` is required for local ad-hoc signing:
its entitlement disables library validation so the hardened App can load its
ad-hoc Sparkle framework without an Apple Team ID. The local benchmark artifact
is intentionally arm64-only. Tests also need a testable App module even though
normal local release artifacts do not:

```sh
PATH=/tmp/zig-0.15.2:$PATH zig build \
  -Doptimize=ReleaseFast -Demit-macos-app=false
xcodebuild build-for-testing -project macos/Ghostty.xcodeproj -scheme Ghostty \
  -configuration ReleaseLocal -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath /tmp/terminal-m5-release-local-derived ARCHS=arm64 \
  ONLY_ACTIVE_ARCH=YES ENABLE_TESTABILITY=YES \
  CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO
```

The prepared non-UI ReleaseLocal suite can run while the login session is
locked:

```sh
xcodebuild test-without-building \
  -xctestrun /tmp/terminal-m5-release-local-derived/Build/Products/\
Ghostty_Ghostty_macosx26.2-arm64.xctestrun \
  -destination 'platform=macOS,arch=arm64' \
  -only-testing:GhosttyTests -parallel-testing-enabled NO
```

After the login session is unlocked, execute the prepared real-window suite
without rebuilding:

```sh
xcodebuild test-without-building \
  -xctestrun /tmp/terminal-m5-release-local-derived/Build/Products/\
Ghostty_Ghostty_macosx26.2-arm64.xctestrun \
  -destination 'platform=macOS,arch=arm64' -only-testing:GhosttyUITests
```

The upstream `test-lib-vt` step is not used as a downstream regression signal:
it has the same 33-of-34 compile-error result on a pristine `v1.3.1` worktree,
including the upstream extern-union error, while `zig build lib-vt` succeeds on
both the pristine baseline and this fork.

## Stable Upgrade Rehearsal

On 2026-07-18, `upstream` was queried directly for version tags. The highest
stable tag was still `v1.3.1`, which is the imported baseline of this fork. There
is no newer stable tag to rehearse yet, so this deliverable remains blocked on a
new upstream stable release rather than being treated as passed.

When a newer stable tag exists, perform the rehearsal in a disposable worktree
so the daily development tree and its uncommitted changes are not modified:

```sh
git fetch upstream --tags
git tag --list 'v[0-9]*' --sort=-version:refname
git worktree add /tmp/terminal-upgrade-rehearsal -b \
  codex/upgrade-rehearsal-vX.Y.Z HEAD
git -C /tmp/terminal-upgrade-rehearsal merge --no-commit --no-ff vX.Y.Z
```

Resolve and document conflicts only in the disposable worktree, then rerun the
complete automated verification and performance comparison. Remove the
worktree after preserving the evidence. The release gate cannot close merely
because the merge is conflict-free.

## Clean User Configuration

Use temporary `HOME`, `CODEX_HOME`, and defaults suites for automated lifecycle
tests. A passing check must prove that install and uninstall leave the temporary
configuration clean and do not read or mutate the developer's real Codex state.
The real Codex CLI smoke remains local-only and must use isolated temporary
state.

## Ten-Working-Day Dogfood Log

Use the built App as the default terminal for ten consecutive working days.
Record `none` explicitly when a category has no incident. A day only counts
after normal development use across windows, tabs, and splits; an automated
test run does not count as dogfooding.

| Day | Date | Build | Normal development use | Crash | Input interruption | Process loss | Permission confusion | Performance regression | False semantic state | Notes |
| ---: | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 1 |  |  | pending |  |  |  |  |  |  |  |
| 2 |  |  | pending |  |  |  |  |  |  |  |
| 3 |  |  | pending |  |  |  |  |  |  |  |
| 4 |  |  | pending |  |  |  |  |  |  |  |
| 5 |  |  | pending |  |  |  |  |  |  |  |
| 6 |  |  | pending |  |  |  |  |  |  |  |
| 7 |  |  | pending |  |  |  |  |  |  |  |
| 8 |  |  | pending |  |  |  |  |  |  |  |
| 9 |  |  | pending |  |  |  |  |  |  |  |
| 10 |  |  | pending |  |  |  |  |  |  |  |

Any Context-caused crash, input interruption, or process loss resets the
consecutive-day acceptance window after the defect is fixed. Other incidents
must be triaged and either fixed or recorded as an accepted limitation before
release.

## Current Blockers

- No upstream stable tag newer than `v1.3.1` is available for the required
  upgrade rehearsal.
- Ten consecutive working days of default-terminal use have not elapsed.
- Final post-review real-window UI and Release performance evidence has not yet
  been recorded.
- The Mac login session must be unlocked before final real-window UI and
  performance checks can run.
