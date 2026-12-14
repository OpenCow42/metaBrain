#!/usr/bin/env python3
"""Exercise mbd share through loopback Caddy with a disposable store and TLS identity.

Run after swift build. Requires Caddy 2 and OpenSSL 1.1.1+ on PATH.
Linux additionally tests trusted mb requests using a process-local CA bundle
(install proot if the system curl library hardcodes the bundle path).
"""

import argparse
import base64
import contextlib
import http.client
import json
import os
from pathlib import Path
import secrets
import select
import shutil
import socket
import ssl
import subprocess
import sys
import tempfile
import time


HOST = "127.0.0.1"
NOTE = "/notes/remote.md"


@contextlib.contextmanager
def running(command, **options):
    with subprocess.Popen(command, stderr=subprocess.DEVNULL, stdout=subprocess.PIPE, **options) as child:
        try:
            yield child
        finally:
            child.terminate()
            try:
                child.wait(timeout=5)
            except subprocess.TimeoutExpired:
                child.kill()
                child.wait()


def certificate(work, env):
    # Caddy reads a supplied cert and key. Never ask it to install a root.
    subprocess.run([
        "openssl", "req", "-x509", "-nodes", "-newkey", "rsa:2048", "-days", "1",
        "-subj", f"/CN={HOST}", "-addext", f"subjectAltName=IP:{HOST}",
        "-keyout", "server.key", "-out", "server.pem",
    ], check=True, cwd=work, env=env, stderr=subprocess.DEVNULL)
    return work / "server.pem"


@contextlib.contextmanager
def proxy(work, env, server, trust):
    with socket.socket() as available:
        available.bind((HOST, 0))
        port = available.getsockname()[1]
    (work / "Caddyfile").write_text(f"""{{
    admin off
    auto_https off
    default_sni {HOST}
}}
https://{HOST}:{port} {{
    bind {HOST}
    tls server.pem server.key
    reverse_proxy {server} {{
        transport http {{
            versions 1.1
            keepalive off
        }}
    }}
}}
""")
    with running(["caddy", "run", "--config", "Caddyfile"], cwd=work, env=env) as caddy:
        for _ in range(100):
            if caddy.poll() is not None:
                raise RuntimeError("Caddy exited before accepting HTTPS requests")
            try:
                with socket.create_connection((HOST, port), timeout=2) as connection:
                    trust.wrap_socket(connection, server_hostname=HOST).close()
                break
            except ConnectionRefusedError:
                time.sleep(0.05)
        else:
            raise TimeoutError("Caddy did not start")
        yield port


