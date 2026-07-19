#!/bin/sh

set -eu

usage() {
    echo "usage: $0 /path/to/Ghostty.app [/path/to/codex]" >&2
    exit 64
}

if [ "$#" -lt 1 ] || [ "$#" -gt 2 ]; then
    usage
fi

APP_BUNDLE_INPUT=$1
if [ ! -d "$APP_BUNDLE_INPUT" ]; then
    echo "Ghostty app bundle not found: $APP_BUNDLE_INPUT" >&2
    exit 66
fi
APP_BUNDLE=$(CDPATH= cd -- "$APP_BUNDLE_INPUT" && pwd -P)
case "$APP_BUNDLE" in
    *.app) ;;
    *)
        echo "expected a .app bundle: $APP_BUNDLE" >&2
        exit 65
        ;;
esac

if [ "$#" -eq 2 ]; then
    CODEX=$2
else
    CODEX=$(command -v codex || true)
fi
if [ -z "$CODEX" ] || [ ! -x "$CODEX" ]; then
    echo "Codex CLI executable not found: ${CODEX:-codex}" >&2
    exit 69
fi

PYTHON=$(command -v python3 || true)
if [ -z "$PYTHON" ]; then
    echo "python3 is required for JSON assertions" >&2
    exit 69
fi

PLUGIN_SOURCE=$APP_BUNDLE/Contents/Resources/TerminalContextCodexPlugin/terminal-context
ADAPTER_SOURCE=$APP_BUNDLE/Contents/Helpers/terminal-context-mcp-adapter
if [ ! -d "$PLUGIN_SOURCE" ]; then
    echo "bundled Terminal Context plugin not found: $PLUGIN_SOURCE" >&2
    exit 66
fi
if [ ! -x "$ADAPTER_SOURCE" ]; then
    echo "bundled Terminal Context adapter not found or not executable: $ADAPTER_SOURCE" >&2
    exit 66
fi

umask 077
WORK_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/terminal-context-codex-smoke.XXXXXX")
cleanup() {
    /bin/rm -rf -- "$WORK_ROOT"
}
exit_for_signal() {
    status=$1
    trap - EXIT HUP INT TERM
    cleanup
    exit "$status"
}
trap cleanup EXIT
trap 'exit_for_signal 129' HUP
trap 'exit_for_signal 130' INT
trap 'exit_for_signal 143' TERM

CODEX_HOME=$WORK_ROOT/codex-home
HOME=$WORK_ROOT/home
XDG_CONFIG_HOME=$WORK_ROOT/xdg-config
XDG_CACHE_HOME=$WORK_ROOT/xdg-cache
XDG_DATA_HOME=$WORK_ROOT/xdg-data
export CODEX_HOME HOME XDG_CONFIG_HOME XDG_CACHE_HOME XDG_DATA_HOME
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_TERMINAL_PROMPT=0
unset OPENAI_API_KEY CODEX_API_KEY CHATGPT_API_KEY || true

MARKETPLACE_ROOT=$WORK_ROOT/marketplace
PLUGIN_ROOT=$MARKETPLACE_ROOT/plugins/terminal-context
MARKETPLACE_MANIFEST=$MARKETPLACE_ROOT/.agents/plugins/marketplace.json
PLUGIN_ID=terminal-context@terminal-context-local

/bin/mkdir -p "$CODEX_HOME" "$HOME" "$XDG_CONFIG_HOME" "$XDG_CACHE_HOME" "$XDG_DATA_HOME"
/bin/mkdir -p "$(dirname -- "$PLUGIN_ROOT")" "$(dirname -- "$MARKETPLACE_MANIFEST")"
/usr/bin/ditto --noqtn "$PLUGIN_SOURCE" "$PLUGIN_ROOT"
"$PYTHON" "$PLUGIN_ROOT/scripts/validate_plugin_contract.py" \
    --plugin-root "$PLUGIN_ROOT"

ADAPTER_ENTRY=$PLUGIN_ROOT/bin/terminal-context-mcp-adapter
if [ -e "$ADAPTER_ENTRY" ] || [ -L "$ADAPTER_ENTRY" ]; then
    echo "bundled plugin source unexpectedly contains an adapter: $ADAPTER_ENTRY" >&2
    exit 65
