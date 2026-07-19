# Adapter Entry

The source package intentionally does not contain a compiled adapter.

Before enabling an installed copy of this plugin, the application installer must create:

```text
bin/terminal-context-mcp-adapter
```

as a regular executable launcher for the adapter in the current application bundle:

```text
<Application>.app/Contents/Helpers/terminal-context-mcp-adapter
```

Codex CLI 0.144.5 filters marketplace symlinks during `plugin add`, so a link would leave the configured command missing from the plugin cache. The MCP configuration launches the regular file through a plugin-root-relative command, and that file immediately `exec`s the App-bundled adapter. The application validates that the launcher targets its exact current helper and refreshes it during upgrade.
