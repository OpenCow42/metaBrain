# Architecture Notes

This document describes the storage, retrieval, and process model for
`metaBrain`. For the Swift package layout and contributor commands, see
[Develop metaBrain](docs/development.md).

## Storage Foundation

`metaBrain` uses LevelDB through `swift-leveldb` and `swift-leveldb-zstd`.

The useful shape of the dependency is:

- LevelDB provides ordered keys, efficient point lookups, prefix/range scans, atomic write batches, snapshots, Bloom filters, LRU cache options, approximate range sizes, and compaction.
- `ZstdCodec` wraps another typed codec, such as `JSONCodec<T>`, so serialization and compression stay separate.
- `ZstdCodec` uses adaptive storage. It probes at level `1` and writes a
  compressed frame at the configured level when the probe saves enough space.
- Write batches can commit compressed records and plain ordered index keys atomically.

The core store uses ZSTD-compressed Codable JSON envelopes for document
records, version records, and chunk records. Index keys and tiny index values
stay raw and ordered so LevelDB can scan them efficiently.

## Store Format Compatibility

Every compressed record envelope carries a schema version. The current writable
record schema is `1`. Schema values greater than `1` are treated as future
versions rather than hard decode failures, so older tools can keep reading
records when the key layout and Codable payload still match their known model.
Unsupported schema values that are not readable by this tool should still
surface as explicit store errors.

Forward compatibility is intentionally read-biased:

- Read-only operations should decode future-version envelopes and return their
  payload when the current types can decode it.
- Mutations must require current-version envelopes for every record they would
  overwrite or delete, including document records, entry metadata, retained
  versions, current chunks, and tree records.
- Tracking reads must not rewrite future-version metadata sidecars just to bump
  access counters. They should return the decoded metadata unchanged.
- Mutation failures caused by future-version records should say that upgrading
  `metaBrain` is required, rather than reporting generic corruption.

This policy lets an older `mb` inspect newer stores where possible without
silently downgrading data it does not fully understand. It does not guarantee
that every future store can be read by older binaries; future releases may add
required fields or key families that old code cannot decode.

