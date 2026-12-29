"""Local compatibility checks; no Docker, real registry, or workload mutations."""
from pathlib import Path
import importlib.util
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
RUNNER = ROOT / "shipyard/workspace_runner.py"
PANEL = ROOT / "shipyard/panel.luau"
spec = importlib.util.spec_from_file_location("workspace_runner", RUNNER)
runner = importlib.util.module_from_spec(spec)
spec.loader.exec_module(runner)


class RunnerCompatibility(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.home = self.root / "home"
        self.bin = self.root / "bin"
        self.runtime = self.root / "runtime"
        self.project = self.root / "project"
        for path in (self.home, self.bin, self.runtime, self.project):
            path.mkdir()
        self.env = {**os.environ, "HOME": str(self.home), "PATH": str(self.bin),
                    "XDG_RUNTIME_DIR": str(self.runtime), "XDG_STATE_HOME": str(self.root / "state")}

    def cli(self, version):
        path = self.bin / "dwork"
        path.write_text(f'#!/bin/sh\nif [ "$1" = --version ]; then printf "dwork {version}\\n"; exit 0; fi\nprintf "%s\\n" "$@" > "{self.root}/operations"\n')
        path.chmod(0o700)

    def run_runner(self, *args):
        return subprocess.run([sys.executable, "-B", str(RUNNER), *args], env=self.env,
                              text=True, capture_output=True, timeout=15)

    def test_idle_status_does_not_create_directory(self):
        result = self.run_runner("status")
        self.assertEqual(result.returncode, 0)
        self.assertEqual(json.loads(result.stdout), {"running": False})
        self.assertEqual(list(self.runtime.iterdir()), [])

    def test_missing_and_old_cli_cannot_mutate(self):
        for version in (None, "0.6.1", "0.7.0-rc.1", "garbage"):
            if version is not None:
                self.cli(version)
            result = self.run_runner("add", str(self.project), "")
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("Dwork 0.7.0", json.loads(result.stdout)["error"])
            self.assertFalse((self.root / "operations").exists())
            result = self.run_runner("start", "down", "fixture", "")
            self.assertNotEqual(result.returncode, 0)
            self.assertFalse((self.root / "operations").exists())

    def test_supported_cli_preserves_exact_selected_registration(self):
        self.cli("0.7.0")
        result = self.run_runner("add", str(self.project), "")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(json.loads(result.stdout), {"registered": True})
        self.assertEqual((self.root / "operations").read_text().splitlines(),
                         ["scan", "--add", str(self.project.resolve())])

    def test_action_argument_and_confirmation_gate(self):
        self.cli("0.7.0")
        with patch.dict(os.environ, self.env, clear=True):
            self.assertEqual(runner.make_command("up", "fixture", "")[0][-3:],
                             ["up", "fixture", "--confirm-plan"])
            with self.assertRaises(ValueError):
                runner.make_command("up", "--all", "")
            with self.assertRaises(ValueError):
                runner.make_command("delete", "fixture", "")


class OptionalPanelCompatibility(unittest.TestCase):
    @unittest.skipUnless(shutil.which("luajit"), "LuaJIT optional test runner not installed")
    def test_actual_panel_probe_and_stock_entry_routes(self):
        text = PANEL.read_text()
        helper = text[text.index("local function dworkCommandBase()"):text.index("\nlocal function sameWorkspace")]
        hook = text[text.index("function onOpen(context)"):text.index("\nfunction onClose()")]
        # Execute the actual standard-Lua-compatible dependency gate and panel
        # entry routing with deterministic Noctalia mocks, not real services.
        fixture = '''
local engine, python, cli, local_cli, source, version = "docker", true, true, false, "", "dwork 0.7.0"
local calls, refreshes, polls = {}, 0, 0
local workspaceNative, workspaceSample, workspaceCompatible, workspaceScan
local workspaceDefaultOpen, currentTab
local PREVIEW_ONLY = false
local KEY_PANEL_OPEN = "panel"
local function tr(key) return key end
local function getSnapshot() return {daemon=engine} end
local function quoteArgument(value) return "'" .. value .. "'" end
local function render() end
local function sendCommand(action) assert(action=="refresh") end
local function refreshWorkspaces() refreshes=refreshes+1 end
local function scanCandidates() end
local function pollWorkspaceNative() polls=polls+1 end
local noctalia = {
  commandExists=function(name) return name == "python3" and python or name == "dwork" and cli end,
  fileExists=function() return local_cli end,
  getConfig=function() return source end,
  getSetting=function() return true end,
  setUpdateInterval=function() end,
  state={set=function() end},
  runAsync=function(command, cb) table.insert(calls,command); cb({exitCode=0,stdout=version}); return true end,
}
''' + helper + '\n' + hook + '''
local function probe()
  local result, reason
  probeDwork(function(base) result=base end,function(err) reason=err end)
  return result, reason
end
assert(supportsDworkVersion("dwork 0.7.0"))
assert(supportsDworkVersion("dwork 1.0.0\\n"))
assert(not supportsDworkVersion("dwork 0.6.1"))
assert(not supportsDworkVersion("dwork 0.7.0-rc.1"))
assert(probe()=="dwork")
version="dwork 0.6.1"; local base,reason=probe(); assert(not base and reason=="workspaces.minimum_version")
version="dwork 0.7.0"
python=false; calls={}; base,reason=probe(); assert(not base and reason=="workspaces.python_required" and #calls==0)
onOpen(""); assert(currentTab=="stacks" and refreshes==0 and polls==0)
onOpen("containers"); assert(currentTab=="containers" and refreshes==0 and polls==0)
python=true; cli=false; calls={}; base,reason=probe(); assert(not base and reason=="workspaces.not_installed" and #calls==0)
onOpen(""); assert(currentTab=="stacks" and refreshes==0)
onOpen("images"); assert(currentTab=="images" and refreshes==0)
cli=true; engine="podman"; calls={}; base,reason=probe(); assert(not base and reason=="workspaces.docker_only" and #calls==0)
onOpen(""); assert(currentTab=="stacks" and refreshes==0)
onOpen("pods"); assert(currentTab=="pods" and refreshes==0)
engine="docker"; onOpen(""); assert(currentTab=="workspaces" and refreshes==1 and polls==1)
print("Optional dependency gate and stock entry routes passed")
'''
        result = subprocess.run(["luajit", "-"], input=fixture, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_manifest_declares_optional_tools_and_stock_daemon_does_not_use_them(self):
        import tomllib
        manifest = tomllib.loads((ROOT / "shipyard/plugin.toml").read_text())
        self.assertIn("dwork", manifest["dependencies"])
        self.assertIn("python3", manifest["dependencies"])
        # Stock daemon does not import either optional dependency.
        daemon = (ROOT / "shipyard/service.luau").read_text()
        self.assertNotIn("workspace_runner.py", daemon)
        self.assertNotIn("python3", daemon)

if __name__ == "__main__":
    unittest.main()
