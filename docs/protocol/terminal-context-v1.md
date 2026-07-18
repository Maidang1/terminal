# Terminal Context Protocol v1

Status: Draft, local-only profile

This document makes the accepted V1 boundaries concrete. Normative requirements
use MUST, MUST NOT, SHOULD, and MAY. Numeric defaults marked **Proposed** may be
tuned during implementation without changing the accepted security or product
boundaries.

## Boundaries And Transports

```text
Codex CLI
  | MCP over stdio
Local Swift MCP Adapter (ad-hoc signed)
  | JSON-RPC 2.0, JSONL, per-instance Unix domain socket
XPC Context Broker
  | typed NSXPCInterface
Ghostty-based macOS App
```

- The App MUST remain fully functional without the broker or adapter.
- The broker MUST own external request parsing and authorization state.
- The adapter MUST be replaceable without changing terminal domain state.
- The Unix socket MUST be private to one App Instance and MUST NOT listen on
  TCP.
- The App and broker MUST NOT expose mutable terminal objects across XPC.
- Protocol peers MUST negotiate a major protocol version and feature set.
- Peers MUST ignore unknown response fields and reject unknown methods with a
  structured error.

This local-only profile intentionally excludes Apple Development identity,
Team ID verification, notarization, and signed distribution. The broker MUST
still reject peers outside the current App bundle, peers from another UID,
invalid Origin Pane ancestry, and executables whose code hash does not match
the current local build. These checks do not claim distribution-grade identity.

## Discovery And Connection

New panes receive discovery metadata only:

```text
TERMINAL_CONTEXT_SOCKET=<per-instance socket path>
TERMINAL_PANE_ID=<ephemeral pane UUID>
```

No secret or reusable bearer token may be present in the environment. On
connection, the broker:

1. Reads peer process credentials.
2. Verifies that the executable is the adapter inside the current App bundle
   and that its code hash matches the current local build.
3. Validates the claimed Origin Pane against the connecting process ancestry.
4. Presents a non-modal connection request for the new Agent Session.
5. Issues a capability bound to the live connection.

Connect Codex enables discovery and installs the plugin; it does not authorize
future Agent Sessions.

The capability is never serialized to disk or returned as a reusable token. It
expires on disconnect, explicit revocation, adapter exit, broker exit, or App
exit.

## Authorization States

```text
discovered -> connected -> authorized -> active -> revoked
                    |                         |
                    +------> rejected <------+
```

- Discovery provides no content or control authority.
- An authorized Agent Session receives metadata access.
- The Origin Pane automatically grants access to completed Command Blocks that
  predate the active Codex command.
- Every other pane requires a Share Grant before command summaries or content
  are returned.
- Private Context cannot receive a Share Grant.
- A denied Share Grant request cannot be repeated by the same Agent Session.
- Grants are scoped to exactly one Agent Session and one pane.

## Core Data Model

### Surface Topology

```json
{
  "app_instance_id": "uuid",
  "revision": 42,
  "windows": [
    {
      "id": "uuid",
      "tabs": [
        {
          "id": "uuid",
          "panes": [{ "id": "uuid" }]
        }
      ]
    }
  ]
}
```

IDs are unpredictable, valid only for one App lifetime, and MUST NOT be reused.

### Pane Metadata

The metadata allowlist is:

```json
{
  "id": "uuid",
  "title": "tests",
  "cwd": "/local/path",
  "foreground_executable": "cargo",
  "command_state": "idle | running | unknown",
  "last_exit_status": 0,
  "is_focused": false,
  "sharing": "origin | shared | not_shared | private"
}
```

`title`, `cwd`, `foreground_executable`, and `last_exit_status` may be null when
the corresponding semantic source is unavailable. `command_state` MUST be
`unknown` rather than inferred from prompt or output text. Process arguments,
environment variables, PIDs, command text, and output MUST NOT appear in
metadata. Private panes return only their ID, topology position, and
`sharing: private`.

Entering Private Context invalidates retained Command Summaries for that pane.
No Command Blocks are accumulated while the pane remains private, so leaving
Private Context cannot reveal commands completed during the private interval.

### Command Summary

```json
{
  "id": "uuid",
  "pane_id": "uuid",
  "state": "running | completed",
  "command": "cargo test",
  "cwd": "/local/path",
  "started_at": "RFC3339 timestamp",
  "finished_at": "RFC3339 timestamp or null",
  "exit_status": 0,
  "content_revision": 7,
  "output_available": true
}
```

Command Summaries require content authorization. A completed Command Block is
immutable. A running command may advance `content_revision`.
`command` and `cwd` MUST be null when supported shell-integration semantics do
not establish them; implementations MUST NOT infer either field from prompt or
output text.

### Command Content

```json
{
  "command_id": "uuid",
  "content_revision": 7,
  "state": "running | completed",
  "text": "normalized UTF-8 text",
  "truncated_before": false,
  "truncated_after": true,
  "byte_count": 262144,
  "trust": "untrusted_terminal_output"
}
```

Content MUST be normalized logical text rather than ANSI bytes or a renderer
grid. Every response MUST include source identity, truncation, and trust data.

### Attachment

```json
{
  "id": "uuid",
  "source_pane_id": "uuid",
  "kind": "selection | visible_screen",
  "created_at": "RFC3339 timestamp",
  "text": "user-selected UTF-8 text",
  "trust": "untrusted_terminal_output"
}
```