fi
"$PYTHON" - "$ADAPTER_ENTRY" "$ADAPTER_SOURCE" <<'PY'
import os
import shlex
import sys
from pathlib import Path

launcher = Path(sys.argv[1])
adapter = Path(sys.argv[2]).resolve(strict=True)
launcher.write_text(
    f'#!/bin/sh\nexec {shlex.quote(str(adapter))} "$@"\n',
    encoding="utf-8",
)
os.chmod(launcher, 0o700)
PY

"$PYTHON" - "$MARKETPLACE_MANIFEST" <<'PY'
import json
import sys
from pathlib import Path

manifest = {
    "name": "terminal-context-local",
    "interface": {"displayName": "Terminal Context Local"},
    "plugins": [
        {
            "name": "terminal-context",
            "source": {
                "source": "local",
                "path": "./plugins/terminal-context",
            },
            "policy": {
                "installation": "AVAILABLE",
                "authentication": "ON_INSTALL",
            },
            "category": "Developer Tools",
        }
    ],
}
Path(sys.argv[1]).write_text(
    json.dumps(manifest, indent=2, sort_keys=True) + "\n",
    encoding="utf-8",
)
PY

run_json() {
    output=$1
    shift
    printf 'codex %s\n' "$*"
    "$CODEX" "$@" >"$WORK_ROOT/$output"
}

printf 'Codex: '
"$CODEX" --version
printf 'Isolated CODEX_HOME: %s\n' "$CODEX_HOME"

run_json 01-marketplaces-empty.json plugin marketplace list --json
run_json 02-plugins-empty.json plugin list --json
run_json 03-marketplace-add.json plugin marketplace add "$MARKETPLACE_ROOT" --json
run_json 04-marketplaces-added.json plugin marketplace list --json
run_json 05-plugins-available.json plugin list --available --json
run_json 06-plugin-add.json plugin add "$PLUGIN_ID" --json
run_json 07-plugins-installed.json plugin list --json
run_json 08-mcp-list.json mcp list --json

"$PYTHON" - "$WORK_ROOT" "$MARKETPLACE_ROOT" "$PLUGIN_ROOT" "$ADAPTER_SOURCE" <<'PY'
import json
import os
import shlex
import sys
from pathlib import Path

work_root = Path(sys.argv[1])
marketplace = Path(sys.argv[2])
plugin_root = Path(sys.argv[3])
adapter = Path(sys.argv[4])
codex_home = work_root / "codex-home"
plugin_id = "terminal-context@terminal-context-local"


def load(name):
    with (work_root / name).open(encoding="utf-8") as stream:
        return json.load(stream)


def require(condition, message):
    if not condition:
        raise SystemExit(f"JSON assertion failed: {message}")


def same_path(left, right):
    return os.path.realpath(left) == os.path.realpath(right)


marketplaces_empty = load("01-marketplaces-empty.json")
require(marketplaces_empty == {"marketplaces": []}, "initial marketplace list")

plugins_empty = load("02-plugins-empty.json")
require(plugins_empty.get("installed") == [], "initial installed plugin list")
require(plugins_empty.get("available") == [], "initial available plugin list")

marketplace_add = load("03-marketplace-add.json")
require(
    marketplace_add.get("marketplaceName") == "terminal-context-local",
    "added marketplace name",
)
require(marketplace_add.get("alreadyAdded") is False, "marketplace must be new")
require(
    same_path(marketplace_add.get("installedRoot", ""), marketplace),
    "added marketplace root",
)

marketplaces_added = load("04-marketplaces-added.json").get("marketplaces")
require(isinstance(marketplaces_added, list) and len(marketplaces_added) == 1, "one marketplace")
registered_marketplace = marketplaces_added[0]
require(registered_marketplace.get("name") == "terminal-context-local", "registered marketplace name")
require(same_path(registered_marketplace.get("root", ""), marketplace), "registered marketplace root")
source = registered_marketplace.get("marketplaceSource", {})
require(source.get("sourceType") == "local", "local marketplace source type")
require(same_path(source.get("source", ""), marketplace), "local marketplace source path")