def exercise(work, binaries):
    env = {key: os.environ[key] for key in ("PATH", "LD_LIBRARY_PATH") if key in os.environ}
    env.update(HOME=str(work), XDG_DATA_HOME=str(work), XDG_CONFIG_HOME=str(work), NO_PROXY=HOST)
    store = work / "store.leveldb"
    token_file = work / "token"
    token = secrets.token_hex(32)
    token_file.write_text(token + "\n")
    local = [binaries / "mb", "--no-server", "--store", store]
    shared = [binaries / "mbd", "share", "--store", store, "--token-file", token_file, "--port", "0"]

    def cli(command, *, environment=env, success=True):
        result = subprocess.run(command, cwd=work, env=environment, timeout=40, capture_output=True, text=True)
        if token in result.stdout + result.stderr:
            raise AssertionError("CLI disclosed the bearer token")
        if success is not None and (result.returncode == 0) != success:
            raise AssertionError(f"Unexpected exit {result.returncode} for {command}: {result.stderr}")
        return result

    cert = certificate(work, env)
    trust = ssl.create_default_context(cafile=str(cert))
    cli([*local, "init", "--empty"])
    cli([*local, "put", NOTE, "original", "--tag", "retained"])
    with running(shared, cwd=work, env=env) as daemon:
        if not select.select([daemon.stdout], [], [], 10)[0]:
            raise TimeoutError("mbd did not start")
        server = daemon.stdout.readline().decode().strip().split(" ")[-1]
        if not server.startswith(HOST + ":") or not server.split(":")[1].isdigit():
            raise RuntimeError("Expected mbd share to announce a loopback port")

        with proxy(work, env, server, trust) as port:
            def request(path, payload=None, *, auth=token, extra=None, status=200):
                headers = {"Accept": "application/json", **(extra or {})}
                if auth:
                    headers["Authorization"] = "Bearer " + auth
                if payload is not None:
                    headers["Content-Type"] = "application/json"
                with contextlib.closing(http.client.HTTPSConnection(HOST, port, context=trust, timeout=10)) as conn:
                    if payload is None:
                        conn.request("GET", path, headers=headers)
                    else:
                        conn.request("POST", path, json.dumps(payload), headers)
                    response = conn.getresponse()
                    body = response.read().decode()
                    if response.status != status:
                        raise AssertionError(f"{path} expected {status}, got {response.status}")
                    if token in body or (status == 401 and "original" in body):
                        raise AssertionError("Response disclosed protected data")
                    return json.loads(body)

            get = {"reference": {"kind": "path", "value": NOTE}, "trackingRead": False}
            for path, data in [("/health", None), ("/v1/version", None), ("/v1/get", get)]:
                request(path, data, auth=None, status=401)
                request(path, data, auth=secrets.token_hex(32), status=401)
            if request("/health")["service"] != "mbd":
                raise AssertionError("Unexpected upstream")
            request("/v1/version")
            request("/v1/init", {}, status=403)
            override = base64.b64encode(os.fsencode(work / "other.leveldb")).decode()
            request("/v1/get", get, extra={"X-MetaBrain-Store-Path": override}, status=403)
            before = request("/v1/get", get)
            if (before["body"], before["version"]) != ("original", 1):
                raise AssertionError("Initial CLI write missing")
            print("Verified HTTPS health, version, authentication and store isolation")

            origin = f"https://{HOST}:{port}"
            mb = [binaries / "mb"]
            options = ["--server", origin, "--token-file", token_file]
            rejection = cli([*mb, *options, "get", NOTE], success=False)
            if "certificate" not in rejection.stderr.lower():
                raise AssertionError(f"Expected a TLS error from mb, got {rejection.stderr}")
            print("Verified rejection of untrusted HTTPS by mb")
            edit = {"document": {"path": NOTE, "body": "winner"}, "bodyOnly": True, "ifVersion": 1}
            if sys.platform.startswith("linux"):
                # libcurl builds with an explicit bundle path can ignore SSL_CERT_FILE.
                # proot maps that path only for this process and its descendants.
                trusted = dict(env, SSL_CERT_FILE=str(cert), CURL_CA_BUNDLE=str(cert))
                read = cli([*mb, *options, "get", NOTE], environment=trusted, success=None)
                if read.returncode and shutil.which("proot"):
                    mb = ["proot", "-b", f"{cert}:/etc/ssl/certs/ca-certificates.crt", *mb]
                    read = cli([*mb, *options, "get", NOTE], environment=trusted)
                if read.returncode or json.loads(read.stdout)["body"] != "original":
                    raise AssertionError("Trusted CLI read failed. Install proot if curl requires a fixed CA path.")
                trusted.update(METABRAIN_REMOTE=origin, METABRAIN_TOKEN_FILE=str(token_file))
                version = cli([*mb, "version", "--no-release-check"], environment=trusted)
                if not json.loads(version.stdout)["server"]["reachable"]:
                    raise AssertionError("Remote CLI version probe failed")
                cli([*mb, "put", NOTE, "winner", "--body-only", "--if-version", "1"], environment=trusted)
                stale = cli([*mb, "put", NOTE, "stale", "--body-only", "--if-version", "1"],
                            environment=trusted, success=False)
                if "409" not in stale.stderr:
                    raise AssertionError("CLI did not report the expected conflict")
                print("Verified trusted CLI flags, environment, version, read, guarded edit and conflict")
            else:
                request("/v1/put-conditional", edit)
            edit["document"]["body"] = "stale"
            request("/v1/put-conditional", edit, status=409)
            latest = request("/v1/get", get)
            if (latest["body"], latest["version"], latest["tags"]) != ("winner", 2, ["retained"]):
                raise AssertionError("Stale write changed the document or metadata")
        cli([binaries / "mb", *options, "put", NOTE, "disconnected"], success=False)
        if (work / ".metabrain/store.leveldb").exists() or (work / "other.leveldb").exists():
            raise AssertionError("Unexpected local store creation")
    if json.loads(cli([*local, "get", NOTE]).stdout)["body"] != "winner":
        raise AssertionError("Remote write was not durable")
    print("Verified HTTP 409, metadata retention, disconnect behavior and durable local readback")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bin-dir", type=Path, default=Path(".build/debug"))
    args = parser.parse_args()
    os.umask(0o077)
    with tempfile.TemporaryDirectory() as directory:
        exercise(Path(directory).resolve(), args.bin_dir.resolve())
