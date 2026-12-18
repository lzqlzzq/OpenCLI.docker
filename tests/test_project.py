"""Local checks use synthetic data. No Docker daemon or browser is required."""
import importlib.util
import json
from pathlib import Path
import re
import shutil
import stat
import subprocess
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("check", ROOT / "scripts/check.py")
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)


def table(ports, address="0100007F"):
    return "header\n" + "".join(f" 0: {address}:{p:04X} 0 0A\n" for p in ports)


class HealthTests(unittest.TestCase):
    def test_bridge_cold_start(self):
        def result(connected):
            data = dict(daemonRunning=True, extensionConnected=connected, daemonVersion="2.1.0",
                        cliVersion="2.1.0", connectivity={"ok": connected})
            return subprocess.CompletedProcess([], 0, json.dumps({"ok": True, "data": data}))

        with patch.object(check.time, "sleep") as pause, patch.object(subprocess, "run") as command:
            command.side_effect = [result(False), result(True)]
            self.assertTrue(check.check_bridge()["extensionConnected"])
            pause.assert_called_once_with(5)
            command.side_effect = [result(False), result(False)]
            with self.assertRaisesRegex(RuntimeError, "bridge"):
                check.check_bridge()
            self.assertEqual(command.call_count, 4)

    def test_base_and_bridge(self):
        base = table([3000, 3001, 8082, 9222])
        check.check_listeners([base], False)
        with self.assertRaisesRegex(RuntimeError, "19825"):
            check.check_listeners([base], True)
        check.check_listeners([base, table([19825]),
                               table([19825], "00000000000000000000000001000000")], True)

    def test_nonlocal_listener_rejected(self):
        good = table([3000, 3001, 8082, 9222, 19825])
        for addr in ("00000000", "0" * 32, "0100000A"):
            with self.subTest(addr=addr):
                with self.assertRaisesRegex(RuntimeError, "non-loopback"):
                    check.check_listeners([good, table([3000], addr)], False)
        check.check_listeners([good, table([5432], "00000000")], True)

    def test_desktop_requires_auth(self):
        with patch.object(check, "probe", return_value=(200, b"")):
            with self.assertRaisesRegex(RuntimeError, "require authentication"):
                check.check(False)

    def test_bridge_requires_matching_daemon_and_extension(self):
        for missing in ("daemonRunning", "extensionConnected", "daemonVersion", "connectivity"):
            data = dict(daemonRunning=True, extensionConnected=True, daemonVersion="2.1.0",
                        cliVersion="2.1.0", connectivity={"ok":True})
            del data[missing]
            with self.subTest(missing=missing), patch.object(check, "probe", side_effect=[
                    (401, b""), (200, b'{"Browser":"Chrome/147.0.7727.116"}')]), \
                    patch.object(subprocess, "run") as command:
                command.return_value.returncode = 0
                command.return_value.stdout = json.dumps({"ok": True, "data": data})
                with self.assertRaisesRegex(RuntimeError, "bridge"):
                    check.check(True)


class BuildTests(unittest.TestCase):
    def test_locked_dependencies(self):
        lock = json.loads((ROOT / "package-lock.json").read_text())["packages"]
        self.assertEqual(lock["node_modules/@jackwener/opencli"]["version"], "2.1.0")
        for name, item in lock.items():
            if name:
                self.assertTrue(item["resolved"].startswith("https://registry.npmjs.org/"))
                self.assertTrue(item["integrity"].startswith("sha512-"))

    def test_pinned_build_and_isolation(self):
        dockerfile = (ROOT / "Dockerfile").read_text()
        self.assertRegex(dockerfile, r"^FROM lscr.io/linuxserver/chrome:[^@]+@sha256:[a-f0-9]{64}\n")
        self.assertIn("npm ci --ignore-scripts", dockerfile)
        self.assertEqual(len(re.findall(r"[0-9a-f]{64}  .+?\s*' \| sha256sum -c", dockerfile)), 2)
        self.assertNotIn("COPY . ", dockerfile)
        self.assertEqual((ROOT / ".dockerignore").read_text().splitlines()[0], "**")
        self.assertNotIn("desktop.password", (ROOT / ".dockerignore").read_text())
        autostart = (ROOT / "scripts/autostart").read_text()
        self.assertIn("--remote-debugging-address=127.0.0.1", autostart)
        self.assertNotIn("--remote-allow-origins", autostart)

    def test_secret_initialization(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "scripts").mkdir()
            script = root / "scripts/init.sh"
            shutil.copy(ROOT / "scripts/init.sh", script)
            result = subprocess.run(["bash", script], check=True, capture_output=True)
            path = root / "desktop.password"
            before = path.read_bytes()
            self.assertRegex(before, rb"^[0-9a-f]{48}\n$")
            self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)
            self.assertNotIn(before.strip(), result.stdout + result.stderr)
            self.assertNotEqual(subprocess.run(["bash", script], capture_output=True).returncode, 0)
            self.assertEqual(path.read_bytes(), before)

    def test_shell_syntax(self):
        for name in ("autostart", "loopback.sh", "init.sh", "opencli", "entrypoint", "verify.sh"):
            path = ROOT / "scripts" / name
            subprocess.run(["bash", "-n", path], check=True)
            self.assertTrue(path.stat().st_mode & stat.S_IXUSR)

    def test_proxy_validation(self):
        # Run only the entrypoint's input checks, before secret handling or init.
        preflight = (ROOT / "scripts/entrypoint").read_text().split("PASSWORD=$(cat", 1)[0]
        for proxy, bypass, valid in (
            ("", "", True), ("", "localhost", False),
            ("socks5://proxy.example.org:1080", "localhost;*.example.org", True),
            ("https://proxy.example.org:8443", "", True),
            ("http://proxy.example.org:0", "", False),
            ("http://proxy.example.org:99999", "", False),
            ("http://name@proxy.example.org:80", "", False),
            ("http://host:80 --extra", "", False),
        ):
            with self.subTest(proxy=proxy, bypass=bypass):
                env = dict(CUSTOM_USER="test", CHROME_PROXY_SERVER=proxy,
                           CHROME_PROXY_BYPASS_LIST=bypass)
                result = subprocess.run(["bash", "-c", preflight], env=env, capture_output=True)
                self.assertEqual(result.returncode, 0 if valid else 64, result.stderr)

    @unittest.skipUnless(shutil.which("docker"), "Docker Compose CLI unavailable")
    def test_compose(self):
        result = subprocess.check_output(["docker", "compose", "config", "--format", "json"],
                                         cwd=ROOT, text=True)
        config = json.loads(result)
        chrome = config["services"]["chrome"]
        self.assertEqual(chrome["network_mode"], "host")
        self.assertFalse(chrome.get("privileged"))
        self.assertFalse(chrome.get("ports"))
        self.assertNotIn("PASSWORD", chrome["environment"])
        self.assertEqual(chrome["secrets"][0]["source"], "desktop_password")
        self.assertEqual([(m["type"], m["target"]) for m in chrome["volumes"]],
                         [("volume", "/config")])


if __name__ == "__main__":
    unittest.main()
