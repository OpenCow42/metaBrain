#!/usr/bin/env bash
set -euo pipefail

TMP_PARENT="${METABRAIN_TMPDIR:-}"
if [[ -z "$TMP_PARENT" ]]; then
    if [[ -d /private/tmp ]]; then
        TMP_PARENT=/private/tmp
    else
        TMP_PARENT=/tmp
    fi
fi
TMP_DIR="$(mktemp -d "$TMP_PARENT/metabrain-daemon.XXXXXX")"
serve_pid=""

cleanup() {
    if [[ -n "$serve_pid" ]] && kill -0 "$serve_pid" 2>/dev/null; then
        kill "$serve_pid" 2>/dev/null || true
        wait "$serve_pid" 2>/dev/null || true
    fi
    rm -rf "$TMP_DIR"
}
trap cleanup EXIT

daemon_bin="${METABRAIN_DAEMON_BIN:-}"
if [[ -z "${daemon_bin}" ]]; then
    daemon_bin="$(find .build -path '*/debug/mbd' ! -path '.build/coverage-*' -type f -perm -111 | head -n 1)"
fi
client_bin="${METABRAIN_CLIENT_BIN:-}"
if [[ -z "${client_bin}" ]]; then
    client_bin="$(find .build -path '*/debug/mb' ! -path '.build/coverage-*' -type f -perm -111 | head -n 1)"
fi

if [[ -z "${daemon_bin}" || ! -x "${daemon_bin}" ]]; then
    echo "Unable to locate mbd binary. Set METABRAIN_DAEMON_BIN or run swift build first." >&2
    exit 1
fi
if [[ -z "${client_bin}" || ! -x "${client_bin}" ]]; then
    echo "Unable to locate mb binary. Set METABRAIN_CLIENT_BIN or run swift build first." >&2
    exit 1
fi

"${daemon_bin}" | rg -q 'Run the metaBrain local daemon'

VERSION_JSON="$(METABRAIN_VERSION=9.8.7 "${daemon_bin}" version)"
if [[ "${VERSION_JSON}" != '{"currentTag":"9.8.7","releaseCheck":null,"server":null}' ]]; then
    echo "Expected daemon version JSON, got: ${VERSION_JSON}" >&2
    exit 1
fi

"${daemon_bin}" serve --help | rg -q -- '--maximum-concurrent-requests'
"${daemon_bin}" share --help | rg -q -- '--token-file'
python3 "$(dirname "$0")/share-smoke.py" "$daemon_bin" "$client_bin"
"${daemon_bin}" service print --help | rg -q -- '--user'
"${daemon_bin}" service install --help | rg -q -- '--now'
"${daemon_bin}" service start --help | rg -q -- '--user'
"${daemon_bin}" service stop --help | rg -q -- '--user'
"${daemon_bin}" service status --help | rg -q -- '--user'

config_path="$TMP_DIR/mbd.json"
cat >"$config_path" <<JSON
{"storePath":"$TMP_DIR/store.leveldb","socketPath":"$TMP_DIR/mbd.sock","logLevel":"error"}
JSON

SERVICE_FILE="$("${daemon_bin}" service print --user --config "$config_path")"
printf '%s\n' "$SERVICE_FILE" | rg -q 'mbd'
printf '%s\n' "$SERVICE_FILE" | rg -F -q -- '--config'
printf '%s\n' "$SERVICE_FILE" | rg -F -q "$config_path"

if "${daemon_bin}" service install 2>"$TMP_DIR/service-install-missing-user.err"; then
    echo "Expected service install without --user to fail" >&2
    exit 1
fi
rg -F -q 'only user service files are supported; pass --user' "$TMP_DIR/service-install-missing-user.err"

if "${daemon_bin}" service uninstall 2>"$TMP_DIR/service-uninstall-missing-user.err"; then
    echo "Expected service uninstall without --user to fail" >&2
    exit 1
fi
rg -F -q 'only user service files are supported; pass --user' "$TMP_DIR/service-uninstall-missing-user.err"

if "${daemon_bin}" service start 2>"$TMP_DIR/service-start-missing-user.err"; then
    echo "Expected service start without --user to fail" >&2
    exit 1
