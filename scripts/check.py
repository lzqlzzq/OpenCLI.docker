"""Report only operational status. Never print credentials or browser responses."""
import http.client
import json
import subprocess
import sys
import time
from pathlib import Path


def check_listeners(tables, bridge):
    # Linux encodes addresses in /proc/net/tcp{,6} as native-endian 32-bit words.
    loopbacks = {"0100007F", "00000000000000000000000001000000"}
    expected = {3000, 3001, 8082, 9222}
    if bridge:
        expected.add(19825)
    found = set()
    for table in tables:
        for line in table.splitlines()[1:]:
            fields = line.split()
            if fields[3] != "0A":
                continue
            address, port_hex = fields[1].split(":")
            port = int(port_hex, 16)
            if port in expected or port == 19825:
                if address not in loopbacks:
                    raise RuntimeError(f"Unexpected non-loopback listener on port {port}")
                if address == "0100007F":
                    found.add(port)
    if expected - found:
        raise RuntimeError(f"Missing loopback listeners: {sorted(expected - found)}")


def probe(port, path):
    connection = http.client.HTTPConnection("127.0.0.1", port, timeout=3)
    try:
        connection.request("GET", path)
        response = connection.getresponse()
        return response.status, response.read(65536)
    finally:
        connection.close()


def check_bridge():
    # The first probe starts the daemon. A sleeping bridge can reconnect later.
    for attempt in range(2):
        result = subprocess.run(["/usr/local/bin/opencli", "doctor"],
                                capture_output=True, timeout=35)
        doc = json.loads(result.stdout)
        data = doc.get("data") or {}
        if (not data.get("daemonRunning") or data.get("daemonStale")
                or data.get("cliVersion") != "2.1.0" or data.get("daemonVersion") != "2.1.0"):
            break
        if (not result.returncode and doc.get("ok") and data.get("extensionConnected")
                and data.get("connectivity", {}).get("ok")):
            return data
        if attempt == 0 and data.get("extensionConnected") is False:
            time.sleep(5)
            continue
        break
    raise RuntimeError("Check the unpacked bridge and run opencli doctor")


def check(bridge):
    status, _ = probe(3000, "/")
    if status != 401:
        raise RuntimeError("Desktop must require authentication")
    status, data = probe(9222, "/json/version")
    if status != 200 or json.loads(data)["Browser"] != "Chrome/147.0.7727.116":
        raise RuntimeError("Unexpected CDP version")
    print("Desktop authentication and Chrome CDP are ready")
    if bridge:
        data = check_bridge()
        print("OpenCLI 2.1.0 daemon and extension are connected")
        if data.get("extensionOutdated"):
            print("The bridge reports an upgrade is available")
    tables = (Path("/proc/net/tcp"), Path("/proc/net/tcp6"))
    check_listeners((p.read_text() for p in tables if p.exists()), bridge)


if __name__ == "__main__":
    try:
        check(sys.argv[1:] == ["--bridge"])
    except RuntimeError as exc:
        sys.exit(str(exc))
    except (ValueError, KeyError, IndexError, AttributeError, TypeError, OSError, http.client.HTTPException, subprocess.TimeoutExpired):
        sys.exit("Service unavailable or unexpected health response")
