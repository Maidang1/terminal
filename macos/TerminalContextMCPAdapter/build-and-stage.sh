#!/bin/sh

set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PACKAGE_DIR=${TERMINAL_CONTEXT_ADAPTER_PACKAGE_DIR:-$SCRIPT_DIR}
SCRATCH_PATH=${TERMINAL_CONTEXT_ADAPTER_SCRATCH_PATH:-${PROJECT_TEMP_DIR:-$PACKAGE_DIR/.build}/TerminalContextMCPAdapter}
PRODUCT_NAME=terminal-context-mcp-adapter

case "${CONFIGURATION:-Release}" in
    Debug)
        SWIFT_CONFIGURATION=debug
        ;;
    *)
        SWIFT_CONFIGURATION=release
        ;;
esac

if [ "$#" -gt 1 ]; then
    echo "usage: $0 [destination-directory]" >&2
    exit 64
fi

if [ "$#" -eq 1 ]; then
    DESTINATION_DIR=$1
elif [ -n "${TARGET_BUILD_DIR:-}" ] && [ -n "${CONTENTS_FOLDER_PATH:-}" ]; then
    DESTINATION_DIR=$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH/Helpers
else
    echo "destination directory is required outside an Xcode build" >&2
    exit 64
fi

SWIFT=$(xcrun --find swift)

"$SWIFT" build \
    --package-path "$PACKAGE_DIR" \
    --scratch-path "$SCRATCH_PATH" \
    --configuration "$SWIFT_CONFIGURATION" \
    --product "$PRODUCT_NAME"

BIN_PATH=$("$SWIFT" build \
    --package-path "$PACKAGE_DIR" \
    --scratch-path "$SCRATCH_PATH" \
    --configuration "$SWIFT_CONFIGURATION" \
    --show-bin-path)
SOURCE=$BIN_PATH/$PRODUCT_NAME

if [ ! -x "$SOURCE" ]; then
    echo "SwiftPM did not produce an executable at $SOURCE" >&2
    exit 1
fi

/bin/mkdir -p "$DESTINATION_DIR"
/usr/bin/install -m 755 "$SOURCE" "$DESTINATION_DIR/$PRODUCT_NAME"

# Local development intentionally uses an ad-hoc identity. The broker pins the
# resulting CDHash for this App instance; no persistent developer identity is
# required.
/usr/bin/codesign \
    --force \
    --sign - \
    --timestamp=none \
    "$DESTINATION_DIR/$PRODUCT_NAME"

