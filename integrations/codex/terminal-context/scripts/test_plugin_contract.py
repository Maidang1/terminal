from __future__ import annotations

import json
import shlex
import shutil
import tempfile
import unittest
from pathlib import Path

from validate_plugin_contract import validate_plugin


SOURCE_ROOT = Path(__file__).resolve().parent.parent


class PluginContractTests(unittest.TestCase):
    def copy_source(self, destination: Path) -> Path:
        root = destination / "terminal-context"
        shutil.copytree(SOURCE_ROOT, root, symlinks=True)
        return root

    def rewrite_mcp(self, root: Path, server: dict[str, object]) -> None:
        (root / ".mcp.json").write_text(
            json.dumps({"mcpServers": {"terminal-context": server}}),
            encoding="utf-8",
        )

    def test_source_package_is_valid(self) -> None:
        self.assertEqual(validate_plugin(SOURCE_ROOT), [])

    def test_rejects_absolute_or_changed_adapter_command(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = self.copy_source(Path(temporary))
            self.rewrite_mcp(
                root,
                {"command": "/tmp/adapter", "args": [], "cwd": "."},
            )
            errors = validate_plugin(root)
            self.assertTrue(any("command must be" in error for error in errors))

    def test_rejects_environment_or_static_arguments(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = self.copy_source(Path(temporary))
            self.rewrite_mcp(
                root,
                {
                    "command": "./bin/terminal-context-mcp-adapter",
                    "args": ["--socket", "/tmp/persistent.sock"],
                    "cwd": ".",
                    "env": {"TERMINAL_CONTEXT_SOCKET": "/tmp/persistent.sock"},
                },
            )
            errors = validate_plugin(root)
            self.assertTrue(any("only command, args, and cwd" in error for error in errors))
            self.assertTrue(any("takes no static arguments" in error for error in errors))

    def test_installed_package_accepts_app_helper_launcher(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            temporary_root = Path(temporary)
            root = self.copy_source(temporary_root / "plugin")
            adapter = (
                temporary_root
                / "Terminal.app"
                / "Contents"
                / "Helpers"
                / "terminal-context-mcp-adapter"
            )
            adapter.parent.mkdir(parents=True)
            adapter.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
            adapter.chmod(0o755)
            launcher = root / "bin" / "terminal-context-mcp-adapter"
            launcher.write_text(
                f'#!/bin/sh\nexec {shlex.quote(str(adapter.resolve()))} "$@"\n',
                encoding="utf-8",
            )
            launcher.chmod(0o700)
            self.assertEqual(
                validate_plugin(root, installed=True, adapter_source=adapter),
                [],
            )

    def test_installed_package_rejects_symlink(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            temporary_root = Path(temporary)
            root = self.copy_source(temporary_root / "plugin")
            adapter = (
                temporary_root
                / "Terminal.app"
                / "Contents"
                / "Helpers"
                / "terminal-context-mcp-adapter"
            )
            adapter.parent.mkdir(parents=True)
            adapter.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
            adapter.chmod(0o755)
            (root / "bin" / "terminal-context-mcp-adapter").symlink_to(adapter)
            errors = validate_plugin(root, installed=True, adapter_source=adapter)
            self.assertTrue(any("regular executable launcher" in error for error in errors))

    def test_installed_package_rejects_changed_copy(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            temporary_root = Path(temporary)
            root = self.copy_source(temporary_root / "plugin")
            adapter = (
                temporary_root
                / "Terminal.app"
                / "Contents"
                / "Helpers"
                / "terminal-context-mcp-adapter"
            )
            adapter.parent.mkdir(parents=True)
            adapter.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
            adapter.chmod(0o755)
            installed = root / "bin" / "terminal-context-mcp-adapter"
            installed.write_text("#!/bin/sh\necho changed\n", encoding="utf-8")
            installed.chmod(0o755)
            errors = validate_plugin(root, installed=True, adapter_source=adapter)
            self.assertTrue(any("exec the current App helper" in error for error in errors))

    def test_installed_package_requires_current_app_adapter(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = self.copy_source(Path(temporary))
            installed = root / "bin" / "terminal-context-mcp-adapter"
            installed.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
            installed.chmod(0o755)
            errors = validate_plugin(root, installed=True)
            self.assertTrue(any("requires the current App adapter" in error for error in errors))

    def test_source_package_rejects_copied_binary(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = self.copy_source(Path(temporary))
            adapter = root / "bin" / "terminal-context-mcp-adapter"
            adapter.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
            adapter.chmod(0o755)
            errors = validate_plugin(root)
            self.assertTrue(any("stale compiled adapter" in error for error in errors))


if __name__ == "__main__":
    unittest.main()
