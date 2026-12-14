---
name: metabrain-wiki-cli
description: Inspect a selected metaBrain wiki through mb. Use to list project notes, find evidence, reopen retained passages, or follow Markdown links.
---

# Pin the store and connection

Pin the selected connection and absolute virtual project root below `/` for the whole task. For a local store, verify the path exists and use the selected Unix socket, loopback HTTP URL or direct access. For a shared database, use the selected HTTPS origin and private token file together. Omit `--store` and check `server.reachable` with `"${MB[@]}" version --no-release-check`. Report the origin and project root without credentials. Keep the token out of notes, logs and URLs. Surface connection errors without initializing a store or falling back to another connection. Avoid `--server auto`.

For reference audits, select a CLI that supports `mb lint --references`. In a source checkout, the matching built executable is `.build/debug/mb`. Keep the selected executable for inspection, apply, and verification.

Examples use a shell array for the common options. Fill in the actual values:

```bash
MB=(mb --store "$store" --no-server)
# For an explicitly chosen local daemon, use this array instead:
# MB=(mb --store "$store" --server "$endpoint")
# For an explicitly chosen shared database:
# MB=(mb --server "$origin" --token-file "$token_file")
"${MB[@]}" get /AGENTS.md --format json
# Resolve an inferred root as described below before using it.
"${MB[@]}" get "$root/AGENTS.md" --format json
"${MB[@]}" get "$root/_wiki/config.json" --format json
"${MB[@]}" list "$root" --recursive --format json
```

Normalize separators and reject dot segments in the virtual root. Read both virtual guides when present and load the config body when available. Distinguish an optional document missing from a failed connection. These commands work on projects before setup. Use `mb help COMMAND` without the store and connection flags for local command help.

## Diagnose a loopback connection error in Codex

Codex's command sandbox can block loopback HTTP even while `mbd` is
listening. If `mb` reports `socket operation failed: connect` for the pinned
loopback endpoint, use Codex's normal approval flow to run a read-only probe
outside the sandbox.

```sh
mb version --server "$endpoint" --no-release-check --format json
```

When `server.reachable` is `true`, compare the CLI and daemon `currentTag`
values and retry the original read through the approved execution path with
the same store and endpoint. If approval is unavailable or the probe still
fails, report the connection result and whether the document lookup was
verified.

# Discover the stored spelling

Before creating or updating a note, search the selected project by name or distinctive topic words. Search terms are case-insensitive. The `--path-prefix` filter is case-sensitive, so use the project's verified spelling and trailing slash.

```bash
"${MB[@]}" search "$query" --path-prefix "$root/" --view refs --limit 8
```

For an update, take the selected result's `path` verbatim, read it with `mb get PATH --format json`, and verify its identity and contents. Use that same path in the update with the ID and version just read. Respect an explicitly selected target. If several notes fit and the user or project guide hasn't identified one, ask which to update.

Before creating a note, list its immediate parent and check the proposed filename against **all** siblings, including folders. Ranked search can omit a sibling even when it returns other relevant notes. If an ancestor's spelling is uncertain, start at the nearest known exact parent and repeat for each component. The same check resolves an inferred project root before the scoped search. From this skill directory, the following example compares the whole name by Unicode case folding and returns every matching path exactly as stored.

```bash
set -o pipefail
"${MB[@]}" list /projects --format json | python3 scripts/case-matches.py -- MetaBrain
```

- One match supplies the spelling for an inferred name. Continue from that path for the next component. For an existing note, read it and check that it is the intended destination before proposing an edit.
- With multiple matches, use an exact path already selected by the user or project guide. Otherwise show the matching paths and ask which to use, even if the agent's guess matches one exactly.
- With zero matches after a successful listing, the remaining components can be proposed as new. A distinct case variant is also possible when the user deliberately requests it. Surface listing errors before proceeding.

Once the destination is selected, use its exact spelling for reads, writes, links, and search prefixes. For fixed wiki paths such as `_wiki/config.json`, report an existing differently spelled entry as a setup conflict.

# Inspect evidence and links

```bash
"${MB[@]}" search 'offline storage' --path-prefix "$root/" --view evidence --limit 8
"${MB[@]}" get --ref "$ref"
"${MB[@]}" get --ref "$ref" --context section
"${MB[@]}" get --id "$document_id" --format json
"${MB[@]}" links "$path" --format json
"${MB[@]}" links "$path" --incoming --format json
"${MB[@]}" lint "$root" --references --format json
```

Filter to the exact root's descendants. Check returned paths against the project boundary before using a hit. Use `--view refs` to shortlist documents, and `--view evidence` for passages. Match the ID of an explicit or discovered `ref` to an in-project row from the scoped listing before reopening it. Check the returned path too before quoting. Read section context separately because it can widen the returned reference. A versioned reference reads the retained passage, while `--id` without a version reads the current document after a move. Report unavailable citations and inspect a link's resolved target before reading it. Links can lead outside the project. Ask before expanding scope. Read-only inspection does not update notes, navigation, or the operation log.

Inspect `referenceChecks` for `storeDocument`, `storePassage`, `retainedEvidence`, and `externalURL`. For explicitly requested live checks, run `mb lint ROOT --check-external --format json` with the pinned options. Interpret `externalChecks` as reachability results. Captured origins and recorded evidence remain historical records.

For wiki mutations, use the [reviewed write workflow](references/reviewed-write.md).
