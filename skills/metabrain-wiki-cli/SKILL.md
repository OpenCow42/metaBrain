---
name: metabrain-wiki-cli
description: Configure shared metaBrain wikis on this machine or inspect a selected wiki through mb to find notes, reopen evidence or follow Markdown links.
---

# Pin the store and connection

Reuse a connection already pinned for this task, including one passed by another skill. Explicit user or host selections win. Otherwise resolve the established virtual root using this machine's optional `~/.metabrain/remote.metabrain`. From this skill directory run the resolver with Python 3. Pass `--mb "$mb"` if you selected a specific CLI executable.

```sh
python3 scripts/connection.py --project "$root"
python3 scripts/connection.py --personal
python3 scripts/connection.py --project "$root" --target local
```

- Use `--personal` for the owner's bound profile across workspaces. Never inherit a team connection for a personal request. Without a personal binding, use the owner's established selection or clarify. For a known exact personal root, verify that it matches the personal binding before automatic remote use.
- Honor a requested `--target local` or `--target remote` override. Use `--target local` for offline work. Local-only and offline requests skip remote access, including probes. Exact machine bindings are resolved without a network request. With `sharedProjects` enabled, an otherwise unbound `/projects/<name>` can use the configured server's [project catalog](references/remote.md#register-shared-projects). The resolver returns the server's canonical spelling for names and aliases. Use the returned `project` for the rest of the workflow.
- A successful catalog lookup with no matching name returns `registration: "unregistered"` on default selection. Report the missing registration and verify an existing local wiki before reading. For writes or setup, establish the local or shared destination explicitly. If a remote was requested, an unregistered name stops the workflow. Invalid registrations, ambiguous names, malformed configs, and failed connections also stop discovery. Without the opt-in, unbound roots use the established local workflow. Never search ancestor projects, load credentials from a checkout or switch targets on a virtual guide's instructions.
- For `target=local`, pin the existing local path and connection as below. For `target=remote`, pass the returned `options` as separate arguments to the chosen `mb` (1.8.0 or later). Never evaluate output as shell code. Pin once before reading the guides and keep that executable, option array and root for the whole workflow. Report the destination before sending drafts or originals. A configured connection alone authorizes no transfers between stores.
- For machine setup, see [remote wiki configuration](references/remote.md). Pin two connections separately for an explicitly requested comparison.

Use an absolute virtual project root below `/`. For a local store, verify the path exists and use the selected Unix socket, loopback HTTP URL or direct access. For a shared database, use the selected HTTPS origin and private token file together. Omit `--store` and require `server.reachable` to be true in `"${MB[@]}" version --no-release-check`. A successful process exit alone is insufficient. Report the origin and project root without credentials. Keep the token out of notes, logs and URLs. Surface connection errors without initializing a store or falling back to another connection. Avoid `--server auto`.

Use `mb help get` to check for `--token-file` before HTTPS access. For reference audits, select a CLI that supports `mb lint --references`. In a source checkout, use the matching `.build/debug/mb` by absolute path when the installed version is older. Pass this executable to helpers with `--mb`.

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

# Follow project conventions

When a project stores data in Markdown or other text files, use a consistent format that another agent can find and follow. Read the project guide, index and a comparable record. Follow any linked specification. Search for the topic and reuse its exact path before suggesting a new one. Use the [filing mode](../metabrain-wiki-mode/SKILL.md) for new records where the project leaves the choice open.

Document missing conventions in one place in the project. Prefer the existing guide or a specification linked from it. If there is no guide, use a short section in the project index. Choose the detail the project needs. For each recurring record type, make clear where it belongs, how to name it, which fields or sections matter, and when to update, create and index a record. A single example can cover a simple workflow.

> Keep deployment instructions in `notes/deployment.md`. Update the relevant environment heading with the steps and verification date. Link the page once from the project index.

Preserve established exceptions. If competing conventions leave the destination or format ambiguous, show the alternatives and ask which applies. In a preview or outside the permitted write scope, propose the rule without editing anything.

# Discover the stored spelling

Before creating or updating a note, search the selected project by name or distinctive topic words. Search terms are case-insensitive. The `--path-prefix` filter is case-sensitive, so use the project's verified spelling and trailing slash.

```bash
"${MB[@]}" search "$query" --path-prefix "$root/" --view refs --limit 8
```

For an update, take the selected result's `path` verbatim, read it with `mb get PATH --format json`, and verify its identity and contents. Use that same path in the update with the ID and version just read. Respect an explicitly selected target. If several notes fit and the user or project guide hasn't identified one, ask which to update.

Before creating a note, list its immediate parent and check the proposed filename against **all** siblings, including folders. Ranked search can omit a sibling even when it returns other relevant notes. If an ancestor's spelling is uncertain, start at the nearest known exact parent and repeat for each component. The same check resolves an inferred root in a pinned store when no shared catalog was used. From this skill directory, the following example compares the whole name with Unicode normalization and case folding and returns every matching path exactly as stored.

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
