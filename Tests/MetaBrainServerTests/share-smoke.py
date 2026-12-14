"""Verify the authenticated loopback listener and the lifetime of its exclusive store lock."""

import http.client
import json
from pathlib import Path
import re
import secrets
import select
import subprocess
import sys
import tempfile


def check_share(daemon, client, root):
    store = root / "store.leveldb"
    token_file = root / "token"
    secret = secrets.token_hex(32)
    token_file.touch(mode=0o600)
    token_file.write_text(secret + "\n")
    share = [daemon, "share", "--store", store, "--token-file", token_file, "--port", "0"]
    direct = [client, "--store", store, "--no-server"]

    missing = subprocess.run(share, timeout=10, capture_output=True, text=True)
    assert missing.returncode and not store.exists() and secret not in missing.stderr
    subprocess.run([*direct, "init", "--empty"], check=True, capture_output=True, timeout=10)

    process = subprocess.Popen(share, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    try:
        assert select.select([process.stdout], [], [], 10)[0], "mbd share did not start"
        ready = re.fullmatch(r"mbd sharing on loopback http 127\.0\.0\.1:(\d+)", process.stdout.readline().strip())
        assert ready, "mbd share did not announce a loopback port"
        port = int(ready.group(1))

        def request(path, status, token=None, body=None, headers=None):
            connection = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
            fields = {"Accept": "application/json", **(headers or {})}
            if token:
                fields["Authorization"] = "Bearer " + token
            if body is not None:
                fields["Content-Type"] = "application/json"
                body = json.dumps(body)
            connection.request("GET" if body is None else "POST", path, body=body, headers=fields)
            response = connection.getresponse()
            payload = response.read().decode()
            connection.close()
            assert response.status == status and secret not in payload, (path, response.status)
            return json.loads(payload)

        request("/health", 401)
        request("/v1/version", 401, secrets.token_hex(32))
        assert request("/health", 200, secret)["service"] == "mbd"
        request("/v1/init", 403, secret, {})
        put = {"path": "/test", "body": "shared"}
        request("/v1/put", 403, secret, put, {"X-MetaBrain-Store-Path": "L290aGVy"})
        request("/v1/put", 200, secret, put)
        assert subprocess.run([*direct, "get", "/test"], capture_output=True, timeout=10).returncode
    finally:
        process.terminate()
        try:
            output, errors = process.communicate(timeout=10)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()
            raise
    assert process.returncode == 0 and secret not in output + errors
    result = subprocess.check_output([*direct, "get", "/test"], timeout=10)
    assert json.loads(result)["body"] == "shared"


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as folder:
        check_share(sys.argv[1], sys.argv[2], Path(folder))
