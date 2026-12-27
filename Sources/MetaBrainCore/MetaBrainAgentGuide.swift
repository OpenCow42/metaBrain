enum MetaBrainAgentGuide {
    static let document = DocumentInput(
        path: try! DocumentPath("/AGENTS.md"),
        title: "Working with metaBrain",
        body: """
        # Working with metaBrain

        Use metaBrain as this project's durable, searchable memory. Start in the project directory so `mb` discovers the nearest workspace store. Use `--store` to select a different store explicitly. Paths such as `/policies/Retention.md` refer to documents inside that store.

        For a shared database, use the selected HTTPS origin and private token file together with `mb --server "$origin" --token-file "$token_file"` on each command. Omit `--store`. Keep the token out of notes and logs. If a request fails, check the same remote database before retrying a write.

        ## 1. Search before you answer or write

        Check what the project already knows. Start with a path, tag, or metadata filter. Use `--view refs` to shortlist documents and `--view evidence` when you need verbatim passages for an answer.

        Before creating or updating a note, search by name or topic in the selected project. Search terms ignore case and returned paths preserve the stored spelling. Use a verified exact project prefix with a trailing slash. For an update, read the intended result at its exact returned path and use that path with the version you read. For a creation, list the parent folder and compare the proposed filename with every sibling ignoring case. To resolve an inferred folder name, list the nearest known parent (for example, `mb list /projects --format json`) and follow the stored spelling for each component. When several spellings match, follow an exact selection from the user or project guide, or ask which one they intend.

        ```sh
        mb search --tag storage --meta status=current --view refs --limit 5
        mb search "nightly backups" --path-prefix /policies/ --view evidence --max-tokens 512
        ```

        ## 2. Verify and cite the passage

        Copy a returned `ref` into the command below. Read the surrounding section when conditions or exceptions could affect the answer. Keep the `ref` with your citation so another reader can reopen the same version while it is retained.

        ```sh
        mb get --ref "$ref" --context section --max-tokens 1024
        ```

        If `truncated` is true, narrow the query or raise the budget when you need more context. `--limit` caps distinct documents. `--max-tokens` counts one unit per UTF-8 byte of the entire compact JSON response, including the final newline.

        Use `mb recall "nightly backups" --tag storage --max-bytes 4096` when you need recorded source URLs and character offsets alongside passages. Reopen the full retained revision with `mb get --id "$document_id" --version "$cited_version"`, using the returned ID and version.

        ## 3. Save durable findings and link their sources

        ### Keep text formats and paths consistent

        When storing data in Markdown or other text files, follow the project's conventions. Check the project guide, index and similar records first. If the format is unclear, document it in the project guide or link to the existing specification. Keep the detail proportional to the work. A short rule and one example may suffice.

        Make it clear where each kind of record belongs, how to name it, which fields or sections it needs, and when to update an existing record or create and index a new one. For example, if the index points to `notes/deployment.md`, add a deployment clarification there using the existing headings. Reuse the exact path so different agents maintain one record. In a read-only task, suggest missing guidance without writing it.

        ### Record findings and evidence

        Record decisions, findings, dates, and sources under descriptive `.md` paths. Use `--markdown` to index an extensionless note. Add tags and metadata with `--tag` and `--meta` or with simple YAML properties. Keep credentials and transient logs out of the store.

        ```sh
        mb put /decisions/backups.md 'Follow [[/policies/Retention.md#^keep-last]].' --tag storage --if-version 0
        mb links /decisions/backups.md
        mb links /policies/Retention.md --incoming --block keep-last
        mb get /policies/Retention.md --block keep-last
        ```

        The wikilink points to a paragraph marked `^keep-last`. A relative Markdown link such as `[Policy](../policies/Retention.md)` points to the policy document. If a link is unresolved, check the target and anchor. If a name is ambiguous, use its full path. A resolved link follows its target when it moves and reads against its current body. A standalone block ID after a closed top-level fence labels its literal contents. Use the exact verified evidence reference in `[Source](metabrain-ref:REF)` to link to the retained passage in MetaBrainExplorer.

        Use `--ref-id` for an explicit relationship to a document, `--ref-path` for a location, and `--ref-url` for an external source.

        ## 4. Update existing notes safely

        Read the current document before editing. Set `current_version` from that read and use `--body-only --if-version` to preserve the note's other fields and guard against concurrent edits. For a focused edit, check a unified diff before applying it.

        ```sh
        mb get /decisions/backups.md
        mb put /decisions/backups.md --body-file revised.md --body-only --if-version "$current_version"
        mb patch /decisions/backups.md --patch-file change.diff --check
        mb patch /decisions/backups.md --patch-file change.diff
        ```

        After editing linked notes, run `mb lint /decisions --format text` to find missing or ambiguous document targets and anchors. Omit the path to audit the whole store. Use `--orphans` to include Markdown notes with no indexed backlink from another document, or `--strict` to exit with status 3 when the selected checks find a problem.

        Record claims on the decision note with a stable UUID, state, and supporting or contradicting revision references. For sources created in the same operation, inspect the draft to obtain their IDs, add the claims, then inspect the completed proposal. Use `mb lint PROJECT --format text` to find stale or missing evidence.

        Preserve original bytes with `mb source stage FILE --origin ORIGIN`. Put the returned capture in the source document’s `sourceCapture` field. Recover it with `mb source export PATH --version N --output FILE`.

        For a source and decision that must appear together, inspect their full replacements with `mb operation inspect operation.json > preview.json`, check the target paths, IDs, and versions, then use `mb operation apply preview.json`. Use `--check-citations` on inspection to verify proposed links and their passages. Use `mb lint PATH --references` to distinguish live store links, retained evidence, and URL references. Only `--check-external` makes HTTP requests. If a requested write conflicts, reread and rebuild against the current versions. Retry the original preview if the response was lost.

        ## 5. Work in a project wiki

        If the metaBrain skills are installed in your agent, start with `$metabrain-wiki` in Codex or `/metabrain-wiki` in Claude Code. Give it the virtual project root, such as `/projects/atlas`. It checks for project configuration, a project index, and a recent-activity note. For an existing project, it identifies occupied paths and applies missing setup when requested. A preview request returns proposed changes. Read the store and project guidance before proposing changes.

        Use `metabrain-wiki-cli` to resolve the wiki and keep the returned root and connection through verification. The optional `~/.metabrain/remote.metabrain` supports exact bindings and opt-in `sharedProjects` discovery from the server’s `/projects/_catalog.json`. Use the canonical spelling returned for project names and aliases. Explicit selections and exact bindings take precedence. Select local access explicitly when offline, and report a failed remote lookup before proceeding. Keep personal and team wikis separately bound. Ordinary `mb` commands do not read this file.

        For a new shared wiki, select its exact `/projects/<name>` root and server, set it up, then have the operator register it in the server catalog. Keep project decisions, research, notes, and evidence under that root and cross-project navigation under a separately bound `/software-portfolio` wiki. Keep the wiki's operation entry with the changes it describes in the reviewed operation.

        Ask the wiki skill to enable autonomous maintenance for a project. Its project guide records the scope. On ingest the agent follows the catalog and evidence, updates affected summaries and navigation in one versioned operation, and records the reason. Ask what changed to inspect retained revisions, or ask to undo an operation to prepare a compensating edit. Pause maintenance through the same skill.

        For example, ask `metabrain-wiki-ingest` to capture two design reviews and save a decision that cites both. The skill verifies the proposed citations, applies one versioned operation, and reports the result. In a fresh session, ask `metabrain-wiki-query` for a Deep answer using the same project root. It can reopen both retained passages, connect related notes, and identify unresolved disagreement. Ask `metabrain-save` separately if you want to preserve a specific conclusion.

        For preferences shared across projects, select a dedicated personal wiki root and use `metabrain-personal-double` to create or consult the owner profile. Use `metabrain-personal-double-maintain` to enable updates from approved sources, apply corrections, or pause upkeep.

        Use `metabrain-reconcile` to compare a local wiki with its shared counterpart. Specify the destination before applying changes. Use `metabrain-upload` to consolidate selected local knowledge into the current remote wiki, preserving independent edits and reporting unresolved disagreements.

        Use `mb preview /projects/atlas/decisions.base --project /projects/atlas` to preview a saved table. Pass `--body-file` to inspect a local draft before proposing any store changes. The same command checks JSON Canvas boards.

        Use `mb man search` for CLI options. Use `mb ensure-guide` to install this guide in an existing store that lacks it.
        """ + "\n",
        metadata: ["guide-revision": "16"]
    )
}
