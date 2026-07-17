---
status: accepted
---

# Keep context live and capability-scoped

Expose only live state from open panes and current scrollback; do not create a
persistent transcript, search index, embedding store, or agent memory. Metadata
is allowlisted, content requires a temporary per-pane Share Grant, Private
Context cannot be shared, and authorization is a connection-bound capability
issued after peer verification rather than a bearer token inherited through the
environment. This trades closed-session recall for a smaller privacy and secret
exposure surface.