fi
rg -F -q 'only user service files are supported; pass --user' "$TMP_DIR/service-start-missing-user.err"

# Exercise real process dispatch using stand-ins for both platform service managers.
# The isolated PATH prevents a smoke test from touching any installed service.
python3 - "$daemon_bin" "$TMP_DIR" "$config_path" <<'PY'
import os
from pathlib import Path
import subprocess
import sys

daemon, scratch, config = sys.argv[1:]
scratch = Path(scratch)
commands = scratch / "service-bin"
commands.mkdir()
calls = scratch / "calls.log"
for manager in ["launchctl", "systemctl"]:
    executable = commands / manager
    executable.write_text("""#!/bin/sh
printf '%s\\n' "$*" >> "$SERVICE_TEST_CALLS"
case "$SERVICE_TEST_RESULT" in
  timeout) exec /bin/sleep 30 ;;
  fail) exit 7 ;;
esac
""")
    executable.chmod(0o755)
environment = dict(os.environ, PATH=str(commands), HOME=str(scratch / "service-dispatch"),
                   SERVICE_TEST_CALLS=str(calls))

def run(action, *args, outcome="ok"):
    result = subprocess.run([daemon, "service", action, *args], text=True, capture_output=True,
                            env=dict(environment, SERVICE_TEST_RESULT=outcome), timeout=25)
    return result

for action in ["stop", "status"]:
    result = run(action)
    assert result.returncode and "pass --user" in result.stderr, result
for action in ["install", "start", "status", "stop"]:
    arguments = ["--user", "--config", config, "--now"] if action == "install" else ["--user"]
    result = run(action, *arguments)
    assert result.returncode == 0, result
recorded = calls.read_text()
assert any(word in recorded for word in ["kickstart", "start --no-block"]), recorded
assert any(word in recorded for word in ["bootout", "disable --now"]), recorded
for outcome, message in [("fail", "exit code 7"), ("timeout", "timed out after 15 seconds")]:
    result = run("status", "--user", outcome=outcome)
    assert result.returncode and message in result.stderr, result
PY

if env -u HOME "${daemon_bin}" service install --user --config "$config_path" 2>"$TMP_DIR/service-install-missing-home.err"; then
    echo "Expected service install without HOME to fail" >&2
    exit 1
fi
rg -F -q 'service home directory cannot be empty' "$TMP_DIR/service-install-missing-home.err"

service_home="$TMP_DIR/home"
SERVICE_PATH="$(HOME="$service_home" "${daemon_bin}" service install --user --config "$config_path")"
if [[ ! -f "$SERVICE_PATH" ]]; then
    echo "Expected service install to write $SERVICE_PATH" >&2
    exit 1
fi
UNINSTALL_OUTPUT="$(HOME="$service_home" "${daemon_bin}" service uninstall --user)"
if [[ "$UNINSTALL_OUTPUT" != "$SERVICE_PATH" ]]; then
    echo "Expected service uninstall to print $SERVICE_PATH, got: $UNINSTALL_OUTPUT" >&2
    exit 1
fi

if "${daemon_bin}" serve --request-timeout-seconds 0 2>"$TMP_DIR/serve-invalid.err"; then
    echo "Expected invalid serve configuration to fail" >&2
    exit 1
fi
rg -F -q 'requestTimeoutSeconds must be greater than 0' "$TMP_DIR/serve-invalid.err"

socket_path="$TMP_DIR/serve.sock"
"${daemon_bin}" serve --store "$TMP_DIR/store.leveldb" --socket "$socket_path" --store-idle-timeout-seconds 0.05 --log-level error >"$TMP_DIR/serve.out" 2>"$TMP_DIR/serve.err" &
serve_pid="$!"

for _ in $(seq 1 200); do
    if [[ -S "$socket_path" ]]; then
        break
    fi
    if ! kill -0 "$serve_pid" 2>/dev/null; then
        echo "mbd serve exited early." >&2
        cat "$TMP_DIR/serve.out" >&2 || true
        cat "$TMP_DIR/serve.err" >&2 || true
        exit 1
    fi
    sleep 0.05
done

