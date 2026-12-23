"""Offline checks for image inputs and resolved Compose configuration."""
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
RUNTIME = ROOT / "docker/runtime"


class BuildTests(unittest.TestCase):
    def test_locked_dependencies(self):
        lock = json.loads((ROOT / "package-lock.json").read_text())["packages"]
        manifest = json.loads((ROOT / "package.json").read_text())
        self.assertEqual(lock[""]["dependencies"], manifest["dependencies"])
        self.assertEqual(lock["node_modules/@jackwener/opencli"]["version"],
                         manifest["dependencies"]["@jackwener/opencli"])
        for name, item in lock.items():
            if name:
                self.assertTrue(item["resolved"].startswith("https://registry.npmjs.org/"))
                self.assertTrue(item["integrity"].startswith("sha512-"))

    def test_pinned_build_and_isolation(self):
        dockerfile = (ROOT / "Dockerfile").read_text()
        for image in ("node", "lscr.io/linuxserver/chrome"):
            self.assertRegex(dockerfile, rf"(?m)^FROM {re.escape(image)}:[^@\s]+@sha256:[a-f0-9]{{64}}\b")
        self.assertIn("npm ci --ignore-scripts", dockerfile)
        config = json.loads((ROOT / "renovate.json").read_text())
        pattern = config["customManagers"][0]["matchStrings"][0].replace("(?<", "(?P<")
        self.assertRegex(dockerfile, pattern)
        self.assertIn("sha256sum -c -", dockerfile)
        self.assertNotIn("COPY . ", dockerfile)
        self.assertEqual((ROOT / ".dockerignore").read_text().splitlines()[0], "**")
        self.assertNotIn("desktop.password", (ROOT / ".dockerignore").read_text())
        autostart = (RUNTIME / "autostart").read_text()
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
        for path in [*RUNTIME.glob("*"), *ROOT.glob("scripts/*.sh")]:
            if not path.is_file() or path.suffix in {".py", ".mjs"}:
                continue
            subprocess.run(["bash", "-n", path], check=True)
            self.assertTrue(path.stat().st_mode & stat.S_IXUSR)

    def test_proxy_validation(self):
        # Run only the entrypoint's input checks, before secret handling or init.
        preflight = (RUNTIME / "entrypoint").read_text().split("PASSWORD=$(cat", 1)[0]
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
    def test_compose_image(self):
        for override in ("", "openclid:local", "docker.io/lzqlzzzq/openclid:1.2.3"):
            with self.subTest(override=override):
                result = subprocess.check_output(
                    ["docker", "compose", "config", "--format", "json"], cwd=ROOT, text=True,
                    env=dict(os.environ, OPENCLID_IMAGE=override))
                chrome = json.loads(result)["services"]["chrome"]
                self.assertNotIn("build", chrome)
                self.assertEqual(chrome["image"], override or "docker.io/lzqlzzzq/openclid:latest")
                self.assertEqual(chrome["platform"], "linux/amd64")

    @unittest.skipUnless(shutil.which("docker"), "Docker Compose CLI unavailable")
    def test_compose(self):
        for address in ("", "192.0.2.1", "0.0.0.0"):
            with self.subTest(address=address):
                result = subprocess.check_output(
                    ["docker", "compose", "config", "--format", "json"], cwd=ROOT, text=True,
                    env=dict(os.environ, BIND_ADDRESS=address))
                services = json.loads(result)["services"]
                chrome, proxy = services["chrome"], services["proxy"]
                self.assertNotEqual(chrome.get("network_mode"), "host")
                self.assertEqual(proxy["network_mode"], "service:chrome")
                self.assertTrue(proxy["depends_on"]["chrome"]["restart"])
                self.assertRegex(proxy["image"], r"^haproxy:.+@sha256:[a-f0-9]{64}$")
                self.assertFalse(proxy.get("ports"))
                ports = {(p["host_ip"], int(p["published"]), p["target"]) for p in chrome["ports"]}
                expected = [(3000, 3000), (3001, 3001), (9222, 19222), (19825, 29825)]
                self.assertEqual(ports, {(address or "127.0.0.1", a, b) for a, b in expected})
                self.assertFalse(chrome.get("privileged"))
                self.assertNotIn("PASSWORD", chrome["environment"])
                self.assertEqual(chrome["secrets"][0]["source"], "desktop_password")
                self.assertEqual([(m["type"], m["target"]) for m in chrome["volumes"]],
                                 [("volume", "/config")])
