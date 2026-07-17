---
status: accepted
---

# Fork Ghostty and track stable releases

Build from the Ghostty macOS application at stable release tags instead of
creating a new host on the still-evolving standalone libghostty API. This keeps
the daily terminal behavior, native macOS UI, tabs, splits, configuration, and
shell integration proven while the project focuses on additive Terminal Context
capabilities. Agent code remains outside libghostty, and upstream upgrades occur
release by release rather than by continuously tracking main.

## Consequences

The project accepts the ongoing cost of maintaining a small downstream fork and
must enforce module boundaries and upgrade rehearsals to control merge drift.