if [[ ! -S "$socket_path" ]]; then
    echo "mbd serve did not create unix socket." >&2
    cat "$TMP_DIR/serve.out" >&2 || true
    cat "$TMP_DIR/serve.err" >&2 || true
    exit 1
fi

HEALTH_RESPONSE="$(python3 - "$socket_path" <<'PY'
import socket
import sys

client = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
client.connect(sys.argv[1])
client.sendall(b"GET /health HTTP/1.1\r\nHost: localhost\r\n\r\n")
client.shutdown(socket.SHUT_WR)
chunks = []
while True:
    chunk = client.recv(4096)
    if not chunk:
        break
    chunks.append(chunk)
client.close()
sys.stdout.write(b"".join(chunks).decode("utf-8"))
PY
)"

printf '%s\n' "$HEALTH_RESPONSE" | rg -q 'HTTP/1.1 200 OK'
printf '%s\n' "$HEALTH_RESPONSE" | rg -F -q '{"service":"mbd","status":"ok","version":'

API_RESPONSE="$(python3 - "$socket_path" <<'PY'
import json
import socket
import sys

socket_path = sys.argv[1]

def request(method, path, body=None):
    payload = b"" if body is None else json.dumps(body, separators=(",", ":")).encode("utf-8")
    headers = [
        f"{method} {path} HTTP/1.1",
        "Host: localhost",
        f"Content-Length: {len(payload)}",
    ]
    if payload:
        headers.append("Content-Type: application/json")
    raw = ("\r\n".join(headers) + "\r\n\r\n").encode("utf-8") + payload
    client = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    client.connect(socket_path)
    client.sendall(raw)
    client.shutdown(socket.SHUT_WR)
    chunks = []
    while True:
        chunk = client.recv(4096)
        if not chunk:
            break
        chunks.append(chunk)
    client.close()
    return b"".join(chunks).decode("utf-8")

responses = [
    request("GET", "/v1/version"),
    request("POST", "/v1/init", {}),
    request("POST", "/v1/put", {"path": "/notes/today", "body": "daemon body", "title": "Today"}),
    request("POST", "/v1/get", {"reference": {"kind": "path", "value": "/notes/today"}, "trackingRead": False}),
    request("POST", "/v1/list", {"path": "/notes", "recursive": True}),
    request("POST", "/v1/tree", {"path": "/notes", "maxDepth": 1}),
    request("POST", "/v1/search", {"query": "daemon", "pathPrefix": "/notes", "limit": 5}),
    request("POST", "/v1/dump", {"path": "/notes", "versions": False}),
    request("POST", "/v1/versions", {"reference": {"kind": "path", "value": "/notes/today"}}),
    request("POST", "/v1/put", {"path": "/mutation/doc", "body": "old\nline\n"}),
    request("POST", "/v1/patch", {
        "reference": {"kind": "path", "value": "/mutation/doc"},
        "unifiedDiff": "--- a/doc\n+++ b/doc\n@@ -1,2 +1,2 @@\n-old\n+new\n line\n",
        "check": True,
    }),
    request("POST", "/v1/patch", {
        "reference": {"kind": "path", "value": "/mutation/doc"},
        "unifiedDiff": "--- a/doc\n+++ b/doc\n@@ -1,2 +1,2 @@\n-old\n+new\n line\n",
    }),
    request("POST", "/v1/move", {
        "reference": {"kind": "path", "value": "/mutation/doc"},
        "destinationPath": "/mutation/moved",
    }),
    request("POST", "/v1/remove-version", {
        "reference": {"kind": "path", "value": "/mutation/moved"},
        "sequence": 1,
    }),
    request("POST", "/v1/prune", {
        "reference": {"kind": "path", "value": "/mutation/moved"},
        "retention": {"kind": "keepLast", "count": 1},
    }),
    request("POST", "/v1/delete", {"reference": {"kind": "path", "value": "/mutation/moved"}}),
]
sys.stdout.write("\n---response---\n".join(responses))
PY
)"

