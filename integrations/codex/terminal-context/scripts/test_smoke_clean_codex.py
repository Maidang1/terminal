from __future__ import annotations

import json
import os
import shutil
import subprocess
import tempfile
import textwrap
import unittest
from pathlib import Path


SOURCE_ROOT = Path(__file__).resolve().parent.parent
SMOKE_SCRIPT = SOURCE_ROOT / "scripts" / "smoke_clean_codex.sh"


class CleanCodexSmokeTests(unittest.TestCase):
    def make_app(self, root: Path) -> Path:
        app = root / "Ghostty.app"
        plugin = (
            app
            / "Contents"
            / "Resources"
            / "TerminalContextCodexPlugin"
            / "terminal-context"
        )
        shutil.copytree(SOURCE_ROOT, plugin, symlinks=True)
        adapter = (
            app
            / "Contents"
            / "Helpers"
            / "terminal-context-mcp-adapter"
        )
        adapter.parent.mkdir(parents=True)
        adapter.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
        adapter.chmod(0o755)
        return app

    def make_fake_codex(self, root: Path) -> Path:
        executable = root / "fake-codex"
        executable.write_text(
            textwrap.dedent(
                r"""
                #!/usr/bin/env python3
                import json
                import os
                import shutil
                import sys
                from pathlib import Path

                args = sys.argv[1:]
                codex_home = Path(os.environ["CODEX_HOME"])
                record_path = Path(os.environ["SMOKE_TEST_RECORD"])
                state_path = codex_home / "fake-codex-state.json"

                record = {
                    "args": args,
                    "codex_home": str(codex_home),
                    "home": os.environ["HOME"],
                }
                if args[:3] == ["plugin", "marketplace", "add"]:
                    root = Path(args[3])
                    record.update(
                        {
                            "manifest_exists": (
                                root / ".agents" / "plugins" / "marketplace.json"
                            ).is_file(),
                            "legacy_manifest_exists": (root / "marketplace.json").exists(),
                            "adapter_is_file": (
                                root
                                / "plugins"
                                / "terminal-context"
                                / "bin"
                                / "terminal-context-mcp-adapter"
                            ).is_file(),
                            "adapter_is_symlink": (
                                root
                                / "plugins"
                                / "terminal-context"
                                / "bin"
                                / "terminal-context-mcp-adapter"
                            ).is_symlink(),
                        }
                    )
                with record_path.open("a", encoding="utf-8") as stream:
                    stream.write(json.dumps(record) + "\n")

                if args == ["--version"]:
                    print("codex-cli fake-smoke")
                    raise SystemExit(0)

                if state_path.exists():
                    state = json.loads(state_path.read_text(encoding="utf-8"))
                else:
                    state = {"marketplace": None, "installed": False}

                def save():
                    state_path.write_text(json.dumps(state), encoding="utf-8")

                def emit(value):
                    print(json.dumps(value))

                def marketplace_item(root):
                    return {
                        "name": "terminal-context-local",
                        "root": root,
                        "marketplaceSource": {
                            "sourceType": "local",
                            "source": root,
                        },
                    }

                def plugin_item(root, installed):
                    return {
                        "pluginId": "terminal-context@terminal-context-local",
                        "name": "terminal-context",
                        "marketplaceName": "terminal-context-local",
                        "version": "0.1.1",
                        "installed": installed,
                        "enabled": installed,
                        "source": {
                            "source": "local",
                            "path": str(Path(root) / "plugins" / "terminal-context"),
                        },
                        "marketplaceSource": {
                            "sourceType": "local",
                            "source": root,
                        },
                    }

                if args == ["plugin", "marketplace", "list", "--json"]:
                    items = []
                    if state["marketplace"] is not None:
                        items.append(marketplace_item(state["marketplace"]))
                    emit({"marketplaces": items})
                elif args[:3] == ["plugin", "marketplace", "add"]:
                    state["marketplace"] = args[3]
                    save()
                    emit(
                        {
                            "marketplaceName": "terminal-context-local",
                            "installedRoot": args[3],
                            "alreadyAdded": False,
                        }
                    )
                elif args == ["plugin", "list", "--available", "--json"]:
                    available = []
                    if state["marketplace"] is not None and not state["installed"]:
                        available.append(plugin_item(state["marketplace"], False))
                    emit({"installed": [], "available": available})
                elif args == ["plugin", "list", "--json"]:
                    installed = []
                    if state["marketplace"] is not None and state["installed"]:
                        installed.append(plugin_item(state["marketplace"], True))
                    emit({"installed": installed, "available": []})
                elif args[:2] == ["plugin", "add"]:
                    installed_path = (
                        codex_home
                        / "plugins"
                        / "cache"
                        / "terminal-context-local"
                        / "terminal-context"
                        / "0.1.1"
                    )
                    shutil.copytree(
                        Path(state["marketplace"]) / "plugins" / "terminal-context",
                        installed_path,
                    )
                    state["installed"] = True
                    save()
                    emit(
                        {
                            "pluginId": "terminal-context@terminal-context-local",
                            "name": "terminal-context",
                            "marketplaceName": "terminal-context-local",
                            "version": "0.1.1",
                            "installedPath": str(installed_path),
                            "authPolicy": "ON_INSTALL",
                        }
                    )
                elif args == ["mcp", "list", "--json"]:
                    if not state["installed"]:
                        emit([])
                    else:
                        installed_path = (
                            codex_home
                            / "plugins"
                            / "cache"
                            / "terminal-context-local"
                            / "terminal-context"
                            / "0.1.1"
                        )
                        emit(
                            [
                                {
                                    "name": "terminal-context",
                                    "enabled": True,
                                    "disabled_reason": None,
                                    "transport": {
                                        "type": "stdio",
                                        "command": "./bin/terminal-context-mcp-adapter",
                                        "args": [],
                                        "env": None,
                                        "env_vars": [],
                                        "cwd": str(installed_path / "."),
                                    },
                                    "auth_status": "unsupported",
                                }
                            ]
                        )
                elif args[:2] == ["plugin", "remove"]:
                    state["installed"] = False
                    save()
                    emit(
                        {
                            "pluginId": "terminal-context@terminal-context-local",
                            "name": "terminal-context",
                            "marketplaceName": "terminal-context-local",
                        }
                    )
                elif args[:3] == ["plugin", "marketplace", "remove"]:
                    state["marketplace"] = None
                    save()
                    emit(
                        {
                            "marketplaceName": "terminal-context-local",
                            "installedRoot": None,
                        }
                    )
                else:
                    print(f"unexpected fake Codex arguments: {args}", file=sys.stderr)
                    raise SystemExit(2)
                """
            ).lstrip(),
            encoding="utf-8",
        )
        executable.chmod(0o755)
        return executable

    def test_script_declares_clean_offline_contract(self) -> None:
        contents = SMOKE_SCRIPT.read_text(encoding="utf-8")
        self.assertTrue(contents.startswith("#!/bin/sh\n\nset -eu\n"))
        self.assertIn('mktemp -d "${TMPDIR:-/tmp}/terminal-context-codex-smoke.', contents)
        self.assertIn("trap cleanup EXIT", contents)
        self.assertIn("trap 'exit_for_signal 130' INT", contents)
        self.assertIn("CODEX_HOME=$WORK_ROOT/codex-home", contents)
        self.assertIn(".agents/plugins/marketplace.json", contents)
        self.assertNotIn("~/.codex", contents)
        self.assertNotIn("curl ", contents)
        self.assertNotIn("wget ", contents)
        self.assertNotIn("jq ", contents)

    def test_script_isolates_codex_and_removes_temporary_state(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            app = self.make_app(root)
            codex = self.make_fake_codex(root)
            real_home = root / "real-home"
            real_codex_home = real_home / ".codex"
            real_codex_home.mkdir(parents=True)
            sentinel = real_codex_home / "sentinel"
            sentinel.write_text("unchanged", encoding="utf-8")
            smoke_tmp = root / "smoke-tmp"
            smoke_tmp.mkdir()
            record_path = root / "codex-invocations.jsonl"

            environment = os.environ.copy()
            environment.update(
                {
                    "HOME": str(real_home),
                    "TMPDIR": str(smoke_tmp),
                    "SMOKE_TEST_RECORD": str(record_path),
                }
            )
            for name in ("OPENAI_API_KEY", "CODEX_API_KEY", "CHATGPT_API_KEY"):
                environment.pop(name, None)

            result = subprocess.run(
                [str(SMOKE_SCRIPT), str(app), str(codex)],
                cwd=SOURCE_ROOT,
                env=environment,
                capture_output=True,
                text=True,
                timeout=30,
                check=False,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("PASS: clean Codex marketplace/plugin/MCP lifecycle", result.stdout)
            self.assertEqual(sentinel.read_text(encoding="utf-8"), "unchanged")
            self.assertEqual(list(real_codex_home.iterdir()), [sentinel])

            records = [
                json.loads(line)
                for line in record_path.read_text(encoding="utf-8").splitlines()
            ]
            self.assertEqual(len(records), 14)
            codex_homes = {record["codex_home"] for record in records}
            isolated_homes = {record["home"] for record in records}
            self.assertEqual(len(codex_homes), 1)
            self.assertEqual(len(isolated_homes), 1)
            isolated_codex_home = Path(codex_homes.pop())
            isolated_home = Path(isolated_homes.pop())
            self.assertNotEqual(isolated_codex_home, real_codex_home)
            self.assertNotEqual(isolated_home, real_home)
            self.assertFalse(isolated_codex_home.exists())
            self.assertFalse(isolated_home.exists())

            marketplace_add = next(
                record
                for record in records
                if record["args"][:3] == ["plugin", "marketplace", "add"]
            )
            self.assertTrue(marketplace_add["manifest_exists"])
            self.assertFalse(marketplace_add["legacy_manifest_exists"])
            self.assertTrue(marketplace_add["adapter_is_file"])
            self.assertFalse(marketplace_add["adapter_is_symlink"])


if __name__ == "__main__":
    unittest.main()