Virtual paths compare by exact UTF-8 spelling, including case and Unicode
normalization. A first tree read or document write on a store with the previous
tree layout rebuilds the tree index from current documents and preserves document
IDs and retained versions. Upgrade every writer before opening an older store
with this release. Older writers use case-folded tree keys and can corrupt the
derived index. See [choosing exact paths](docs/cli.md#use-exact-virtual-paths).

## Public Store Shape

The core API exposes an async reference type. Selected operations are shown below.

```swift
public final class MetaBrainStore: Sendable {
    public func putDocument(_ input: DocumentInput) async throws -> StoredDocument
    public func getDocument(_ reference: DocumentReference, trackingRead: Bool = true) async throws -> StoredDocument?
    public func search(_ query: SearchQuery) async throws -> [SearchResult]
    public func listVersions(of reference: DocumentReference) async throws -> [DocumentVersion]
    public func prune(_ request: PruneRequest) async throws -> PruneResult
}
```

`MetaBrainStore` should not be a public actor and should not be a struct.

- A struct would hide the fact that an opened LevelDB database is a resource with lifecycle and locking.
- A public actor would be safe but would over-serialize reads and searches that LevelDB can handle concurrently.
- A final class gives the CLI and UI one clear store handle while letting the implementation choose internal coordination.

The private write coordinator serializes high-level mutations, including tracked
reads that increment access counters. Each untracked current-document get, dump,
and search (including refs and evidence views) takes one LevelDB snapshot on
the store's open handle. Path lookups, document bodies, tree entries, retained
versions, postings, chunks, and optional links all read at the same sequence.
The store prepares any required derived indexes before taking the snapshot.
Writers can commit while the reader is using it.

## Process Model

Project operations expose `inspectOperation` and `applyOperation` on the same store handle. The store keeps a UUID in the database directory, so replacing the directory at the same path invalidates prior previews. Preserve the identity file when backing up the directory. Inspect observes the current IDs and versions of all requested paths under the write coordinator. Apply revalidates the preview, stages document revisions, chunks, graph edges, tree entries, corpus counts, and the operation receipt, then commits one synchronous LevelDB write batch. Newly created targets are visible during planning of same-batch links. Receipt lookup precedes version comparison on retry. Existing stores prepare their usual derived indexes on first use. Opt-in citation inspection overlays proposed documents and their planned IDs on the store's current link-resolution view. It returns affected references and their passages without writing the batch. A checked preview includes a digest of its typed results. Apply recomputes it under the write coordinator and rejects new defects. External reachability is performed by the CLI outside store access. Retained references also account for revisions that the batch would prune.

Claim IDs are scoped to their stable owner document ID. The current note and its retained snapshots carry their claim lists and source assessments. An operation derives creation IDs from its UUID and the byte spelling of each new path. During claim review, the store resolves sources against the proposed state and retained versions, accounting for revisions the same batch would prune. The current owner record and its retained versions record the reviewed project root. Lint reruns assessment against that root, current source standing and pinned passages. [Claim model](docs/claim-evidence.md)

Original files use immutable chunks and a manifest keyed by the SHA-256 of the complete byte stream. The owning document revision stores the manifest digest and byte count alongside filename, media type, origin and optional extraction method. Several revisions or source notes can refer to the same manifest. Staging alone creates no navigable note. Removing a revision drops that route to the original. Chunks and manifests are retained in this release, including uploads abandoned before publication.


LevelDB allows concurrent access from multiple threads inside one process, but a database may only be opened by one process at a time.

The v1 model is:

- [Shared database](docs/remote-access.md): the client selects a final HTTPS
  origin and a private token file together. A reverse proxy forwards requests
  over loopback to `mbd share`. Its router checks the bearer token before
  dispatch and rejects initialization and client store selection. One
  `MetaBrainStoreServer` owns the existing store for the listener's lifetime.
  The client uses the same JSON operations without local store discovery,
  redirection or fallback. Explorer keeps its token in memory for the session.
- CLI: store-backed commands normally make a short health probe to
  `http://127.0.0.1:6374`. If a healthy daemon is already listening there, the
  CLI stays thin by reading client-side files, sending JSON DTOs over loopback
  HTTP, formatting the response, and avoiding any direct LevelDB open. If the
  probe is refused or times out, the CLI opens the store directly, performs one
  operation, and exits. `--store` selects the store path independently of the
  transport. `--server <socket-or-url>` selects a specific daemon, `--server auto`
  probes the default endpoint, and `--no-server` opens the store directly.
- `mb version` is not store-backed, but it follows the same short local probe by
  default so the user can see whether `http://127.0.0.1:6374` is reachable and
  which daemon version is serving. `mb version --server <socket-or-url>` queries
  a specific daemon, and `mb version --no-server` prints only the CLI version.
- Daemon: `mbd serve` listens on one configured local endpoint and routes local
  HTTP/1.1 requests through `MetaBrainServerSupport`, keeping business behavior
  in `MetaBrainCore`. Store-backed routes resolve the selected store through a
  registry keyed by filesystem directory identity. The registry shares one
  opening task per store and reserves that identity through request draining
  and native handle closure. Dump file emission remains a
  client-side CLI concern.
- UI app: keep one `MetaBrainStore` instance alive and call it with `async`/`await`.
- Multiple processes: do not promise direct concurrent access to the same store.
- Multiple tools should use the daemon when they need concurrent access to the
  same workspace store from separate processes.

If a CLI command cannot open a store because another process owns it, surface a clear lock/open error rather than trying to bypass LevelDB's process lock.

Explicit initialization through `mb init` or `POST /v1/init` uses
`MetaBrainStore.initialize`. On new database creation, the core writes
`/AGENTS.md` as a versioned and indexed document unless empty initialization
was requested. `ensureAgentGuide()` installs the same bundled guide if the
path is absent. Both operations preserve existing guides and local edits.
Concurrent requests in one daemon share the first open for the selected store.

## Document Model

Documents are text-first records with metadata and references.

- Use stable internal document IDs.
- Use filesystem-like paths as discoverable aliases.
- Allow paths to change without changing document identity.
- Store references between documents as first-class edges.
- Allow unresolved path references and external URL references.

When a relationship should survive path reorganization, callers should prefer a
document ID reference. Moving a document preserves its stable ID and updates its
path alias, but it does not rewrite stored path references in other documents.
Path references are therefore best treated as location aliases rather than
durable identity links.

Versioning should store full snapshots for v1. This is intentionally simple, reliable, and compatible with compression. Delta storage can be added later behind the same version API if measurements justify it.

Retention should be configurable:

- keep all versions
- keep the most recent `N` versions
- keep versions inside a time window

On-write pruning should apply the configured policy after edits. Explicit prune operations should also be available. Pinned versions, once implemented, must not be pruned automatically.

## Key Layout

Use one LevelDB database with stable ASCII key namespaces and the default bytewise ordering.

Key families include the following:

- `doc/id/<id>`: compressed document metadata and current-version pointer
- `doc/path/<normalized-path>`: raw document ID lookup
- `ver/<id>/<sequence>`: compressed full document version
- `chunk/current/<id>/<ordinal>`: compressed current-version search chunk
- `idx/term/<term>/<id>/<ordinal>`: lexical search posting
- `idx/field-term/<term>/<id>`: normalized title or path term in a current document
- `meta/search-document-count`: number of current documents in the corpus
- `meta/search-field-layout`: layout marker for the derived field index
- `idx/tag/<tag>/<id>`: tag lookup
- `idx/meta/<key>/<value>/<id>`: metadata lookup
- `idx/ref/out/<source-id>/<target-id>`: outbound document reference
- `idx/ref/in/<target-id>/<source-id>`: backlink lookup
- `idx/cite/out/`, `idx/cite/in/`, and `idx/cite/pending/`: outgoing, incoming,
  and pending Markdown citation occurrences
- `idx/cite/name/` and `idx/cite/path/`: citation target lookups
- `meta/citation-layout`: layout marker for the derived citation index
- `tree/<parent-path>/<name>`: filesystem-like discovery with case-sensitive escaped components
- `meta/tree-layout`: layout marker for the derived tree index

Document writes use one write batch to update the document record, version
record, current chunks, indexes, and path aliases together. Tree keys preserve
case in both components. Term, tag, and metadata index keys still fold case.

On first use of the tree, a store without a layout marker rebuilds its tree
entries from `doc/id/` records. One batch publishes the changed tree entries
and layout marker. The rebuild preserves compatible future tree records when
their keys and decoded entries already agree with the rebuilt tree. An upgrade
is required if rebuilding would delete or overwrite a future tree record.

When a store first searches or changes documents, it builds missing field
postings and the corpus count from `doc/id/` records. One batch publishes the
postings, count, and layout marker. Compatible future document records can
contribute terms. After backfill, document writes maintain field postings and
the count in the same batch as the document change. Search reads the count
directly and scans a term prefix for matching document IDs. All writers must
support the field index to keep it current.

## Search

Search ranks lexical matches across the title, path, and current body. A term
occurrence in the title carries four times the body weight, and a path match
carries twice the body weight before frequency saturation. Rare terms carry
more weight. Repeated occurrences of the same term have diminishing weight.

Document scores use the strongest body passage for each term. Passage length
has no effect on ranking (`b = 0` in BM25 terms). A title or path match with no
body match returns an opening excerpt, or the title or path for an empty body.
Path prefix, tag, and metadata filters restrict results, while term rarity
reflects the full store.

An older store builds its title and path index on its first search or document
mutation. For daemon-backed searches, the daemon version determines the ranking
and index used. See [finding and citing evidence](docs/evidence.md).

Search should:

- tokenize document text into normalized terms
- index current-version chunks by term
- support filters by path prefix, tags, and metadata
- merge posting lists by document and chunk
- score results by term coverage, frequency, and locality
- fetch matching chunks plus neighboring context chunks
- optionally include linked documents and backlinks as contextual hints

Embedding and vector search should remain a future extension point. The v1 store should not depend on embedding models or external services.

## Compression And Performance

Use ZSTD as the primary compression layer for content-bearing values. Keep index records small and raw.

See [COMPLEXITY.md](COMPLEXITY.md) for the current big-O estimates of the CLI
commands and the core store methods they call.

Default store tuning should start conservatively:

- ZSTD compression level `9`
- adaptive compression savings threshold `0.10`
- LevelDB paranoid checks enabled
- Bloom filter around `10` bits per key
- LRU cache around `64 MiB`
- chunk target around `4000` characters
- chunk overlap around `400` characters

These are starting defaults, not sacred constants. They should be measured against real corpora before becoming compatibility commitments.

## Testing Expectations

The storage layer needs deep tests before it becomes trusted project infrastructure.

Tests should cover:

- create, update, fetch, and delete-like pruning flows
- path aliases and stable document IDs
- compressed record round trips
- lexical index insertion and removal on edit
- search ranking and contextual chunks
- references and backlinks
- version listing, fetching, and pruning policies
- snapshot consistency for multi-key reads
- clear failure behavior when the store cannot be opened

In this `metaBrain` repository, `MetaBrainCore` and CLI-facing logic should
strive for 100% coverage. UI-app coverage expectations belong in the sibling
app repository that owns that UI.

## Passage citations and evidence retrieval

A closed top-level Markdown fence can have a standalone block ID. Its exact interior is available to passage and retained-evidence reads while the fence contents stay masked for link extraction.

The Markdown source and author-supplied document fields stay in the versioned
record. Current-document indexes record link occurrences (including source
revision and character offsets), bindings to stable target IDs, pending lookup
names, and derived frontmatter filter postings. Writes update the affected
indexes with the document in one LevelDB batch. Resolved IDs preserve citation
identity across path changes. The link listing checks anchors against the
current target. A passage read can select an anchor in a retained revision.
The citation layout upgrade reparses current Markdown and preserves surviving
bindings. See [Complexity](COMPLEXITY.md#markdown-properties-and-citations) for
the cost of rebuilding and maintaining these indexes.

The citation audit uses the document path index to enumerate its sources under
the write coordinator. It shares the link resolver with `links` and caches
target paths and parsed target anchors across source notes. Optional orphan
checks use both inbound indexes against the entire store. An audit reads
current revisions without tracking document access.

Evidence quotes and range references come from the same document revision.
A compact reference identifies a document ID, retained version and half-open
Swift Character range or named block. Rendering and budget accounting use the
same compact JSON encoding in direct and daemon-backed clients. Ordinary search
continues to expose its existing chunk-shaped response.


### Document graphs

The graph query runs under the write coordinator. It uses the current citation and explicit reference indexes, plus a lightweight graph record per document for titles and claims. Reverse keys connect a retained Markdown occurrence to its cited document ID and a claim source to its owning document. The citation layout upgrade backfills these keys while preserving established Markdown bindings. Ordinary writes, moves, reviewed operations, and deletions update the derived records in their existing write batches. Pruning a revision preserves its reference on a surviving edge so readers can report that the quotation is unavailable.

Explorer receives stable IDs, occurrence counts, snippets, and version-bound references. It loads retained quotations when the user opens them.

## Maintenance history

The core commits the project, timestamp and optional corrected operation ID with its existing operation receipt. A correction writes the inverse-operation pointer in the same synchronous batch. Older wiki receipts can be scoped by their UUID log target. The store resolves before/after snapshots by stable ID and never reconstructs pruned evidence from current text. Review computes line hunks. Undo merges the inverse with the current document, validates citations, and reuses the ordinary inspected-operation commit and replay path. The current retention policy survives a correction.

A change checkpoint records store identity, project, stable document IDs, exact paths, and current revisions. A single serialized read compares that inventory with the project tree and existing reverse citation indexes. The agent stores the pre-run checkpoint in its operation log. The corresponding committed receipt accounts for the run's outputs so intervening human edits remain visible. Semantic synthesis and editorial judgment belong to the host skill.