printf '%s\n' "$API_RESPONSE" | rg -q 'HTTP/1.1 200 OK'
printf '%s\n' "$API_RESPONSE" | rg -F -q '"releaseCheck":null'
printf '%s\n' "$API_RESPONSE" | rg -F -q '"operation":"init"'
printf '%s\n' "$API_RESPONSE" | rg -F -q '"status":"created"'
printf '%s\n' "$API_RESPONSE" | rg -F -q '"body":"daemon body"'
printf '%s\n' "$API_RESPONSE" | rg -F -q '"hasChildren"'
printf '%s\n' "$API_RESPONSE" | rg -F -q '"kind":"root"'
printf '%s\n' "$API_RESPONSE" | rg -F -q '"snippet":"daemon body"'
printf '%s\n' "$API_RESPONSE" | rg -F -q '"bodyUTF8ByteCount":11'
printf '%s\n' "$API_RESPONSE" | rg -F -q '"sequence":1'
printf '%s\n' "$API_RESPONSE" | rg -F -q '"status":"applies"'
printf '%s\n' "$API_RESPONSE" | rg -F -q '"status":"patched"'
printf '%s\n' "$API_RESPONSE" | rg -F -q '"status":"moved"'
printf '%s\n' "$API_RESPONSE" | rg -F -q '"removed":true'
printf '%s\n' "$API_RESPONSE" | rg -F -q '"operation":"prune"'
printf '%s\n' "$API_RESPONSE" | rg -F -q '"deleted":true'

sleep 0.2
"${client_bin}" list --store "$TMP_DIR/store.leveldb" --no-server --format json >"$TMP_DIR/direct-after-idle.json"
rg -F -q '"name":"notes"' "$TMP_DIR/direct-after-idle.json"

kill "$serve_pid" 2>/dev/null || true
wait "$serve_pid" 2>/dev/null || true
serve_pid=""

loopback_config="$TMP_DIR/loopback.json"
cat >"$loopback_config" <<JSON
{"storePath":"$TMP_DIR/loopback.leveldb","loopbackHost":"127.0.0.1","loopbackPort":0,"logLevel":"info"}
JSON

"${daemon_bin}" serve --config "$loopback_config" >"$TMP_DIR/loopback.out" 2>"$TMP_DIR/loopback.err" &
serve_pid="$!"

loopback_port=""
for _ in $(seq 1 200); do
    if [[ -s "$TMP_DIR/loopback.out" ]]; then
        loopback_port="$(sed -n 's/^mbd serving on loopback http 127\.0\.0\.1:\([0-9][0-9]*\)$/\1/p' "$TMP_DIR/loopback.out" | head -n 1)"
        if [[ -n "$loopback_port" ]]; then
            break
        fi
    fi
    if ! kill -0 "$serve_pid" 2>/dev/null; then
        echo "loopback mbd serve exited early." >&2
        cat "$TMP_DIR/loopback.out" >&2 || true
        cat "$TMP_DIR/loopback.err" >&2 || true
        exit 1
    fi
    sleep 0.05
done

if [[ -z "$loopback_port" ]]; then
    echo "mbd serve did not report a loopback port." >&2
    cat "$TMP_DIR/loopback.out" >&2 || true
    cat "$TMP_DIR/loopback.err" >&2 || true
    exit 1
fi

LOOPBACK_RESPONSE="$(python3 - "$loopback_port" <<'PY'
import socket
import sys

client = socket.create_connection(("127.0.0.1", int(sys.argv[1])), timeout=5)
client.sendall(b"GET /health HTTP/1.1\r\nHost: localhost\r\n\r\n")
client.shutdown(socket.SHUT_WR)
chunks = []
while True:
    chunk = client.recv(4096)
    if not chunk:
        break
    chunks.append(chunk)
client.close()
sys.stdout.write(b"".join(chunks).decode("utf-8"))
PY
)"

printf '%s\n' "$LOOPBACK_RESPONSE" | rg -q 'HTTP/1.1 200 OK'
printf '%s\n' "$LOOPBACK_RESPONSE" | rg -F -q '{"service":"mbd","status":"ok","version":'

kill "$serve_pid" 2>/dev/null || true
wait "$serve_pid" 2>/dev/null || true
serve_pid=""
rg -F -q '"event":"request_started"' "$TMP_DIR/loopback.err"
rg -F -q '"event":"request_completed"' "$TMP_DIR/loopback.err"