available = load("05-plugins-available.json").get("available")
require(isinstance(available, list) and len(available) == 1, "one available plugin")
available_plugin = available[0]
require(available_plugin.get("pluginId") == plugin_id, "available plugin id")
require(available_plugin.get("installed") is False, "available plugin is not installed")
available_source = available_plugin.get("source", {})
require(available_source.get("source") == "local", "available plugin source type")
require(same_path(available_source.get("path", ""), plugin_root), "available plugin source path")

plugin_add = load("06-plugin-add.json")
require(plugin_add.get("pluginId") == plugin_id, "installed plugin id")
installed_path = Path(plugin_add.get("installedPath", ""))
require(
    os.path.commonpath([os.path.realpath(installed_path), os.path.realpath(codex_home)])
    == os.path.realpath(codex_home),
    "installed plugin must stay in isolated CODEX_HOME",
)
installed_adapter = installed_path / "bin" / "terminal-context-mcp-adapter"
adapter_details = (
    f"path={installed_adapter}, exists={installed_adapter.exists()}, "
    f"lexists={os.path.lexists(installed_adapter)}, "
    f"symlink={installed_adapter.is_symlink()}"
)
if installed_adapter.is_symlink():
    adapter_details += f", target={os.readlink(installed_adapter)}"
require(installed_adapter.is_file(), f"installed adapter entry is a file ({adapter_details})")
require(os.access(installed_adapter, os.X_OK), "installed adapter is executable")
expected_launcher = f'#!/bin/sh\nexec {shlex.quote(str(adapter.resolve()))} "$@"\n'
require(
    installed_adapter.read_text(encoding="utf-8") == expected_launcher,
    "installed adapter launcher execs the supplied app helper",
)

installed = load("07-plugins-installed.json").get("installed")
require(isinstance(installed, list) and len(installed) == 1, "one installed plugin")
require(installed[0].get("pluginId") == plugin_id, "listed installed plugin id")
require(installed[0].get("installed") is True, "listed plugin is installed")
require(installed[0].get("enabled") is True, "listed plugin is enabled")

mcp = load("08-mcp-list.json")
require(isinstance(mcp, list) and len(mcp) == 1, "one discovered MCP server")
server = mcp[0]
require(server.get("name") == "terminal-context", "MCP server name")
require(server.get("enabled") is True, "MCP server is enabled")
transport = server.get("transport", {})
require(transport.get("type") == "stdio", "MCP transport type")
require(transport.get("command") == "./bin/terminal-context-mcp-adapter", "MCP command")
require(transport.get("args") == [], "MCP arguments")
require(same_path(transport.get("cwd", ""), installed_path), "MCP working directory")
PY

run_json 09-plugin-remove.json plugin remove "$PLUGIN_ID" --json
run_json 10-plugins-removed.json plugin list --json
run_json 11-marketplace-remove.json plugin marketplace remove terminal-context-local --json
run_json 12-marketplaces-removed.json plugin marketplace list --json
run_json 13-mcp-removed.json mcp list --json

"$PYTHON" - "$WORK_ROOT" <<'PY'
import json
import sys
from pathlib import Path

work_root = Path(sys.argv[1])
plugin_id = "terminal-context@terminal-context-local"


def load(name):
    with (work_root / name).open(encoding="utf-8") as stream:
        return json.load(stream)


def require(condition, message):
    if not condition:
        raise SystemExit(f"JSON assertion failed: {message}")


plugin_remove = load("09-plugin-remove.json")
require(plugin_remove.get("pluginId") == plugin_id, "removed plugin id")
require(
    plugin_remove.get("marketplaceName") == "terminal-context-local",
    "removed plugin marketplace",
)

plugins_removed = load("10-plugins-removed.json")
require(plugins_removed.get("installed") == [], "installed plugins after removal")
require(plugins_removed.get("available") == [], "available plugins after removal")

marketplace_remove = load("11-marketplace-remove.json")
require(
    marketplace_remove.get("marketplaceName") == "terminal-context-local",
    "removed marketplace name",
)
require(marketplace_remove.get("installedRoot") is None, "removed marketplace root")
require(
    load("12-marketplaces-removed.json") == {"marketplaces": []},
    "marketplaces after removal",
)
require(load("13-mcp-removed.json") == [], "MCP servers after removal")
PY

printf 'PASS: clean Codex marketplace/plugin/MCP lifecycle; temporary state removed on exit\n'
