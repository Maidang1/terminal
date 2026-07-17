# Terminal Context

Terminal Context is the domain through which a terminal exposes live,
user-authorized state to local software agents while remaining independently
useful as a terminal.

## Language

**App Instance**:
A single running copy of the macOS application and the boundary within which
terminal topology can be discovered.
_Avoid_: Global terminal, machine-wide terminal

**Surface**:
A window, tab, or pane that occupies one node in an App Instance's terminal
hierarchy.
_Avoid_: Terminal session, agent workspace

**Surface Topology**:
The hierarchy of windows, tabs, and panes owned by one App Instance.
_Avoid_: Workspace tree, session tree

**Pane**:
A terminal viewport backed by one live terminal session. Only panes own command
blocks and readable terminal content.
_Avoid_: Window, panel, console

**Origin Pane**:
The pane from which an Agent Session was started.
_Avoid_: Active pane, current window

**Command Block**:
A shell-integration-delimited command and its associated output, working
directory, timing, state, and exit status.
_Avoid_: Transcript, log entry

**Live Context**:
Terminal state derived from currently open panes and their current scrollback;
it is not a durable recording.
_Avoid_: History database, agent memory

**Context Snapshot**:
A bounded, immutable view of Live Context returned at a particular Revision.
_Avoid_: Stream, terminal dump

**Revision**:
A monotonically increasing marker for changes to an App Instance's observable
terminal state.
_Avoid_: Version, timestamp

**Agent Session**:
One authorized connection from an agent adapter to an App Instance.
_Avoid_: Agent process, chat, task

**Share Grant**:
Temporary permission for one Agent Session to read one pane's command content.
_Avoid_: Global permission, trusted pane

**Private Context**:
A pane state that exposes only an opaque private placeholder and cannot receive
a Share Grant.
_Avoid_: Incognito mode, redaction

**Attachment**:
An immutable, short-lived text selection or visible-screen snapshot that the
user explicitly shares with one Agent Session.
_Avoid_: Clipboard, paste, prompt

**Reveal Request**:
An agent request to identify a pane for user navigation without changing
keyboard focus.
_Avoid_: Focus command, activate pane

**Surface Request**:
An agent request for the user to create a tab or split by cloning an existing
pane's working directory.
_Avoid_: Run command, spawn task