Attachments are immutable, belong to one Agent Session, and are deleted after
consumption or session termination. Only a direct user action may create a
visible-screen Attachment; no MCP tool may pull a screen snapshot on demand.

## MCP Tools

### `list_surfaces`

Returns the current Surface Topology, metadata allowlist, Origin Pane ID, and
Revision. It MUST NOT trigger a content prompt.

### `list_commands`

Input:

```json
{ "pane_id": "uuid", "limit": 20 }
```

Returns newest-first Command Summaries for an authorized pane. **Proposed**:
default limit 20, hard limit 100. An unauthorized call returns
`sharing_required` and creates one coalesced, non-modal request.

### `read_command`

Input:

```json
{
  "pane_id": "uuid",
  "command_id": "uuid",
  "max_bytes": 262144,
  "tail_lines": null
}
```

Returns Command Content. The default maximum is 256 KiB and the hard maximum is
1 MiB. A running command returns a bounded tail snapshot. The active Codex
Command Block in the Origin Pane MUST return `self_observation_denied`.

### `wait_for_change`

Input:

```json
{ "after_revision": 42, "timeout_ms": 30000 }
```

Waits for the App Instance Revision to advance and returns the new Revision plus
a bounded change summary:

```json
{
  "revision": 43,
  "changed": true,
  "timed_out": false,
  "changes": {
    "topology_changed": false,
    "command_pane_ids": ["uuid"],
    "content_pane_ids": [],
    "metadata_pane_ids": [],
    "privacy_pane_ids": [],
    "truncated_before": false,
    "truncated_pane_ids": false
  }
}
```

It MUST NOT create a permanent subscription. The default timeout is 30 seconds
and the hard timeout is 60 seconds. A timeout is a successful response with
`changed: false` and `timed_out: true`. Change summaries include at most 100
unique Pane IDs. `truncated_before` means the requested Revision predates the
retained change journal; `truncated_pane_ids` means additional changed panes
were omitted. Either flag requires the client to refresh relevant snapshots.

### `list_attachments`

Returns and consumes pending Attachments for the current Agent Session. It MUST
NOT return another Agent Session's Attachments.

### `reveal_surface`

Input:

```json
{ "pane_id": "uuid" }
```

Creates a non-modal Reveal Request. It may highlight a target but MUST NOT
change keyboard focus. The response reports `pending`, `accepted`, `denied`,
`expired`, or `failed`. A `pending` response is not a final result: it may mean
the request still awaits approval or that the bounded caller wait ended after
execution was granted while the App is still completing the mutation.

### `create_surface`

Input:

```json
{
  "source_pane_id": "uuid",
  "placement": "tab | split_horizontal | split_vertical"
}
```

Creates a Surface Request. It MUST require confirmation every time, MUST clone
only the source pane's current working directory, and MUST NOT accept a command
or arbitrary path. The response reports `pending`, `accepted`, `denied`,
`expired`, or `failed`. A `pane_id` is present only with `accepted`.

For both action methods, the broker owns expiration and may produce `expired`
only before granting execution. The execution grant is the linearization point:
after it is issued, deadline, disconnect, session cleanup, and privacy cleanup
MUST NOT claim that the mutation did not happen. The App may then complete only
with `accepted`, `denied`, or `failed`, and the broker MUST record at most one
final result. A caller that reaches its bounded wait first receives `pending`;
that timeout MUST NOT cancel or overwrite the in-flight final completion.

## Forbidden Capabilities

No V1 request, extension field, or generic passthrough may:

- execute an agent-provided command;
- send keys, text, paste events, or clipboard data;
- request an arbitrary working directory;
- change keyboard focus without user action;
- close a surface or terminate a process;
- read another App Instance;
- persist terminal content;
- expose a public or unauthenticated listener.

Adding any forbidden capability requires a new protocol major version and a new
accepted architecture decision.

## Errors

All errors have a stable machine code, human-readable message, and retry hint.

| Code | Meaning | Retry |
| --- | --- | --- |
| `service_disabled` | Context integration is disabled | No |
| `incompatible_version` | Protocol major versions differ | After upgrade |
| `unauthorized_client` | Peer identity or signature failed | No |
| `authorization_required` | Connection awaits user authorization | After approval |
| `sharing_required` | Pane content has not been shared | After approval |
| `private_context` | Pane cannot be exposed | No |
| `surface_not_found` | Surface ID is stale or invalid | After discovery |
| `command_expired` | Command content left live scrollback | No |
| `self_observation_denied` | Agent requested its active TUI block | No |
| `invalid_revision` | Requested Revision is ahead of the App | After discovery |
| `invalid_timeout` | Requested timeout exceeds the hard limit | No |
| `request_denied` | User denied an action or grant | No |
| `rate_limited` | Session exceeded request policy | With backoff |
| `overloaded` | Broker cannot accept more work safely | With backoff |
| `unavailable` | App or broker is temporarily unavailable | Later |

## Audit And Retention

The broker records connection, metadata read, content read, action request,
grant, denial, revocation, result, and error metadata in memory. Audit records
MUST NOT contain terminal output, selected text, environment variables, or full
command lines. All audit state, grants, Attachments, and IDs disappear at App
exit.

## Performance Rules

- The App extracts content only after a bounded authorized request.
- Topology updates pass immutable value snapshots off the terminal hot paths.
- The broker rejects overload rather than slowing PTY ingestion or rendering.
- The adapter performs repository grouping after receiving terminal metadata.
- No layer creates a second permanent terminal transcript.
