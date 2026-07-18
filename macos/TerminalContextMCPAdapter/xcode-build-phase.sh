#!/bin/sh

set -eu

: "${SRCROOT:?SRCROOT is required}"
: "${TARGET_BUILD_DIR:?TARGET_BUILD_DIR is required}"
: "${CONTENTS_FOLDER_PATH:?CONTENTS_FOLDER_PATH is required}"
: "${UNLOCALIZED_RESOURCES_FOLDER_PATH:?UNLOCALIZED_RESOURCES_FOLDER_PATH is required}"
: "${TARGET_TEMP_DIR:?TARGET_TEMP_DIR is required}"

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PLUGIN_SOURCE=$SRCROOT/../integrations/codex/terminal-context
PLUGIN_PARENT=$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/TerminalContextCodexPlugin
PLUGIN_DESTINATION=$PLUGIN_PARENT/terminal-context
PLUGIN_STAGING=$TARGET_TEMP_DIR/TerminalContextCodexPlugin/terminal-context

case "$PLUGIN_DESTINATION" in
    "$TARGET_BUILD_DIR"/*.app/Contents/Resources/TerminalContextCodexPlugin/terminal-context)
        ;;
    *)
        echo "refusing to replace unmanaged plugin path: $PLUGIN_DESTINATION" >&2
        exit 1
        ;;
esac

if [ ! -f "$PLUGIN_SOURCE/.codex-plugin/plugin.json" ] ||
   [ ! -f "$PLUGIN_SOURCE/.mcp.json" ] ||
   [ ! -f "$PLUGIN_SOURCE/skills/terminal-context/SKILL.md" ]; then
    echo "Terminal Context Codex plugin source is incomplete" >&2
    exit 1
fi

"$SCRIPT_DIR/build-and-stage.sh"

/bin/rm -rf "$PLUGIN_STAGING"
/bin/mkdir -p "$(dirname -- "$PLUGIN_STAGING")"
/usr/bin/ditto --noqtn "$PLUGIN_SOURCE" "$PLUGIN_STAGING"

/bin/mkdir -p "$PLUGIN_PARENT"
/bin/rm -rf "$PLUGIN_DESTINATION"
/bin/mv "$PLUGIN_STAGING" "$PLUGIN_DESTINATION"

