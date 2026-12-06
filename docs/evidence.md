# Find and cite evidence

Find a passage in a note, reopen the exact version, and save a citation you can
check later. These commands start from the decision saved in the
[quickstart](../README.md#quickstart).

## Find and reopen evidence

Use `--view refs` to shortlist documents by query or filters. Add
`--view evidence` with a query to read the matching passages.

```sh
mb search --path-prefix /decisions --view refs --limit 5
mb search "daily backups" --path-prefix /decisions --view evidence --max-tokens 512
```

Copy a result's `ref` into the next command in place of `REF`. Read the passage
in context before quoting it, and keep the reference alongside the quotation.

```sh
mb get --ref 'REF' --context section --max-tokens 1024
```

Both views return compact JSON with `items` and `truncated`. Each item has
a version-bound `ref` and a `path`. Evidence items also have verbatim `text`.
`--max-tokens` bounds the complete serialized output including its final newline.
It counts one unit per UTF-8 byte, a conservative upper bound for byte-level
tokenizers. `--limit` caps distinct documents. If `truncated` is `true`, some
material was omitted. Narrow the filters or increase the budget when you need
more context. A `ref` identifies a stable document ID and a retained version
with a half-open character range (`ID@VERSION#START-END`) or a named Markdown
block (`ID@VERSION#^BLOCK`). Keep the reference with your quote. It can be
reopened after a move while the cited revision is retained. Range references
also work for plain text.

## Markdown citations

`.md` notes and documents marked with `mb put --markdown` support wikilinks,
relative Markdown links, heading targets, and explicit block IDs. In the
following example the decision arrives before the cited rule.

```sh
mb put /decisions/migration-backups.md 'Follow [[Retention#^keep-last]]. See [exceptions](../policies/Retention.md#exceptions).' --if-version 0
mb links /decisions/migration-backups.md
mb put /policies/Retention.md '# Retention

Keep the last seven nightly backups. ^keep-last

## Exceptions

Keep migration backups until the migration is verified.' --tag storage --meta status=current --if-version 0
mb links /decisions/migration-backups.md
mb links /policies/Retention.md --incoming --block keep-last
mb get /policies/Retention.md --block keep-last
mb get /policies/Retention.md --heading Exceptions
```

Move the policy to see how both citations follow it.

```sh
mb move /policies/Retention.md /archive/Retention-2026.md
mb links /decisions/migration-backups.md
```

`mb links` lists outgoing occurrences by default. `--incoming` lists backlinks.
`--block` filters by the source block on outgoing links and the cited block on
incoming links. If a short name is ambiguous, qualify it with the full store
path, such as `[[/policies/Retention.md#^keep-last]]`. If a link is unresolved,
check that both the target document and any specified heading or block exist.
Use distinct headings and block IDs so each anchor selects one passage.

A resolved occurrence binds to the target's stable ID and follows a move. Its
anchor is checked against the current target body. Deleting the target leaves
the citation unresolved even if a different document later occupies its path.
New occurrences resolve against the current store.
Distinct link labels help preserve each binding when reordering citations.
Repeated occurrences with identical syntax and labels are matched in source order.
The author's Markdown stays verbatim. To make an exact citation clickable in
MetaBrainExplorer, put the verified value returned by `mb get --ref` or evidence
search in a store-local link, for example `[Quoted passage](metabrain-ref:REF)`.
That link opens the retained version. An ordinary heading or block link opens
the current source. Versioned links can also be checked with `mb lint`.

Use `--ref-id` for an explicit document relationship that follows its target,
`--ref-path` for a location, or `--ref-url` to record an external source.
These fields can accompany citations in the body.

Keep each citation on one line. Inline Markdown links, reference-style links
with a single-line definition, wikilinks, and their image/embed forms are
indexed. Separate a reference definition from the preceding paragraph with a
blank line. Code examples and comments can contain literal link syntax.
A standalone `^original` after a closed top-level fence, with optional blank
lines between, names the exact fenced contents, including any final newline.
Use `mb get PATH --block original` to reopen that text. An ID inside the fence
remains literal. Duplicate IDs make the citation ambiguous.

The first citation lookup or document edit upgrades a store with the original
citation index. It checks current Markdown bodies again and preserves the IDs
of surviving occurrences, including links whose targets moved or were deleted.
Upgrade `mb`, `mbd`, and any other writers together before opening that store.
New CLI commands require a daemon that supports the citation routes. For a
store you can open directly, use `mb --no-server`.

### Explore links as a graph

In MetaBrainExplorer, select a note or folder and choose **Show Graph**. A note graph follows incoming and outgoing links one or two hops. A folder graph shows connections within the selected subtree and supports a title or path filter. Select a connection to inspect its citations. Turn on **Claim Evidence** to find decisions that cite a source and open the exact retained quotation.

Explorer uses `MetaBrainStore.graph(_:)` in direct mode and [the graph route](../SERVER.md#document-graph) in daemon mode. The first citation operation on an older store prepares the derived reverse lookups. Upgrade `mb`, `mbd`, and other writers together before opening a store with the new graph index.

### Audit citations

Run `mb lint` to audit the whole store or pass a virtual path to select that
document and its descendants. Links and backlinks can cross the selected path.
Lint reports each missing or ambiguous document target or heading/block anchor.
It checks current Markdown, including embeds and documents marked with
`--markdown`. Use `--references` for a machine-readable inventory that also
covers native document references, claim evidence, and HTTP(S) capture origins.

```sh
mb lint /projects/demo --references --format json
mb lint /projects/demo --check-external --format json
mb operation inspect draft.json --check-citations > preview.json
```

The inventory returns a source revision and Markdown character range or stored
field, a kind, a status, and any resolved target ID, revision, or exact passage.
A retained citation with an unavailable revision is distinct from a missing
live document. With `--references`, JSON includes `referenceChecks`. JSONL
prints findings followed by reference entries and any live URL checks.

`--check-external` includes the inventory and requires an explicit scope and
`curl` on the calling machine. It makes bounded, deduplicated HTTP(S)
requests and reports reachability independently in `externalChecks`. A run
checks up to 100 distinct URLs and follows up to five redirects per URL. It
uses HEAD and falls back to a bounded ranged GET if HEAD is unsupported. URL
fragments are omitted from HTTP requests. Public redirects are checked one hop
at a time. Private destinations and credential-bearing URLs are skipped.
An HTTP response speaks to reachability. It cannot verify evidence, page
contents, or an HTML anchor. Under `--strict`, store defects and unsuccessful
requested probes return exit status 3. Unsupported schemes and credential-bearing
URLs appear as inventory skips.

Checked operation previews include new and affected references and their exact
store passages. Apply blocks newly broken references and rechecks the inspected
store results under the write lock. External reachability checks are separate
from operation inspection and apply.

For example, the following commands in a scratch store create a working citation
and then remove the block it points to.

```bash
mb put /policies/Retention.md 'Keep the last seven backups. ^keep-last'
mb put /decisions/backups.md 'Follow [[/policies/Retention.md#^keep-last]].'
mb put /policies/Retention.md 'Keep the last seven backups.' --body-only
mb lint /decisions --format text
```

The report identifies `/decisions/backups.md` at revision 1 with a
`missingAnchor` finding for `^keep-last`. Use `mb links /decisions/backups.md`
to inspect the note's citations.

Use `--orphans` to include Markdown notes with no indexed backlink from another
document. Explicit references count, as do citations to an existing document
with a broken anchor. A self-link alone leaves a note orphaned.

JSON is the default. It returns the normalized `path`, `documentsChecked`,
`counts` by finding kind, and ordered `findings`. Each citation finding
identifies the source revision with half-open Swift Character offsets. Text
includes a summary. JSONL prints one finding per line and is empty for a clean
audit. An explicitly supplied path must match a document or a subtree.
For CI, `--strict` prints the report and exits 3 on any selected finding.

Lint preserves document bodies, revisions, and access counters. Opening an older
store may prepare the derived citation index, as with `mb links`.

### Markdown properties

Flat YAML properties between opening and closing `---` lines participate in
search. A `tags` scalar or list adds tag postings. Other scalar and flat list
values support the existing exact, case-insensitive metadata filters. Explicit
`--meta` wins for the same key. Body edits update these derived indexes, while
`get` and `dump` preserve the original body and the separately supplied fields.
On first access the new code backfills these postings on older stores. Upgrade
the CLI, daemon, and other writers together. A binary using the previous search
index layout rejects searches and ordinary document writes after migration.

## Recall and citations

Use `recall` when you need recorded external sources and character offsets
alongside passages. It uses the same path-prefix, tag, and metadata filters as
`search`.

```bash
mb recall "release rollback" --path-prefix /notes --tag release --meta state=current --limit 3 --max-bytes 4096
```

The output is one compact JSON array. Each item has a `documentID`, `path`,
`version`, `sources`, and `passages`, plus a `title` when present. A passage
contains `text` and half-open `start` and `end` offsets measured in characters
in that version's body. A title or path match can return an opening excerpt.
An empty body can return a citation without passages. Sources come from
external URL references and the `source` metadata field. Cite the path,
version, and passage range. Keep the document ID so you can reopen the same
retained version after a move. Use the recalled ID and version for
`document_id` and `cited_version`.

```bash
mb get --id "$document_id" --version "$cited_version"
```

Recall defaults to at most five distinct documents and 8,192 UTF-8 output
bytes. The byte limit includes the final newline and accepts values from
3 to 1,048,576. A budget that fits only an empty array returns `[]` and a
newline. Historical reads require the cited version to be retained.
When using a daemon, update `mbd` for recall and historical reads, or use
`mb --no-server` for direct access.

For lexical ranking and indexing details, see [Search](../ARCHITECTURE.md#search).
To record a decision with supporting and contradicting sources, see
[Claims and evidence](claim-evidence.md).
