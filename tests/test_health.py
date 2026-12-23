"""Exercise readiness without a running desktop or a real browser profile."""
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

from docker.runtime import healthcheck as health


class HealthTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        (self.root / "package.json").write_text('{"dependencies":{"@jackwener/opencli":"3.4.5"}}')
        (self.root / "chrome.version").write_text("123.4.5.6\n")
        self.responses = [(401, b""), (200, b'{"Browser":"Chrome/123.4.5.6"}'),
                          (200, b'{"daemonVersion":"3.4.5","extensionConnected":false}')]

    def test_basic_check_does_not_require_bridge(self):
        with patch.object(health, "probe", side_effect=self.responses) as probe:
            health.check(False, self.root)
            probe.assert_called_with(19825, "/status", {"X-OpenCLI": "1"})

    def test_reject_unexpected_services(self):
        for index, response, message in [(0, (200, b""), "authentication"),
                                         (1, (200, b'{"Browser":"unexpected"}'), "CDP"),
                                         (2, (200, b'{"daemonVersion":"0"}'), "daemon")]:
            with self.subTest(index=index):
                responses = self.responses.copy()
                responses[index] = response
                with patch.object(health, "probe", side_effect=responses), self.assertRaisesRegex(RuntimeError, message):
                    health.check(False, self.root)

    @staticmethod
    def doctor(**overrides):
        data = dict(daemonRunning=True, extensionConnected=True, daemonVersion="3.4.5",
                    cliVersion="3.4.5", connectivity={"ok": True})
        data.update(overrides)
        return subprocess.CompletedProcess([], 0, json.dumps({"ok": True, "data": data}))

    def test_bridge_reconnects_once(self):
        offline = self.doctor(extensionConnected=False)
        with patch.object(health.time, "sleep") as pause, patch.object(subprocess, "run") as command:
            command.side_effect = [offline, self.doctor(), offline, offline]
            with patch.object(health, "probe", side_effect=self.responses):
                health.check(True, self.root)
            pause.assert_called_once_with(5)
            with self.assertRaisesRegex(RuntimeError, "bridge"):
                health.check_bridge("3.4.5")
            self.assertEqual(command.call_count, 4)

    def test_reject_stale_or_incomplete_bridge(self):
        for field in ("daemonRunning", "daemonVersion", "cliVersion", "extensionConnected", "connectivity"):
            with self.subTest(field=field), patch.object(subprocess, "run", return_value=self.doctor(**{field: None})):
                with self.assertRaisesRegex(RuntimeError, "bridge"):
                    health.check_bridge("3.4.5")
