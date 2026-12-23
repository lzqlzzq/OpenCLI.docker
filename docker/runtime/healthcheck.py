"""Report only operational status. Never print credentials or browser responses."""
import http.client
import json
import subprocess
import sys
import time
from pathlib import Path


ROOT = Path(__file__).resolve().parent


def probe(port, path, headers=None):
    connection = http.client.HTTPConnection("127.0.0.1", port, timeout=3)
    try:
        connection.request("GET", path, headers=headers or {})
        response = connection.getresponse()
        return response.status, response.read(65536)
    finally:
        connection.close()


def check_bridge(version):
    # A sleeping extension can reconnect after the first probe.
    for attempt in range(2):
        result = subprocess.run(["/usr/local/bin/opencli", "doctor"],
                                capture_output=True, timeout=35)
        doc = json.loads(result.stdout)
        data = doc.get("data") or {}
        if (not data.get("daemonRunning") or data.get("daemonStale")
                or data.get("cliVersion") != version or data.get("daemonVersion") != version):
            break
        if (not result.returncode and doc.get("ok") and data.get("extensionConnected")
                and (data.get("connectivity") or {}).get("ok")):
            return data
        if attempt == 0 and data.get("extensionConnected") is False:
            time.sleep(5)
            continue
        break
    raise RuntimeError("Check the unpacked bridge and run opencli doctor")


def check(bridge, root=ROOT):
    version = json.loads((root / "package.json").read_text())["dependencies"]["@jackwener/opencli"]
    chrome = (root / "chrome.version").read_text().strip()
    status, _ = probe(3000, "/")
    if status != 401:
        raise RuntimeError("Desktop must require authentication")
    status, data = probe(9222, "/json/version")
    if status != 200 or json.loads(data)["Browser"] != f"Chrome/{chrome}":
        raise RuntimeError("Unexpected CDP version")
    status, data = probe(19825, "/status", {"X-OpenCLI": "1"})
    if status != 200 or json.loads(data)["daemonVersion"] != version:
        raise RuntimeError("Unexpected daemon version")
    print(f"Desktop, Chrome CDP and OpenCLI {version} daemon are ready")
    if bridge:
        data = check_bridge(version)
        print("OpenCLI extension is connected")
        if data.get("extensionOutdated"):
            print("The bridge reports an upgrade is available")


if __name__ == "__main__":
    try:
        check(sys.argv[1:] == ["--bridge"])
    except RuntimeError as exc:
        sys.exit(str(exc))
    except (ValueError, KeyError, IndexError, AttributeError, TypeError, OSError, http.client.HTTPException, subprocess.TimeoutExpired):
        sys.exit("Service unavailable or unexpected health response")
