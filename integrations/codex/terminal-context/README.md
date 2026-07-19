# Terminal Context Codex Plugin

This directory is the source package for the local `terminal-context` Codex plugin. It contains one minimal Skill and one stdio MCP server declaration. It does not install anything into `~/.codex`, register a marketplace, or contain a compiled adapter.

## MCP Path Contract

Codex CLI 0.144.5 supports a plugin-root-relative stdio command when `cwd` is `.`. The installed `computer-use` and `sites` plugins use this same shape. This package therefore keeps `.mcp.json` relocatable:

```json
{
  "command": "./bin/terminal-context-mcp-adapter",
  "args": [],
  "cwd": "."
}
```

The application-owned install flow must stage this source package, create `bin/terminal-context-mcp-adapter` as a regular executable launcher that immediately `exec`s the current app's `Contents/Helpers/terminal-context-mcp-adapter`, validate the staged package, and only then publish or enable it. Codex CLI 0.144.5 does not preserve a marketplace symlink during `plugin add`, so the staged entry cannot be a link. Keeping the actual adapter process inside the App bundle preserves the Broker's exact-path and current-build identity checks. Upgrade atomically replaces the staged package and launcher. Disable and uninstall remove the Codex registration and stop the per-instance broker session; this source package performs none of those lifecycle operations.

The adapter receives `TERMINAL_CONTEXT_SOCKET` and `TERMINAL_PANE_ID` from the originating terminal pane's inherited environment. They are deliberately not persisted in `.mcp.json`.

## Offline Checks

Validate the source contract and run its tests without contacting Codex or a broker:

```sh
python3 scripts/validate_plugin_contract.py
python3 -m unittest discover -s scripts -p 'test_*.py'
```

After an installer has staged the adapter launcher, validate it against the current app helper:

```sh
python3 scripts/validate_plugin_contract.py \
  --plugin-root /path/to/staged/terminal-context \
  --installed \
  --adapter-source /path/to/Ghostty.app/Contents/Helpers/terminal-context-mcp-adapter
```

Run the real Codex marketplace, plugin, and MCP discovery lifecycle against a
built app without reading or writing the user's Codex configuration:

```sh
scripts/smoke_clean_codex.sh /path/to/Ghostty.app [/path/to/codex]
```

The smoke test copies the bundled plugin and creates its launcher in a disposable local
marketplace, sets an isolated `HOME` and `CODEX_HOME`, checks every JSON response
with the Python standard library, removes the registrations, and deletes the
temporary directory on exit. It uses no network source or credentials.

The repository's release verification also runs the `plugin-creator` `validate_plugin.py` validator against this directory.
