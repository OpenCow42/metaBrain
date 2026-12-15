# Complexity Notes

This document estimates the big-O behavior of the core methods behind each
`metabrain` CLI command as implemented today. It is meant to guide users and
contributors toward the calls that can become expensive as a store grows.

## Notation

- `N`: number of stored documents.
- `A`: number of virtual tree entries, including directories and documents.
- `B`: size of the current document body being read or written.
- `B_old`: size of the previous body for an updated document.
- `B_version`: size of one retained version snapshot body.
- `B_store`: total decoded bytes in current document records.
- `C`: number of current chunks for a document.
- `C_old`: number of previous chunks for an updated document.
- `T`: number of distinct indexed terms in a document or query context.
- `Q`: number of distinct query terms.
- `P`: total body-chunk and title/path document postings scanned for the query terms.
- `P_patch`: size of a unified diff patch.
- `M`: number of unique matching document/chunk candidates before `--limit`.
- `D_match`: number of candidate documents loaded for a search.
- `K_limit`: maximum number of results requested by `--limit`.
- `D_limit`: number of distinct documents in the retained results.
- `P_fields`: total title/path field posting keys generated during backfill.
- `G`: number of tag and metadata filters on a search query.
- `F`: total tag and metadata filter postings scanned.
- `B_match`: total text bytes decoded or tokenized while scoring search candidates.
- `J_recall`: total encoded bytes processed while measuring recall citations and fitting passage drafts.
- `C_match`: total current chunk records scanned while scoring matched candidates.
- `R`: number of references on a document.
- `E`: number of reference edges scanned for linked-document or backlink output.
- `V`: number of versions for one document.
- `H`: total encoded body/snapshot bytes across one document's versions.
- `L`: number of virtual tree entries on the new and old path branches touched
  by one write.
- `D`: total path segments processed while maintaining or traversing tree records.
- `D_rebuild`: total path component work to derive tree entries for all current documents.
- `A_legacy`: number of old tree entries processed during a layout upgrade.
- `K`: number of direct children listed for one virtual directory.
- `D_dump`: number of current documents selected by one dump path.
- `H_dump`: total body bytes emitted by a dump operation, including expanded
  retained versions when requested.
- `S`: total number of LevelDB keys in the store.
- `X`: number of keys matched by one LevelDB prefix scan.
- `X_tree`: total `doc/path` descendant keys scanned while maintaining affected
  tree branch entries.
- `P_delete`: number of version keys deleted by a prune or explicit document
  delete operation.
- `K_delete`: number of document, chunk, index, reference, backlink, and tree
  keys cleaned up by one explicit document delete.

LevelDB stores keys in sorted order and exposes efficient seek/iterator scans.
Point lookups are not truly `O(1)`: they are usually small with cache and Bloom
filters, but they still depend on memtable/table lookup state, block cache, and
the number of sorted-table levels/files that must be consulted. Prefix scans
seek to the first prefix key and then call `Next()` until the prefix no longer
matches, so they are best thought of as `O(seek(S) + X)` logical LevelDB work
plus the Swift wrapper's copying, decoding, materialization, and any extra
sorting done by `MetaBrainStore`.

The checked LevelDB behavior comes from the vendored dependency and upstream
LevelDB docs:

- `MetaBrainStoreDatabase.scanEncodedPrefix` creates an iterator, seeks to the prefix,
  copies every matching key and value into an array, and then returns it.
  `scanEncodedPrefixKeys` avoids value reads when callers only need keys.
- An untracked current-document get, dump, or search pins one LevelDB
  sequence for the duration of the request. Taking the snapshot does not scan
  the store. A long-running read can delay compaction's reclamation of older
  values that are still visible at that sequence.
- LevelDB documents `WriteBatch` as atomic and useful for bulk updates, but the
  batch itself still stores every edit before the write is submitted.
- LevelDB block cache stores uncompressed blocks, and bulk reads should consider
  `fill_cache = false` so large scans do not evict hotter cached data.
- Bloom filters reduce unnecessary disk reads for point `Get()` calls, but they
  do not make broad prefix scans cheap.
- LevelDB is an LSM store: writes first land in the log/memtable, later flush to
  sorted tables, and may be rewritten by compaction. Large values and repeated
  delete/reinsert churn can therefore cause write and space amplification.

