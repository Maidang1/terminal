# Adapter Entry

The source package intentionally does not contain a compiled adapter.

Before enabling an installed copy of this plugin, the application installer must create:

```text
bin/terminal-context-mcp-adapter
```

as a regular executable copy of the adapter in the current application bundle:

```text
<Application>.app/Contents/Helpers/terminal-context-mcp-adapter
```

Codex CLI 0.144.5 filters marketplace symlinks during `plugin add`, so a link would leave the configured command missing from the plugin cache. The MCP configuration launches the copied executable through a plugin-root-relative command. The application validates that the managed copy exactly matches its current helper and refreshes it during upgrade.
