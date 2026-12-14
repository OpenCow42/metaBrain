# Optional remote wikis on this machine

Use the user's home file `~/.metabrain/remote.metabrain` only. It is UTF-8 JSON. Create or edit it on a machine setup request, preserving unrelated settings. Keep the local `store.leveldb` and daemon as they are. Enabling a root selects a connection for subsequent skill requests. It does not publish existing notes, enable maintenance or change ordinary CLI commands.

Start with the [example file](../assets/remote.metabrain.example). Replace the sample origins and token paths. Keep only the selected profiles and exact wiki roots. Each entry under `projects` names a key in `remotes`. For example, `"/projects/atlas": {"remote": "team"}` uses that profile by default.

Each server owns one database. All token holders can access **every** wiki in it. Use a private database for personal preferences unless the owner explicitly intends to share them with everyone on that server. Use the final HTTPS origin and a private token file outside the checkout. Obtain the file from the operator over a private channel. On Unix use a regular file with mode 0600 or 0400. Restrict its ACL on Windows. The agent needs only the path. Never print, copy into JSON, or ask for the token in chat.

`personal` is optional and identifies a single exact owner root. Only entries in `projects` enable remote use. Keys are exact case-sensitive wiki roots, valid in both stores. An entry defaults to remote. Set `"default":"local"` to keep the remote available on demand, or remove that entry to disable it. Explicitly pinned host settings take precedence. Update any conflicting host instructions only if requested.

Resolve each selected root using [the CLI skill](../SKILL.md). For a new binding, check the selected server with the returned options and `version --no-release-check`. Require `server.reachable` to be true. Read the selected guides, verify the expected root and owner, and report any mismatch before use. A missing wiki needs a setup request. Never initialize a local replacement for an unreachable server.