Primary references: [LevelDB usage docs](https://github.com/google/leveldb/blob/main/doc/index.md),
[LevelDB implementation notes](https://github.com/google/leveldb/blob/main/doc/impl.md),
and [LevelDB options](https://github.com/google/leveldb/blob/main/include/leveldb/options.h).

## CLI Command Summary

| CLI command | Core methods | Estimated complexity | Notes |
| --- | --- | --- | --- |
| `metabrain` / `help` | ArgumentParser help generation, `commandHelpMessage` | `O(1)` relative to store size | Does not open or scan the store. |
| `version` | `MetaBrainVersion.currentSoftwareTag`, optional local daemon probe, optional GitHub latest release request | `O(1)` relative to store size | Does not open the store. By default it performs one short local daemon version probe; with the default release check, it also performs one bounded HTTP request to GitHub's latest release API. |
| `init` | `MetaBrainStore.initialize`, `writeNewDocument` | `O(1)` relative to documents, plus LevelDB open/recovery work | Writes a fixed-size guide when creating a store, unless `--empty` is set. Existing stores require no document scan. |
| `put` new document | `writeDocument`, `writeNewDocument`, `writeDocumentBatch` | `O(B + T + R + L * seek(S) + X_tree + D)` | Body chunking now advances indices incrementally. Tree maintenance touches only the new path branch instead of rebuilding the whole tree index. |
| `put` existing document | `writeDocument`, `writeDocumentUpdate`, `writeDocumentBatch`, retention helpers | `O(B + B_old + T + T_old + R + R_old + V log V + H + L * seek(S) + X_tree + D)` | Changed writes update indexes and retained versions. Identical writes and version conflicts return after reading the current document and comparing any relevant fields. |
| `patch` | `checkDocumentPatch`/`patchDocument`, unified diff parsing, `writeDocumentUpdate`, `writeDocumentBatch`, retention helpers | `O(P_patch + B_old + B + T + T_old + R + R_old + V log V + H + L * seek(S) + X_tree + D)` for writes; `O(P_patch + B_old)` for `--check` | Patch is partial at the CLI layer, but writes still store a full next document snapshot and rebuild current chunks/indexes. |
| `move` | `moveDocument`, `writeDocumentUpdate`, `writeDocumentBatch`, retention helpers | `O(B + B_old + T + T_old + R + R_old + V log V + H + L * seek(S) + X_tree + D)` | Resolves an existing document, preserves its stable ID and content fields, writes a new path alias, removes the old path alias, and updates affected tree branches. |
| `get` | `getDocument`, `documentID(for:)`, `documentRecord(id:)`, `printDocument` | `O(seek(S) + B)` | Decoding and printing the stored document body dominate once the point lookup succeeds. |
| `get --version` | `getDocument(_:version:)`, document reference resolution, version lookup | `O(seek(S) + B_version)` | Point-reads one retained version and prints its snapshot. |
| `lint` | `lint`, path and citation indexes, optional backlink scans | See [Markdown properties and citations](#markdown-properties-and-citations) | Scans scoped source documents and resolves their links against the store. |
| `list` non-recursive | `listDirectory`, `childTreeEntries`, `formatListEntry` | `O(seek(S) + K log K)` | Scans one tree prefix, decodes child records, sorts by display path, and prints them. |
| `list --recursive` | `listDirectory`, `flattenedTreeEntries`, `childTreeEntries` | `O(A * seek(S) + A log A)` typical, with extra recursive array-copy overhead | Walks directories with many separate prefix scans and materializes the whole subtree. `--directories-only` filters output but still traverses descendants. |
| `tree` | `tree`, `flattenedTreeEntries`, `printTree` | `O(A * seek(S) + A log A)` typical for an unbounded tree | `--max-depth 0` is `O(1)`. Larger depths scan and materialize the requested subtree, then group and sort for printing. |
| `dump` current | `dump`, `listDirectory`, `getDocument`, optional `DocumentDumpFileWriter.write` | `O(A * seek(S) + D_dump * B + H_dump)` for the requested subtree | Includes the exact path document plus descendant documents, emits JSONL, and optionally writes UTF-8 body copies. |
| `dump --versions` | `dump`, `versionRecords`, optional `DocumentDumpFileWriter.write` | `O(A * seek(S) + D_dump * (seek(S) + V log V + H) + H_dump)` | Selects current documents by path, then scans retained full-snapshot versions for each selected document. |
| `preview` | Untracked `getDocument`, wiki format parser, optional project `dump` | See [preview](#preview) | A project scan starts only after parsing a valid saved-view definition. |
| `search` | `search`, filter and term postings, `searchChunks`, ranking, optional edge scans | `O((Q + G + D_match + D_limit) * seek(S) + Q log Q + F log F + P + B_match + C_match + M * (Q + K_limit) + E)` | Uses corpus IDF and saturated field-weighted frequencies. The limit bounds retained candidates and reference enrichment. |
| `recall` | `recall`, ranked document traversal, passage drafting, JSON budget selection | `O((Q + G + D_match) * seek(S) + Q log Q + F log F + P + B_match + C_match + M * Q + M log M + D_match log D_match + J_recall)` | Selects distinct documents from the matched pool and fits their citations to a serialized byte budget. |
| `versions` | `listVersions`, `versionRecords` | `O(seek(S) + V log V + H)` | Scans, decodes, sorts, and prints every full-snapshot version for the document. |
| `prune` | `prune`, `pruneVersions`, `versionRecords`, retention helpers | `O(seek(S) + V log V + H + P_delete)` | Scans and decodes all versions before deciding which version keys to delete. |
| `delete` | `deleteDocument`, `deleteDocumentRecord`, cleanup helpers | `O((C + R + E + L) * seek(S) + T + V + H + X_tree + P_delete + K_delete)` | Resolves one explicit document, checks retained version envelopes for compatible mutation, then cleans current chunks, lexical/tag/metadata indexes, references/backlinks, retained versions, and affected tree entries. |
| `remove-version` | `removeVersion(_:sequence:)` | `O(seek(S) + B + B_version)` | Resolves one document and decodes the target version envelope before deleting it. Rejects the current version. |

The first tree read or document mutation that updates the tree checks the
layout marker once per open store. An older store without the marker incurs a
one-time `O(N * seek(S) + B_store + D_rebuild + A_legacy)` rebuild. It scans
document keys, decodes one current document at a time, and compares the rebuilt
tree with the existing tree. The rebuild materializes the document keys and
tree entries, then applies edits and the marker together in one batch. Later
operations on the same open store reuse the completed check. A reopened store
with the marker needs one point lookup to skip the rebuild.

The first search or document mutation on an older store checks the title/path
index layout. The one-time backfill costs
`O(N * seek(S) + B_store + P_fields)`, including decoding current documents
and tokenizing their titles and paths. The field postings, corpus count,
and layout marker are written together. The initialized store updates field
postings and the count alongside each affected document write batch and
reads the count with a point lookup at search time.

## Current Complex Calls To Treat Carefully

For a project operation with N documents, inspect reads N path aliases and current records and hashes the serialized proposal. Apply performs the per-document chunk, posting, retention, and reference work of the corresponding puts. It combines their affected tree branches and citation candidates, including pending links to newly introduced names. Memory includes the proposed bodies and encoded record edits until the single batch commits. Replaying the identical preview verifies its digest and reads one receipt without rebuilding the affected indexes.

An inspection with citation checking parses the proposed and previous Markdown bodies, looks up resolution candidates, and reads target revisions for the affected occurrences. A legacy store without the current citation index needs a read-only catalog of document headers. Checking dependent references visits project documents when an existing body, Markdown setting, or retention changes. Apply recomputes the check before committing. The inventory includes the selected passage text. CLI-only live auditing deduplicates fragment-free HTTP(S) URLs and runs a bounded sequence of probes outside the store lock. Lint adds retained revision reads for in-note evidence references.

An inspection containing claims prepares the proposed document versions and retention decisions. For each evidence relationship it resolves a retained revision and the current source, extracts the cited passage, and compares it with the live passage. Work includes decoding the referenced document bodies and parsing Markdown for block selectors. High-risk acceptance groups eligible evidence by source document ID and compares reporting groups and original digests across sources. After digest computation, the pair check takes expected linear time and space in the number of supporting items. Scoped lint adds this evidence work for the owners it visits, including plain notes with claims.

Source staging and verified export each process O(B) bytes for an original of B bytes. Finalization streams the stored chunks to hash the complete file. The client and store each hold a bounded chunk buffer and O(C) digests for C chunks during staging. A daemon transfer uses O(C) requests, with each binary chunk limited to 1 MiB before base64 encoding. Each chunk request resolves the retained note revision. The store caches one verified manifest per handle. Interleaved exports of different originals can evict it and repeat O(C) manifest decoding. Notes containing the same original contribute separate provenance records and share its content-addressed storage.


- `put` builds one large in-memory `WriteBatch` for document, version, chunk,
  term, metadata, reference, tree, and prune edits. LevelDB applies it
  atomically, but the batch size, WAL write, memtable pressure, and later
  compactions all grow with the number and size of edits.
- `put` stores large bodies multiple times: current document record, full
  version snapshot, and current chunk records. LevelDB then writes those values
  to its log and later sorted tables, with further rewrites during compaction.
- `put` with retention on a long-lived document scans and decodes the document's
  full version history. Because versions are full snapshots, large historical
  bodies make this cost closer to `O(H)` than just `O(V)`.
- `patch` avoids sending a whole replacement body through the CLI, but after the
  diff applies in memory it uses the same full-snapshot update path as `put`.
  One-line patches to large documents are therefore still large-document writes.
- Tree updates are branch-local now, but each affected branch entry still checks
  descendant document paths. Very deep paths or broad descendant sets can still
  make writes more expensive than the document body alone.
- `search` scans body and field postings for every distinct query term and scores
  every eligible candidate. Common terms can be expensive even with a small
  `--limit`.
- Prefix scans still materialize arrays. Key-only scans no longer copy values,
  and bulk scans use `fillCache = false`, but very broad scans still allocate
  memory proportional to the scan result.
- `search --include-linked-documents` and `search --include-backlinks` add
  reference prefix scans per matched document. This is useful context, but it
  can compound the cost of broad searches with many matched documents.
- `tree` and `list --recursive` materialize entire subtrees in memory. They are
  fine for small stores, but large or deeply nested stores should prefer bounded
  paths or `tree --max-depth`.
- `versions` and `prune` decode every version snapshot for the target document.
  Large bodies plus many versions are the worst case.
- `delete` is intentionally explicit, but it can still issue a broad cleanup for
  one document: current chunks and indexes, references and backlinks, retained
  version envelopes, and virtual tree branch entries are all removed or
  refreshed.
- `remove-version` is a point deletion after document resolution. It is cheap
  compared with pruning, but it decodes the target snapshot for format checks
  and cannot remove the current version.

## Command Details

### Shared project discovery in the skills

Exact machine bindings and explicit local requests need no server probe. An
eligible inferred project on an opted-in client reads one catalog document.
Matching validates the catalog and builds a name map in linear time and space
in the size of its project and alias names. A catalog match without an exact
machine override then lists the immediate children of `/projects` and reads the
selected wiki config.

### `version`

`version` resolves the current CLI tag from `METABRAIN_VERSION` or the bundled
release version. It does not open the document store. By default it also makes a
short `/v1/version` probe to `http://127.0.0.1:6374` so the command can report
whether the default local daemon is reachable and, if reachable, which version
it is running. `--server <socket-or-url>` queries a specific daemon endpoint,
and `--no-server` disables the probe.

By default, it also fetches GitHub's latest release endpoint once with a bounded
timeout and compares semantic release tags. Passing `--no-release-check` keeps
the command entirely local. Complexity is `O(1)` relative to store size.

`mbd version` uses the same shared version source and JSON envelope, but does
not perform the GitHub release check. It is also `O(1)` relative to store size
and does not open the store.

### `mbd share` and HTTPS clients

The sharing listener opens one existing database at startup and retains
its handle. Each request scans the bounded headers for authorization and
store selectors and compares a fixed-size token. Requests use the existing
store operations without a registry lookup or an additional store scan.
The CLI reads at most 67 token-file bytes, skips local discovery and sends
JSON over HTTPS. Transport cost scales with request and response bytes,
plus connection setup and network latency. The request body limit is 16 MiB.

### `mbd serve`

The daemon server opens a foreground HTTP/1.1 listener over a Unix socket by
default, or loopback HTTP when explicitly configured. It validates
configuration, creates a store registry, applies request size limits, and routes
`GET /health` without touching the document store. Startup is `O(1)` relative
to store size.

Per health request, parsing, validation, routing, and JSON response encoding are
`O(H_req + B_req + B_resp)`, where request and response sizes are bounded by
the configured limits. A single limiter applies bounded queued admission after
socket parsing. Queued requests retain their socket and parsed request until
a permit is available. Routing runs asynchronously, and socket reads and writes
run on blocking I/O workers. Shutdown waits for accepted requests through the
response write. Store-backed routes use the daemon-owned
`MetaBrainStoreRegistry`. Each acquisition looks up the physical directory identity
and uses an expected `O(1)` registry lookup. Aliases share one store actor and
one idle timer. An acquisition that overlaps teardown waits for native close
and then checks the directory identity again. Unrelated stores can continue
serving requests while it waits.

`GET /v1/version` reports local daemon version metadata and does not perform
the GitHub release check. `POST /v1/init` opens the selected store through
the registry and follows the same creation rules as CLI `init`. Both are
`O(1)` relative to documents, plus any LevelDB open/recovery work for `init`.

`POST /v1/put` delegates to `MetaBrainStore.putDocument(_:)`; its complexity
matches the core write path for creating or replacing one document and its
indexes. `POST /v1/get` delegates to `MetaBrainStore.getDocument(_:trackingRead:)`;
with tracking reads enabled it follows the core read-metadata mutation path,
and with tracking disabled it follows the non-mutating lookup path.

`POST /v1/get-version` point-reads a retained snapshot after resolving its
document identity. `POST /v1/recall` uses the same document and byte limits
as the CLI and reserves one byte for the CLI's final line feed. Both paths
use existing-only store opens.

`POST /v1/list`, `POST /v1/tree`, `POST /v1/search`, `POST /v1/dump`, and
`POST /v1/versions` delegate to the corresponding `MetaBrainStore` read
methods. Their complexity matches the core scan/search/dump/version listing
behavior described for the CLI commands below, plus bounded HTTP decode and
JSON encode overhead. The daemon dump endpoint returns JSON bodies but does not
write server-side output directories.

`POST /v1/patch`, `POST /v1/move`, `POST /v1/prune`, `POST /v1/delete`, and
`POST /v1/remove-version` delegate to the same core mutation methods used by
the CLI. Their store complexity therefore matches the corresponding command
rows below, plus bounded HTTP request decoding and response encoding. Patch
requests carry the diff body directly in JSON, so the daemon never reads a
server-side patch file for this endpoint.

### Daemon-backed CLI and auto probe

The CLI resolves `--store` or `METABRAIN_STORE` in O(1) filesystem operations.
Otherwise, it checks for an initialized `.metabrain/store.leveldb` in the
current directory and along its ancestor chain, with O(h) marker checks for
directory depth h. The selected path is used for both direct and daemon-backed
commands. Only `init` and `put` permit creating the selected store. Existing-only
opens check the LevelDB marker before opening the database. The client performs
the same marker check before sending an existing-only command to a daemon, so
older daemon versions cannot create a store for that command.

Store-backed `mb` commands make a short `/health` probe to
`http://127.0.0.1:6374` by default. A healthy response selects daemon-backed
execution. Connection refusal, timeout, or an invalid health payload falls
back to direct LevelDB access. `--no-server` selects direct access and
`--server <socket-or-url>` selects a daemon endpoint.

The probe is O(1) bounded local I/O. In daemon-backed mode the CLI validates
command-line options, performs client-side file work, and sends compact JSON
over the Unix socket or loopback HTTP endpoint with the resolved store path in
request metadata. The matching `/v1/...` handler delegates to `MetaBrainCore`
and the CLI formats the response locally. The daemon registry owns active
LevelDB handles and reuses them until they go idle.

### `init`

`init` opens the store through `StoreOptions.withOpenStore()` and
`MetaBrainStore.init(url:options:)`.

Complexity is `O(1)` with respect to stored documents. It may still do filesystem
work to create the parent directory and LevelDB work to open or recover the
database.

### `put`

`put` validates and parses CLI input, reads a body argument or UTF-8 body file,
then calls `MetaBrainStore.writeDocument(_:ifVersion:bodyOnly:)`. A conditional
write checks the current revision and applies any change in one serialized
operation. `--body-only` reads the existing document and preserves its title,
tags, metadata, references, and retention policy.

Matching writes return after comparing the effective input with the decoded
current record. They skip chunking, version scans, and access-counter
updates. This costs `O(seek(S) + B_old + B)` for the record and body comparison,
plus comparisons of the other supplied fields. A version conflict that cannot
be an immediate retry skips the input comparison.
When a matching write includes path references, it also resolves their current
targets and scans existing outbound edges. The lookup and scan add
`O((R + 1) * seek(S) + E log E)`. Any changed forward and backlink keys are
updated together in a batch.

For a new document, the main work is:

- build and encode the document record and full-snapshot version: `O(B)`;
- chunk the body by advancing from the previous `String.Index`: `O(B)`;
- tokenize chunks and create term/tag/metadata/reference index keys:
  `O(B + T + R)`;
- update affected virtual tree branch records:
  `O(L * seek(S) + X_tree + D)`;
- write all records in one LevelDB batch. The foreground batch write is linear
  in encoded edit bytes, then LevelDB may later rewrite those bytes during
  flushes and compactions.

For an existing document, add:

- read the previous document record: `O(B_old)`;
- scan and decode previous current chunks to remove stale term indexes:
  `O(C_old log C_old + B_old + T_old)`;
- scan stale outbound reference keys and remove matching inbound keys:
  `O(R_old log R_old)`;
- if retention applies, scan/decode/sort versions:
  `O(V log V + H)`.

### `patch`

`patch` reads a unified diff from a UTF-8 file or stdin, resolves the target
document, applies the diff to the current body in memory, and then either stops
for `--check` or calls `MetaBrainStore.patchDocument(_:)`.

For `--check`, the main work is:

- read and parse the patch: `O(P_patch)`;
- decode the current document body and match hunk context/removals:
  `O(B_old + P_patch)`.

For a write, add the same existing-document update cost as `put`: the patched
body becomes the next full snapshot, current chunks and indexes are rebuilt, and
retention may scan historical full-snapshot versions. This intentionally keeps
version reads and pruning simple while making tiny patches to large documents
cost about the same as whole-body updates.

### `get`

`get` resolves a path or ID with `getDocument(_:)`, decodes the stored document,
and prints it. Complexity is `O(seek(S) + B)` because outputting the body
dominates once the point lookup succeeds.

`get --version` resolves the current path or ID and reads the known version key
directly, without scanning history or updating read metadata. The body decode
and output are `O(B_version)` in addition to point lookups.

### `move`

`move` resolves an existing path or ID with `moveDocument(_:to:)`, then writes a
new full-snapshot version with the same document ID, body, title, tags,
metadata, and stored references at the destination path. It fails when the
source document is missing and does not upsert. Moving to the current path is a
no-op.

Like other full-document updates, a real move rewrites current chunks and
indexes, removes the old path alias, writes the new path alias, updates only the
affected old/new virtual tree branches, stores a retained version according to
the document's retention policy, and may prune historical versions. Complexity
is the same shape as an existing-document `put`:
`O(B + B_old + T + T_old + R + R_old + V log V + H + L * seek(S) + X_tree + D)`.

Stable document ID references remain valid across a move because the document ID
is preserved. Stored path references are not rewritten automatically; if a
source document stores a path reference to the old location, that value remains
old until that source document is explicitly rewritten.

### `list`

`list` without `--recursive` calls `childTreeEntries(of:)`, which scans the tree
keys for one parent path, decodes them, sorts them, and formats output:
`O(seek(S) + K log K)`.

`list --recursive` calls `flattenedTreeEntries(...)`, recursively scans each
directory below the requested root, materializes all matching entries, and then
prints them. The typical cost is `O(A * seek(S) + A log A)` for the requested
subtree, plus extra array-copy overhead from recursive `entries += ...`
concatenation. All of these scans currently use the default LevelDB read option
that fills the block cache.

### `tree`

`tree` shares the same recursive traversal as `list --recursive`, then groups
entries by parent and sorts siblings while printing the ASCII tree.

Unbounded `tree` is typically `O(A * seek(S) + A log A)` for the requested
subtree. `tree --max-depth 0` returns before scanning children and is `O(1)`.

### `dump`

`dump` selects the exact document at the requested path when present, recursively
walks descendant tree entries, filters virtual directories out of the result,
sorts selected current documents by path, and emits one JSON object per line.

Current-only dumping decodes each selected current document and writes its body
to stdout as JSONL, plus optional UTF-8 file copies under `--output-dir`. Its
cost is dominated by tree traversal and emitted body bytes:
`O(A * seek(S) + D_dump * B + H_dump)` for the requested subtree.

`dump --versions` keeps the same current-document selection phase, then scans
and decodes retained full-snapshot versions for every selected document. This
adds `O(D_dump * (seek(S) + V log V + H))`, and the final stdout/file output
cost grows with all emitted version bodies.

### `preview`

The command verifies project scope before store access. A stored definition uses
one untracked point lookup and current record decode, `O(seek(S) + B)`. A draft
reads one local file. Canvas preview parses and encodes the board with no
project traversal. A valid saved view loads current documents with the project
subtree dump, sorts the scoped candidates by path once, and projects their
properties. Each view can test up to `D_dump` candidates, and JSON output
grows with the projected cells. Both modes use the existing read paths in
direct and daemon connections.

### `search`

`search` calls `MetaBrainStore.search(_:)`.

The main work is:

- tokenize and sort the distinct query terms;
- scan tag and metadata filter indexes and intersect allowed document IDs:
  `O(G * seek(S) + F log F)`;
- scan body-term and title/path-term prefixes and union distinct document IDs
  per term for inverse document frequency: `O(Q * seek(S) + P)`;
- load matching current documents and their chunks. Body matches scan the
  current chunks once per document. Field-only matches read at most two chunks
  to return the first passage and its neighbor:
  `O(D_match * seek(S) + B_match + C_match)`;
- count query terms in the candidate passages in one tokenization pass per
  passage and score with saturated field frequencies and corpus IDF. Ranking
  evaluates each query term for the document and each returned passage:
  `O((D_match + M) * Q)` after tokenization;
- find adjacent context chunks by ordinal and retain the best `K_limit`
  results during traversal: `O(M * K_limit)`. Optional link and backlink scans
  run once per unique retained document: `O(D_limit * seek(S) + E)`.

The document score uses the maximum body term frequency from its candidate
passages to avoid double-counting overlapping text. The passage contribution
uses the local body frequency. Scoring uses no document or passage length
normalization (`b = 0`).

### Markdown properties and citations

On an older store, the first Markdown citation operation or document mutation
scans current documents, parses Markdown bodies, and writes the occurrence
index, path/name lookups, and layout marker in an atomic batch. It uses a
temporary catalog of document IDs and paths and retains the current occurrences
during that backfill. An upgrade from citation layout 1 to 2 additionally
scans the previous outgoing rows of each Markdown document. It removes obsolete
occurrences and their secondary keys, and matches surviving bindings by source
offset, syntax, and destination before resolving new links. The reads and
temporary storage for this step scale with the old and new occurrences.
Search index layout 2 also backfills YAML filter postings
once from current documents. Neither migration rewrites document versions.

A subsequent Markdown write parses the source, scans its previous occurrences
and updates their inbound or pending rows in the document write batch.
For `L` old and new occurrences combined, pairing repeated destinations sorts
the occurrences by source offset in `O(L log L)` time, then uses a fixed number
of hash-table passes and `O(L)` auxiliary entries. A new,
moved, or deleted target revisits pending prefixes for its affected names and
paths. Bare names can scan multiple matching IDs. Target deletion also visits
its inbound citations. Cost therefore depends on the changed body, its outgoing
links, and the affected pending/inbound occurrences. Frontmatter contributes
work proportional to the YAML header and number of scalar/list values; an
unclosed opening delimiter can require reading to the end of the body.

`links` scans one outgoing or incoming index prefix, then reads the selected
occurrences and target paths. Verifying heading/block targets also reads and
parses the distinct cited Markdown bodies. The returned occurrences are sorted
by source path and position. `get --heading` and `get --block` decode and parse
the selected current or retained body. `ensure-guide` checks a single virtual
path under the write coordinator. Only a missing guide incurs a document insertion.

`lint` does one path prefix scan and one exact-path lookup for a non-root scope.
It decodes each selected current document and scans one outbound index prefix
per Markdown source. For a source with `L` occurrences, sorting offsets costs
`O(L log L)`. Target-path lookups and target-body parsing are shared across the
audit. Anchor lookup scans the parsed anchors for each fragment occurrence.
Ambiguous targets also read and sort their candidate paths. With `--orphans`,
lint scans both inbound prefixes for each Markdown source and deduplicates
and sorts backlink IDs. Peak memory includes the selected document IDs,
cached target paths and anchors, one source's outgoing rows, and the findings.
The one-time citation layout preparation also applies to lint.

### Compact evidence views

A text query in `search --view evidence|refs` uses the lexical search indexes
and ranking. Match selection also scans candidate chunks and sorts their hits
by term weight. For H matches in a chunk the additional sort is O(H log H).
It merges overlapping source ranges and keeps a bounded number of candidate
passages per document. Selection sorts candidate documents and measures the
serialized items, including escaping, separators, and the final newline.
The output budget bounds delivery; broad queries can still score many matches.

Filter-only refs intersect indexed tag/metadata postings, or enumerate the
requested path subtree. The search reads each candidate's path and version
from the same snapshot used for selection. `get --ref` uses the stable ID and
version for a point lookup, reads that retained body and selects a character
range, named block, or section.
When a requested expansion exceeds its budget, it first tries the original
citation. Returning a bounded prefix of an oversized passage can require
logarithmically many encoded-size checks.

### `recall`

`recall` uses the search filters, postings, and ranking to score the full
matching pool. It holds the store's write coordinator during that traversal
and drafts citations from the same revisions as their body passages. Per
document, passage ordering and bounded evidence drafting add up to
`O(M log M + B_match)` across the candidate pool. Drafts are centered on a
query term or start at the opening of a field-only match. Overlapping
windows merge and each document retains up to three drafts.

After releasing the write coordinator, recall sorts document candidates in
`O(D_match log D_match)` and budgets a first passage per fitting document
before adding context and extra passages. Measuring citation headers and
fitting short body windows uses `O(J_recall)` encoded-byte work. The direct
and daemon-backed CLI use the same compact JSON encoding and append one line
feed. The configured 3 to 1,048,576 byte CLI budget bounds final output
encoding and output size. The CLI opens an existing store for recall.

### `versions`

`versions` calls `listVersions(of:)`, which scans every `ver/<id>/...` key,
decodes each full-snapshot version, sorts by sequence, and prints all rows.

Complexity is `O(seek(S) + V log V + H)`.

### `prune`

`prune` resolves the document reference and calls `prune(_:)`, which scans,
decodes, and sorts all versions before applying the retention policy and
deleting pruned version keys.

Complexity is `O(seek(S) + V log V + H + P_delete)`.

### `delete`

`delete` resolves a path or ID and calls `deleteDocument(_:)`. Missing documents
return successfully without cleanup work. Existing documents delete the current
document record, path alias, current chunks, lexical/tag/metadata indexes,
outbound references, inbound backlink records, retained version envelopes, and
affected virtual tree entries. Record envelopes written by a newer metaBrain
schema are rejected before deletion so older tools do not silently downgrade or
discard future-format state.

Complexity is
`O((C + R + E + L) * seek(S) + T + V + H + X_tree + P_delete + K_delete)`.
The exact constant factor depends on how many indexed terms, references, and
tree branches the deleted document touched.

### `remove-version`

`remove-version` calls `removeVersion(_:sequence:)` to resolve the path or ID,
check the current revision, and remove the selected revision under the same
write coordinator. A move that commits first makes the old path unavailable.
Missing documents or missing historical version keys return successfully with
no deletion. Removing the current version throws a core error so the current
document remains readable.

Complexity is `O(seek(S) + B + B_version)` for document resolution plus one
version-key point lookup/decode and, when present, one delete.

## Maintenance Guidance

Update this file whenever a CLI command starts calling a different core method,
when a core storage method changes its scan pattern, or when an optimization
removes one of the warnings above. Any benchmark or profiling work should record
the data shape alongside timings so the variables in this document stay useful.
Good candidates to revisit next are streaming prefix scans with early result
limits, version-summary indexes for prune/list operations, and an explicit
approximate search mode that can apply `--limit` before scoring every
common-term candidate.


### Document graph reads

A note graph scans indexed adjacency prefixes for the center and the visited first-hop neighbors, then gathers connections among the selected nodes. A folder graph scans document path aliases under one prefix. Title filtering reads lightweight graph records for the scoped IDs. Hiding unlinked notes also checks adjacency against the filtered set before admitting a node. These scans can inspect more candidates than the 200-node and 500-connection response limits. Ordinary anchors may require parsing the current target body once per query. Retained passages are loaded on demand. The first citation layout upgrade scans current document records and writes the derived graph records and reverse keys.

## Maintenance changes and history

A change report reads current records below one project and holds its page inventory while comparing with the prior checkpoint. For each changed page it scans incoming link and claim indexes. Catalog coverage reads the index's outgoing edges. The JSON checkpoint and retention map grow with the number of project pages. Navigation and operation logs are excluded from the input inventory.

History scans stored operation receipts and sorts the matching project rows. Review reads at most two historical snapshots and one current document per target. Body diffs use Swift collection differences on UTF-8 lines. Worst-case diff work is quadratic in the total lines compared. Undo compares later edits against the inverse, rebases disjoint hunks, and performs ordinary citation-checked inspection. The guarded apply has the same atomic batch and replay costs as other project operations.
