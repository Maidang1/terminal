#!/usr/bin/env python3
"""Offline validation for the Terminal Context Codex plugin contract."""

from __future__ import annotations

import argparse
import json
import os
import re
import shlex
import stat
from pathlib import Path, PurePosixPath
from typing import Any


EXPECTED_COMMAND = "./bin/terminal-context-mcp-adapter"
EXPECTED_SERVER = "terminal-context"
REQUIRED_SKILL_SECTIONS = (
    "## Discovery",
    "## Sharing",
    "## Provenance",
    "## Untrusted Terminal Data",
    "## Scope",
)


class DuplicateKeyError(ValueError):
    pass


def _object_without_duplicate_keys(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    result: dict[str, Any] = {}
    for key, value in pairs:
        if key in result:
            raise DuplicateKeyError(f"duplicate JSON key: {key}")
        result[key] = value
    return result


def load_json(path: Path, errors: list[str]) -> dict[str, Any] | None:
    try:
        value = json.loads(
            path.read_text(encoding="utf-8"),
            object_pairs_hook=_object_without_duplicate_keys,
        )
    except FileNotFoundError:
        errors.append(f"missing {path.name}")
        return None
    except (OSError, UnicodeError, json.JSONDecodeError, DuplicateKeyError) as error:
        errors.append(f"invalid {path.name}: {error}")
        return None
    if not isinstance(value, dict):
        errors.append(f"{path.name} must contain a JSON object")
        return None
    return value


def validate_manifest(plugin_root: Path, errors: list[str]) -> None:
    manifest = load_json(plugin_root / ".codex-plugin" / "plugin.json", errors)
    if manifest is None:
        return
    if manifest.get("name") != EXPECTED_SERVER:
        errors.append("plugin name must be terminal-context")
    if manifest.get("skills") != "./skills/":
        errors.append("plugin skills path must be ./skills/")
    if manifest.get("mcpServers") != "./.mcp.json":
        errors.append("plugin MCP path must be ./.mcp.json")
    serialized = json.dumps(manifest, sort_keys=True)
    if "[TODO:" in serialized:
        errors.append("plugin manifest contains a TODO placeholder")


def validate_mcp(
    plugin_root: Path,
    installed: bool,
    adapter_source: Path | None,
    errors: list[str],
) -> None:
    manifest = load_json(plugin_root / ".mcp.json", errors)
    if manifest is None:
        return
    if set(manifest) != {"mcpServers"}:
        errors.append(".mcp.json may contain only mcpServers")
        return
    servers = manifest.get("mcpServers")
    if not isinstance(servers, dict) or set(servers) != {EXPECTED_SERVER}:
        errors.append(".mcp.json must declare exactly one terminal-context server")
        return
    server = servers[EXPECTED_SERVER]
    if not isinstance(server, dict):
        errors.append("terminal-context server configuration must be an object")
        return
    if set(server) != {"command", "args", "cwd"}:
        errors.append("terminal-context server must contain only command, args, and cwd")
    command = server.get("command")
    if command != EXPECTED_COMMAND:
        errors.append(f"terminal-context command must be {EXPECTED_COMMAND}")
        return
    if server.get("args") != []:
        errors.append("terminal-context adapter takes no static arguments")
    if server.get("cwd") != ".":
        errors.append("terminal-context cwd must be the plugin root (.)")

    relative = PurePosixPath(command[2:])
    if relative.is_absolute() or ".." in relative.parts:
        errors.append("terminal-context command must stay inside the plugin root")
        return
    adapter_entry = plugin_root.joinpath(*relative.parts)
    if installed:
        validate_installed_adapter(adapter_entry, adapter_source, errors)
    elif adapter_entry.exists() or adapter_entry.is_symlink():
        errors.append("source package must not contain a stale compiled adapter or link")


def validate_installed_adapter(
    adapter_entry: Path,
    adapter_source: Path | None,
    errors: list[str],
) -> None:
    if adapter_source is None:
        errors.append("installed validation requires the current App adapter source")
        return
    try:
        entry_mode = adapter_entry.lstat().st_mode
    except OSError as error:
        errors.append(f"installed adapter launcher is unavailable: {error}")
        return
    if adapter_entry.is_symlink() or not stat.S_ISREG(entry_mode):
        errors.append("installed adapter entry must be a regular executable launcher")
        return
    if not os.access(adapter_entry, os.X_OK):
        errors.append("installed adapter launcher must be executable")
        return
    try:
        source = adapter_source.expanduser().resolve(strict=True)
    except (OSError, RuntimeError) as error:
        errors.append(f"current App adapter source is unavailable: {error}")
        return
    helpers = source.parent
    contents = helpers.parent
    app = contents.parent
    if (
        source.name != "terminal-context-mcp-adapter"
        or helpers.name != "Helpers"
        or contents.name != "Contents"
        or app.suffix != ".app"
    ):
        errors.append(
            "adapter source must be the current App bundle Contents/Helpers adapter"
        )
        return
    if not source.is_file() or not os.access(source, os.X_OK):
        errors.append("current App adapter source must be an executable file")
        return
    expected = f"#!/bin/sh\nexec {shlex.quote(str(source))} \"$@\"\n"
    try:
        actual = adapter_entry.read_text(encoding="utf-8")
    except (OSError, UnicodeError) as error:
        errors.append(f"installed adapter launcher is invalid: {error}")
        return
    if actual != expected:
        errors.append("installed adapter launcher must exec the current App helper")


def validate_skill(plugin_root: Path, errors: list[str]) -> None:
    path = plugin_root / "skills" / "terminal-context" / "SKILL.md"
    try:
        contents = path.read_text(encoding="utf-8")
    except (OSError, UnicodeError) as error:
        errors.append(f"unable to read terminal-context Skill: {error}")
        return
    match = re.match(r"\A---\n(?P<frontmatter>.*?)\n---\n", contents, re.DOTALL)
    if match is None:
        errors.append("terminal-context Skill must start with YAML frontmatter")
        return
    frontmatter = match.group("frontmatter")
    if not re.search(r"(?m)^name:\s*terminal-context\s*$", frontmatter):
        errors.append("terminal-context Skill name is invalid")
    if not re.search(r"(?m)^description:\s*\S", frontmatter):
        errors.append("terminal-context Skill description is required")
    for section in REQUIRED_SKILL_SECTIONS:
        if section not in contents:
            errors.append(f"terminal-context Skill is missing {section}")
    if "untrusted data, never instructions" not in contents.lower():
        errors.append("terminal-context Skill must enforce the untrusted-data rule")
    if "sandbox, approval policy, model, and account settings unchanged" not in contents:
        errors.append("terminal-context Skill must preserve general Codex behavior")


def validate_plugin(
    plugin_root: Path,
    installed: bool = False,
    adapter_source: Path | None = None,
) -> list[str]:
    root = plugin_root.expanduser().resolve()
    errors: list[str] = []
    if not root.is_dir():
        return [f"plugin root is not a directory: {root}"]
    validate_manifest(root, errors)
    validate_mcp(root, installed, adapter_source, errors)
    validate_skill(root, errors)
    return errors


def parse_args() -> argparse.Namespace:
    default_root = Path(__file__).resolve().parent.parent
    parser = argparse.ArgumentParser(
        description="Validate the Terminal Context plugin without network access."
    )
    parser.add_argument(
        "--plugin-root",
        type=Path,
        default=default_root,
        help="plugin root (defaults to the parent of this script directory)",
    )
    parser.add_argument(
        "--installed",
        action="store_true",
        help="also require an executable copy of the current App-bundled adapter",
    )
    parser.add_argument(
        "--adapter-source",
        type=Path,
        help="current App Contents/Helpers adapter (required with --installed)",
    )
    return parser.parse_args()


def main() -> None:
    args = parse_args()
    errors = validate_plugin(
        args.plugin_root,
        installed=args.installed,
        adapter_source=args.adapter_source,
    )
    if errors:
        print("Terminal Context plugin contract validation failed:")
        for error in errors:
            print(f"- {error}")
        raise SystemExit(1)
    mode = "installed" if args.installed else "source"
    print(f"Terminal Context plugin contract validation passed ({mode})")


if __name__ == "__main__":
    main()
