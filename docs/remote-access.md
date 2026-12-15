# Share one metaBrain database over HTTPS

Use `mbd share` on the machine that owns the database. A reverse proxy on
that machine terminates HTTPS. Explorer and `mb` only need the HTTPS origin
and a bearer token. Everyone with the token can read, edit and delete data
throughout this store. Share it only with trusted clients. There are no
per-user permissions.

## Start the server

Use metaBrain 1.8.0 or later. Back up the database and close any other process
that owns it, including a local daemon or Explorer using a direct lock. To try
this with a fresh example, run `mb --no-server --store "$store" init --empty`
on the server first, with an unused path.

On macOS or Linux, create a private directory and generate a new token once.
Keep it outside the database and outside source control. The following
example stops if the directory already exists.

```sh
store=/srv/metabrain/store.leveldb
private="$HOME/.config/metabrain/share"
(umask 077 && mkdir -p "$(dirname "$private")" && mkdir "$private" &&
  openssl rand -hex 32 > "$private/token")
mbd share --store "$store" --token-file "$private/token" --port 6375
```

The foreground process locks the existing database until it stops. It
binds only to `127.0.0.1` on port 6375 by default. Port 0 selects a free port
for testing. `mbd serve` on port 6374 is a separate local service. Never
expose that service through the proxy.

The token file contains 64 lowercase hexadecimal characters with an optional
final LF or CRLF. On macOS and Linux use a regular file with mode 0600 or
0400. Symlinks and group or other permissions are rejected. On Windows,
restrict the file's ACL to its intended user. Transfer the token to clients
over a private channel. Keep it out of command arguments, URLs, logs and
screenshots. To revoke access, stop the sharing daemon, replace the token,
restart it and update authorized clients.

## Configure HTTPS

For a host you control with working DNS and a trusted certificate, a Caddy
site can forward to the listener on the same machine.

```caddyfile
brain.example.com {
    reverse_proxy 127.0.0.1:6375 {
        transport http {
            versions 1.1
            keepalive off
        }
    }
}
```

Use a dedicated origin, forward the Authorization header, and keep request
headers and bodies out of logs. Forward fixed-length POST bodies with
`Content-Length`. The daemon rejects chunked transfer encoding and limits
the encoded body to 16 MiB. Keep access restricted to the intended network.
Each client must trust the certificate chain and the certificate must cover
the host. For a private domain, arrange DNS and trust with the operator.
Clients reject redirects, so use the final HTTPS origin directly.

## Connect from a client

In **MetaBrainExplorer 1.6.0**, choose **Database → Connect to Server…**,
enter the origin and paste the token without the word `Bearer` or a line
break. Explorer keeps the credential in the active session. Use **Close
Database** to disconnect.

For `mb`, copy the token into a private file on the client. Check that the
version response shows `server.reachable` as true before using the store.

```sh
origin=https://brain.example.com
token_file="$HOME/.config/metabrain/share/token"
mb --server "$origin" --token-file "$token_file" version --no-release-check
mb --server "$origin" --token-file "$token_file" tree /
```

For a sequence of commands, scope the pair to a subshell. This example
writes a new document to a disposable database, then edits version 1.

```sh
(
  export METABRAIN_REMOTE="$origin" METABRAIN_TOKEN_FILE="$token_file"
  mb put /notes/trial.md "First observation" --if-version 0
  mb get /notes/trial.md
  mb put /notes/trial.md "Second observation" --body-only --if-version 1
)
```

Use both flags together or both environment variables together. An explicit
server never inherits a token from the environment. `--no-server` selects
direct local access. A remote command ignores `METABRAIN_STORE`, rejects
`--store` and `init`, and never falls back to a local store. Input files,
dumps and original exports use the client filesystem. For reviewed wiki
operations, retain the server's store identity and path in the preview and
apply it through the same endpoint.

For Codex and Claude Code, [configure shared wikis on each client](skills.md#use-the-same-wikis-on-several-machines)
with `~/.metabrain/remote.metabrain`. This optional skill setting can select
different servers for a personal profile and a team wiki. It can also discover
canonical project roots on one opted-in server using the
[project catalog](../skills/metabrain-wiki-cli/references/remote.md#register-shared-projects).
The skills use the existing get and list requests for discovery. Ordinary CLI
selection and the local store are unchanged.

## API and recovery

Use a hostname, IPv4 address or bracketed IPv6 address with an optional port.
Only an optional trailing slash is allowed. Send `Authorization: Bearer <token>`
and `Accept: application/json` on every request, including `GET /health` and
`GET /v1/version`. POST the [existing API](../SERVER.md#feature-parity-endpoint-set)
with `Content-Type: application/json`. Omit `X-MetaBrain-Store-Path`.

| Result | Next step |
| --- | --- |
| 401 | Check the token with the operator and reconnect. |
| 403 | Remove the store selector or initialize the database locally before sharing it. |
| 409 | Reopen the current document, review the other edit and merge before saving against its version. |
| 413 | Reduce the encoded request size. |
| Timeout or interrupted write | Read back the state before trying again. A write may already have completed. |

To exercise a disposable store after `swift build`, put Caddy 2 and OpenSSL
on PATH and run `python3 Scripts/test-remote-access.py --bin-dir .build/debug`.
The script uses a temporary certificate and loopback ports. It checks the
API through Caddy and ensures that the CLI rejects untrusted TLS. The Linux
run also exercises trusted CLI requests with a process-local CA bundle
and may require `proot` when libcurl uses a fixed CA file.
