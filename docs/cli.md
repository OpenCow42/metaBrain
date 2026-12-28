# Work with notes

Use `mb` to save a note, find it by its contents, and revisit earlier versions.
Start with the [quickstart](../README.md#quickstart) or see [installation](install.md).

## Choose a store

To use a [shared HTTPS database](remote-access.md), pass
`--server https://brain.example.com --token-file ~/.config/metabrain/share/token`
or set `METABRAIN_REMOTE` and `METABRAIN_TOKEN_FILE` together. The server
selects the database. Omit `--store`. A failed request ends the remote
operation without opening a local database.

Local store commands use the first applicable location in this order:

1. The explicit `--store <path>` option, which can appear before or after the
   subcommand.
2. The `METABRAIN_STORE` environment variable, when set to a nonempty path.
3. The nearest initialized `.metabrain/store.leveldb`, starting in the current
   directory and walking up its ancestors.
4. The current directory's `.metabrain/store.leveldb` when discovery finds no store.

Relative paths are resolved from the current directory. `mb init` and `mb put`
can create a store at the selected location. Other store-backed commands require
an existing store and report the selected location when it is missing.

`mb init` creates `/AGENTS.md` as the first document in a new store. This is a
virtual document inside the selected store. The repository's [AGENTS.md](../AGENTS.md)
is for contributors to metaBrain itself. Run `mb init --empty` to start
with zero documents. Reopening a store preserves its contents. A command such
as `mb put` that creates a store implicitly only writes the requested document.
Use `mb ensure-guide` to install the current default in any existing store
missing `/AGENTS.md`. Concurrent calls create a single version. If the guide
already exists, the command preserves its ID, body, and history. Read it with
`mb get /AGENTS.md`. The `mb(1)` manual also points to that store-specific guide.

The default guide asks agents to follow and document [project conventions](skills.md#keep-text-formats-and-paths-consistent)
for Markdown and other text records. To adopt this guidance in an existing
guide, review and edit that document explicitly.

## Write and browse notes

Record a date, the decision or finding, and where it came from. Tags and metadata
make it easier to find later. Use a descriptive virtual path and leave
credentials and transient logs outside shared notes.

```sh
mb put /tasks/release-checklist.md "Verify the build and update the release notes." --tag release --meta status=active --if-version 0
mb list /tasks --recursive --dates
mb tree --max-depth 2
mb search "verify the build" --tag release --meta status=active
mb get /tasks/release-checklist.md
```

## Edit with a version check

Read the note and its version before updating it. Use `--body-file` for a body
you have saved locally.

Use `--if-version` when another writer may change the document between a read
and a write. Version 0 creates the document only if the path is free.
`--body-only` replaces just the body of an existing document and preserves its
title, tags, metadata, references, retention policy, and Markdown opt-in. Omit
those options when using `--body-only`. Ordinary `put` replaces the document's
title, tags, metadata, and references with the values supplied in the request.

```bash
mb put /notes/today "First draft" --if-version 0 --tag planning
mb get /notes/today
printf '%s\n' "Revised draft" > revision.md
mb put /notes/today --body-file revision.md --body-only --if-version 1
```

The note is now at version 2. A different edit still expecting version 1
would fail.

The JSON and JSONL outputs report `created`, `updated`, or `unchanged` and the
current version. An identical write returns `unchanged` without adding a
version when the version check matches, or on an exact retry when the current
version is one higher than `--if-version`. Other version mismatches fail and
report the expected and current versions. Read the current document and
reapply your change using its current version. Guarded and body-only writes require a
daemon that supports them, or direct access with `mb --no-server`.

For a focused edit, save a unified diff for the current body as `change.diff`,
then check it before applying it.

```bash
mb patch /tasks/release-checklist.md --patch-file change.diff --check
mb patch /tasks/release-checklist.md --patch-file change.diff
```

## Export notes and manage history

Export a subtree as JSONL, optionally with UTF-8 body files:

```bash
mb dump /tasks --output-dir ./metabrain-dump
```

Dumped body files preserve document path extensions. Extensionless JSON object
or array bodies are written with `.json`; other extensionless bodies use `.md`.
A dump uses one snapshot of the subtree, including history requested with
`--versions`. A concurrent move or edit is visible on the next dump if it
committed after the snapshot was taken.

Inspect history and prune retained versions:

```bash
mb versions /tasks/release-checklist.md
mb prune /tasks/release-checklist.md --keep-last 5
```

## Use exact virtual paths

Virtual paths compare by exact UTF-8 spelling, including case and Unicode
normalization. `/Notes/Today` and `/notes/today` can name different notes.

Search for the topic first and use the exact path and version returned for an
existing note. Before creating a note or folder, list its immediate parent
with `mb list /projects --format json`, for example. Compare full names
ignoring case and use the returned spelling when there is a single match.
If several names match, choose the intended path before writing.

Use a document ID reference for relationships that should survive a move.
The ID stays stable, while a stored path reference keeps its original value.
See [Markdown citations](evidence.md#markdown-citations) for links in note bodies.

## Command reference

Run `mb --help` to list the commands, and use `mb help search` or
`mb man search` for an individual command. The full manual is available
through `mb man` and in [mb(1)](../man/mb.1). For multi-note writes and
original-file capture, see [CLI wiki operations](wiki-operations.md).
