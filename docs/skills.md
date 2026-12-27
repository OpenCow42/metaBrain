# Use metaBrain with Codex or Claude Code

Set up a project wiki to keep decisions and original sources in one place.
Use the skills to find evidence, save useful findings, and maintain topic pages
as new sources arrive. First [install `mb`](install.md).

## Install into a project

Use Python 3 and run these commands from the extracted `metabrain-skills` archive for your version or from a checkout of the metaBrain repository. The archive and its SHA-256 checksum are available on [GitHub Releases](https://github.com/OpenCow42/metaBrain/releases).
Replace `/path/to/project` with the directory where you use Codex or Claude Code.

```sh
python3 Scripts/install-skills.py --project /path/to/project
python3 Scripts/install-skills.py --project /path/to/project --apply
```

The first command previews. The second copies the canonical directories from [skills](../skills/) to the selected project's `.agents/skills/` and `.claude/skills/`. Identical copies are skipped on rerun. A differing package with the same name or a blocked destination stops the install for both hosts. Review a conflicting project copy yourself before trying again. The installer leaves global agent settings and unrelated project skills alone.

Start a session in the selected project with a current `mb` on your executable search path. If building from source, use the checkout’s `.build/debug` directory. In Codex, select a skill by name with a `$` prefix, such as `$metabrain-wiki-query`. In Claude Code, use the corresponding slash command, such as `/metabrain-wiki-query`. Use a new session if skill discovery has yet to refresh. [Codex skill discovery](https://learn.chatgpt.com/docs/build-skills#where-codex-loads-local-skills) · [Claude Code skill discovery](https://code.claude.com/docs/en/skills#where-skills-live)

## Update an existing installation

Use `$metabrain-update` in Codex or `/metabrain-update` in Claude Code to check the latest release, update `mb` and `mbd` together, restart the existing daemon, or refresh bundled metaBrain skills for a selected project. The updater uses the release's skill bundle and compares installed copies before replacing them so local edits are preserved. [Updater skill](../skills/metabrain-update/SKILL.md)

## Use the same wikis on several machines

Install the same skill bundle on each machine and use `mb` 1.8.0 or later
for HTTPS access. The 1.10.0 skill bundle can discover project wikis from
one shared catalog. A local wiki is available on request, including offline.
Enabling a server never copies local knowledge or schedules synchronization.

1. Set up [HTTPS sharing](remote-access.md) once per shared database. Everyone with the token can read and write **the entire database**. Keep the personal wiki on a private server when teammates have access to the project server.
2. To share the same project names across machines, [register the shared wikis](../skills/metabrain-wiki-cli/references/remote.md#register-shared-projects) on that server. Use the established case for each `/projects/<name>` wiki and register aliases for former names where appropriate. A shared `/software-portfolio` wiki can link to the projects and document cross-project relationships.
3. On each client, place the private token files outside checkouts. Create `~/.metabrain/remote.metabrain` using the [JSON template](../skills/metabrain-wiki-cli/assets/remote.metabrain.example). Replace the example remotes and token paths. Set `"sharedProjects": {"remote": "team"}` to use the catalog on the named remote. Use `projects` for exact bindings, including `"/software-portfolio": {"remote": "team"}` if you share that wiki. Use `"default":"local"` on an exact binding to keep that server available on request. Bind the owner's existing `personal` root separately. Remove `sharedProjects` for exact bindings only.
4. Check each selection from the bundle root. The following examples use the [example catalog](../skills/metabrain-wiki-cli/assets/shared-project-catalog.example.json) on the configured server. The middle command reads the server and returns `/projects/NorthStar`. The personal and local commands resolve without a network request.

   ```sh
   python3 skills/metabrain-wiki-cli/scripts/connection.py --personal
   python3 skills/metabrain-wiki-cli/scripts/connection.py --project /projects/north-star
   python3 skills/metabrain-wiki-cli/scripts/connection.py --project /projects/NorthStar --target local
   ```

5. Ask the wiki skill to verify the shared wiki. It checks server reachability and reads the selected guides. For a new shared wiki, specify the server and exact root, set up the wiki, then register it. For an owner profile, establish the same owner on both sides. A failed remote lookup stops that workflow.

The skills read this file from the user's home directory across all checkouts.
Ordinary `mb` commands keep their [existing selection rules](cli.md#choose-a-store).
Explicit user and host pins take precedence. On a host that always pins a local
database, you can tell the host to use the skill resolver for configured project
requests before pinning the local database. Say “use my local wiki” to work locally,
or “use the shared wiki” to override a local default for one task.

### Consolidate existing copies

Start with one machine and one root. For example, in Codex use the following requests.

- `$metabrain-reconcile Compare my local coding preferences with my private shared profile. Show conflicting guidance.`
- `$metabrain-upload Upload my local /projects/atlas decisions to the shared Atlas wiki. Consolidate matching topics and keep independent team changes.`
- `$metabrain-reconcile Bring this machine's /projects/atlas up to date from the shared wiki. Keep my local additions.`

A comparison without a clear destination is read-only. An upload writes only to the
remote. For an explicit two-way request, the agent verifies one destination before
updating the other. The stores commit independently. Repeat the comparison on
each machine against the **current** server. Resolve outstanding disagreements
with the owner. Once consolidated, ordinary skill requests on every machine can
work directly on the same shared wiki.

The comparison helper reads the selected current notes, including claims and
original-file identities. The agent checks meaning, retained evidence, aliases
and corrections. It leaves disputed material for review. It rebuilds citations
against destination revisions and records substantive changes through the
destination's own reviewed operations. A repeat with no new knowledge adds no
log entry. These workflows preserve independent history and never propagate
deletions. For a large project start with one topic or subtree.

## Set up or adopt a wiki

If you need a store, run `mb init` from your project directory. Invoke
`$metabrain-wiki` in Codex or `/metabrain-wiki` in Claude Code and ask it to
preview a wiki at `/projects/storage-review` in that store. For a local wiki give it the absolute
path to the store, typically the project's `.metabrain/store.leveldb`. Choose
direct access with `--no-server` or give the Unix socket or loopback endpoint of
your daemon. For a shared wiki use the configured root or select the HTTPS origin and private token file together, omitting `--store`. The skill reads the store's virtual `/AGENTS.md` and the project's
optional `AGENTS.md`.

When an agent proposes `/projects/MetaBrain`, the skills first list the children of `/projects`. If only `metabrain` matches, the agent uses that stored spelling. If both `metaBrain` and `metabrain` exist, an exact selection from the user or project guide settles the choice. Otherwise the agent presents both paths. The same check applies to new folder and note names inside the project. [Skill commands](../skills/metabrain-wiki-cli/SKILL.md#discover-the-stored-spelling)

The preview proposes missing documents, preserves existing project content and custom guidance, and reports occupied reserved paths. A usable Markdown `index.md` can be adopted as-is. The workflow stops for an invalid configuration or incompatible reserved paths. Review the proposed operation before authorizing apply.

| Virtual path under the project root | Purpose |
| --- | --- |
| `_wiki/config.json` | A document with a JSON body such as `{"version":1,"mode":"generic"}`. The recognized modes are `generic`, `lyt`, `para`, and `zettelkasten`. |
| `index.md` | Project navigation. |
| `_wiki/recent.md` | Recent activity summary. |
| `_wiki/operations/<operation-UUID>.md` | An append-only Markdown record written in the same reviewed project operation as its related changes. |

For read-only evidence, invoke the CLI skill and specify the same store and project. It lists or searches within the selected project and reopens a versioned reference before quoting. [Reviewed project operations](wiki-operations.md#commit-related-notes-together) · [Evidence reads](evidence.md#find-and-reopen-evidence)

## Keep text formats and paths consistent

Use the project guide or a specification it links to for Markdown and other text
records. A new wiki index links to existing guidance or gives a short example.
For instance, a Generic wiki could keep one decision per `decisions/<topic>.md`
with a date, rationale and sources. Update the same page when that decision
changes and link a new topic from the index. Other projects can choose different
formats and levels of detail.

The skills check the index and similar records before choosing a location.
Setup preserves existing guides and indexes. When guidance is missing, agents
document it within the authorized scope or propose it for review. See
[project conventions](../skills/metabrain-wiki-cli/SKILL.md#follow-project-conventions).

## Autonomous maintenance

Ask the wiki skill to enable maintenance for a project and describe any protected pages or sections. The skill records the scope in the virtual project guide. Supplying an original then authorizes updating the relevant topic pages, evidence, catalog and activity as one operation. Ask to pause or narrow maintenance to update the same guide. Audits and previews remain read-only. [Maintenance workflow](../skills/metabrain-wiki/references/maintenance.md)

## Create and maintain a personal double

A personal double is a wiki about one owner. Choose an existing store and a dedicated virtual root. In a new Generic wiki the owner page links to preferences and decision principles as evidence arrives. Supply the same binding to another project or session to consult the profile.

1. **Create.** Ask `$metabrain-personal-double` to create your profile at `/personal` in the selected store and seed it with a statement such as “I prefer written design reviews except during incidents.”
2. **Enable upkeep.** Ask `$metabrain-personal-double-maintain` to maintain the profile from statements you supply for this wiki. Name any additional approved sources, protected sections and filing rules. The policy lives in the wiki guide. Upkeep runs on ingest or a maintenance invocation. To run periodically, configure the host scheduler when requested.
3. **Correct or consult.** Supply “For incidents, I prefer a call with a written follow-up.” Ask “How should I review a design during an incident?” The answer should cite the exception. Each substantive update has a receipt. Replaying the same source adds no revision. Ask the maintenance skill to pause automatic updates at any time.

[Profile creation and consultation](../skills/metabrain-personal-double/SKILL.md) · [Autonomous profile maintenance](../skills/metabrain-personal-double-maintain/SKILL.md)

## Ingest, retrieve, query, and save

- **Ingest** supplies original files or text and an origin. A preview-only request leaves the store untouched. An ingest request stages the exact bytes and verifies the proposed citations before applying the batch. Repeated capture of the same digest and origin in the project reuses the source note. A different origin can have its own note while sharing the bytes. The reviewed operation commits notes, claims, index, recent activity, and its UUID log entry together. [Claim evidence](claim-evidence.md)
- **Retrieve** asks for terms, optional filters, and a budget. Native BM25 ranks lexical matches under the selected project. Results include paths, versioned references, and truncation status. The budget counts serialized UTF-8 bytes. Explicit references are reopened and checked against the project before their passages are returned. [Evidence reads](evidence.md#find-and-reopen-evidence)
- **Query** answers from the selected wiki. Quick verifies direct evidence, Standard also searches related notes and link neighbors, and Deep probes competing evidence, distinct sources, and gaps. Answers show disagreements and cite retained passages. These reads leave project notes and the operation log untouched.
- **Save** searches the selected project by name or topic first. For an existing note, it reads and updates the exact path returned. For a new note, it checks the parent folder for matching names and case variants before creation. It preserves the selected wording and evidence and saves the note and navigation changes together. Ask for a preview to see the proposed changes first. [Reviewed project operations](wiki-operations.md#commit-related-notes-together)

## Research, capture a page, or review a decision

- **Autoresearch** agrees on the question, public-source scope or local-only scope, and stopping budget. It starts with the selected wiki, contacts public sources only with explicit authorization, and returns a dossier with provenance, disagreements, and gaps. A request to file or merge results in its own versioned operation. [Autoresearch skill](../skills/metabrain-autoresearch/SKILL.md)
- **Defuddle** previews capture from a supplied HTTP or HTTPS URL with zero outgoing requests. Supply an HTML or Markdown original to capture locally. The wiki retains the original bytes, and extraction metadata records any requested extraction that actually ran. [Defuddle skill](../skills/metabrain-defuddle/SKILL.md) · [Original-byte recovery](wiki-operations.md#capture-and-recover-an-original-file)
- **Think** weighs verified evidence and hypotheses, gives a recommendation and its strongest counterargument, and identifies a test and the result that would change the decision. A request to save it uses the versioned write workflow. [Think skill](../skills/metabrain-think/SKILL.md)

## Maintain a project wiki

- **Lint** runs native link, anchor, orphan, and claim-evidence checks, plus checks for missing wiki properties, empty sections, and unresolved links in known navigation documents. Use `--references` for typed results and request `--check-external` for live public URL checks. The report is read-only. Request a specific repair to apply it as a separate operation, or ask for a preview. [Lint skill](../skills/metabrain-wiki-lint/SKILL.md)
- **Mode** suggests paths under Generic, LYT, PARA, or Zettelkasten. Generic is the default when config is absent. Review the old and new config and activity entries to change the mode. Existing notes keep their paths. [Mode skill](../skills/metabrain-wiki-mode/SKILL.md)
- **Fold** defaults to the latest 16 raw operation entries. If fewer are available, it reports the shortfall without drafting a fold. You can specify a shorter inclusive range. The summary cites each source revision and gets a path derived from those revisions. Repeating a completed fold leaves it as-is. The index, recent activity, and a single new log entry accompany the summary in the reviewed operation. [Fold skill](../skills/metabrain-wiki-fold/SKILL.md)

## Inspect or edit project formats

Use the same pinned store and connection you use for the wiki, with an explicit virtual project root. The following Bash commands preview the fixture's board and saved table and check the decision note's links. Set `store` to the fixture's printed store path. For a daemon-backed store, replace `--no-server` with `--server "$endpoint"` in the common options. For a shared wiki use `MB=(mb --server "$origin" --token-file "$token_file")` instead of the local array.

```bash
MB=(mb --store "$store" --no-server)
root=/projects/storage-review
"${MB[@]}" preview "$root/storage.canvas" --project "$root"
"${MB[@]}" preview "$root/decisions.base" --project "$root"
"${MB[@]}" links "$root/decision.md"
```

- **Canvas** validates portable JSON Canvas 1.0 boards and resolves project-relative file targets. A focused edit adds one node while preserving the stacking order and existing unknown fields. [Canvas skill](../skills/metabrain-canvas/SKILL.md)
- **Markdown** uses native properties and citation indexing to check links and open headings or blocks. Embedded targets can be indexed, and percent comments are excluded from citation extraction. Use `mb get` for the original source or an exact passage. Use `mb operation inspect --check-citations` to verify proposed targets and compare their returned passages to the intended evidence. Use `mb links` and `mb lint` after apply. [Markdown skill](../skills/metabrain-markdown/SKILL.md) · [Markdown citations and properties](evidence.md#markdown-citations)
- **Bases** previews table columns and row limits with global and view filters applied together. An unsupported filter anywhere in the definition stops the preview before any rows are returned. Report its source expression and preserve it byte-for-byte when editing another field. [Bases skill](../skills/metabrain-bases/SKILL.md)

For Canvas or Bases drafts, add `--body-file DRAFT` to preview the proposed body before inspecting the reviewed operation. These commands work with direct, local daemon and shared HTTPS connections. In the optional MetaBrainExplorer viewer, select the stored board or table in a configured wiki. Click a Canvas file card to open the note. Use **Source** to view its stored JSON or YAML. Version history is available in either the viewer or `mb versions PATH`. [Reviewed project operations](wiki-operations.md#commit-related-notes-together) · [Local plan](second-brain-plan.md)

## Skill reference

| Skill | Use it to |
| --- | --- |
| `metabrain-update` | Update the CLI, daemon, or bundled metaBrain skills for the selected installation. |
| `metabrain-wiki` | Set up, adopt, or route a wiki request. |
| `metabrain-personal-double` | Create or consult an owner's cross-project profile wiki. |
| `metabrain-personal-double-maintain` | Enable or pause upkeep and reconcile approved evidence with the profile. |
| `metabrain-wiki-cli` | Read notes, inspect the selected store, and follow links. |
| `metabrain-reconcile` | Compare local and remote knowledge, pull selected changes or reconcile both copies. |
| `metabrain-upload` | Merge selected local knowledge into the live remote wiki. |
| `metabrain-wiki-ingest` | Capture supplied originals and relate their evidence to project claims. |
| `metabrain-wiki-retrieve` | Return ranked passages and versioned references under a budget. |
| `metabrain-wiki-query` | Answer from the selected project at Quick, Standard, or Deep depth. |
| `metabrain-autoresearch` | Research an agreed question under a source and stopping budget. |
| `metabrain-defuddle` | Plan URL capture offline or preserve supplied HTML or Markdown. |
| `metabrain-think` | Review a decision, competing evidence, and a test that could change the recommendation. |
| `metabrain-wiki-lint` | Audit links, evidence, note properties, sections, and navigation. |
| `metabrain-wiki-mode` | Suggest a destination or change the filing mode for future notes. |
| `metabrain-wiki-fold` | Summarize a bounded range of past operations with versioned sources. |
| `metabrain-save` | Preserve the selected answer or insight with its evidence. |
| `metabrain-canvas` | Inspect a JSON Canvas board or add one node. |
| `metabrain-markdown` | Verify or edit Markdown properties, links, headings, blocks, embeds, and comments. |
| `metabrain-bases` | Inspect or edit a saved YAML table and check its filters against project properties. |

See the [local plan](second-brain-plan.md) for the workflow and its acceptance checks.

## Try the disposable fixture

Build the checkout with `swift build`, then create and install the disposable fixture.

```sh
scratch="$(mktemp -d)"
python3 Scripts/build-wiki-fixture.py --directory "$scratch/demo" --mb .build/debug/mb
python3 Scripts/install-skills.py --project "$scratch/demo" --apply
```

The builder prints JSON with the selected store and project. Open the new directory in either host, then ask the wiki skill to preview adoption of `/projects/storage-review` in that store. Look for retained custom guides and index, proposed setup documents, and the operation note. Then ask the wiki skill to adopt the project and use the CLI skill to inspect `decision.md` and reopen both reviews' cited passages.

To exercise the evidence workflow, build a separate fixture with `--state empty` and ask to set up the wiki. Ask ingest to preview the two review files from `originals/` and explain the disagreement in one decision. Then ask it to ingest and save the decision. Check that the reported receipt covers both sources, the decision, and navigation. In a fresh session, ask each query depth whether the client should store an offline copy. Ask retrieve for `offline storage` with a small budget, then reopen a returned reference with a larger budget. Select one conclusion with its citations and preview saving it.

The default fixture state, `adopt`, contains two opposing design reviews, a contested decision, the original source files including an opaque binary, a JSON Canvas board, a saved `.base` definition, and a similarly named sibling project. `--state empty` leaves the selected subtree empty and keeps the originals, global guide, and sibling project. `--state initialized` also seeds the configuration, recent summary, and an operation note. The fixture builder requires a new output directory.

With the default or initialized fixture, ask canvas to preview adding a file node linked to `reviews/security-review.md` with subpath `#^result`. Ask Markdown to verify the existing links in `decision.md`. Ask bases to preview `decisions.base` and a draft that changes its table limit to 1. In a separate draft, add an unsupported filter and check that the preview reports it before returning rows.

With the initialized fixture, ask autoresearch for a local-only dossier on offline storage with a two-source budget. Ask think whether to deploy offline storage and look for both reviews and a verification step. For defuddle, preview `https://example.invalid/field-review`, then supply `originals/field-review.md` as the original and review its proposed capture.

```sh
python3 Scripts/test-wiki-skills.py
MB_TEST_SOCKET=1 python3 Scripts/test-wiki-skills.py
```

The second test command adds the same-store CLI comparison over a temporary Unix socket. Use it where local sockets are allowed. `MB_TEST_CLI` and `MB_TEST_DAEMON` can select different built binaries.
