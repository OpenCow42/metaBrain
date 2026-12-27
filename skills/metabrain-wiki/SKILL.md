---
name: metabrain-wiki
description: Set up, adopt, or autonomously maintain a metaBrain project wiki and route requests to its skills.
---

# Select the wiki

- Establish the store, connection, and absolute virtual project root below `/`. Use the user's selection or a clearly established selection for this task. When inferring a root or creating wiki paths, [check sibling names for case variants](../metabrain-wiki-cli/SKILL.md#discover-the-stored-spelling) before treating a path as new. Normalize path separators and trailing slashes, reject dot segments, and use the selected exact root plus a slash to establish descendants.
- Before reading wiki content, [resolve and pin the connection](../metabrain-wiki-cli/SKILL.md) for this root. Use the root returned by the resolver. For a request to configure a shared wiki on a machine, follow the [machine setup](../metabrain-wiki-cli/references/remote.md). Pass the resolved selection to every delegated skill.
- Read the virtual `/AGENTS.md`, then `<root>/AGENTS.md` if present. Preserve both documents. Read `<root>/_wiki/config.json` when present and use its version and mode. Treat unreadable documents, connection failures, and malformed configuration as errors. A missing optional guide is fine.
- Verify the selected store exists before inspecting it. A missing store requires a separate initialization request. Use the selected store and connection for the whole workflow. For a selected HTTPS connection, follow the [CLI guide](../metabrain-wiki-cli/SKILL.md) and check the server's store identity in reviewed previews. Network research requires the user's authorization.

# Set up or adopt a project wiki

When the shared catalog reports an unregistered project, verify the intended destination before setup. A new shared wiki uses an explicitly selected server and exact `/projects/<name>` root. After verifying setup, follow the [registration workflow](../metabrain-wiki-cli/references/remote.md#register-shared-projects) when asked to make it discoverable. To create a local-only wiki, pin its local destination explicitly.

1. List the selected subtree recursively, including virtual folders. The config is a JSON document body with `{"version":1,"mode":"generic"}` for a new wiki. The recognized mode values are `generic`, `lyt`, `para`, and `zettelkasten`. Report an invalid config or unsupported version before proposing changes. Preserve a valid config and its existing mode.
2. Reserve `<root>/index.md` for project navigation, `<root>/_wiki/recent.md` for an activity summary, and `<root>/_wiki/operations/` for append-only operation notes. Preserve an existing Markdown project index as-is and identify it as adopted in the preview. Preserve an existing Markdown recent summary when the project has a valid config. For first-time adoption, an occupied recent path or operation directory requires the user to resolve the conflict before setup. An unexpected file at a required directory (including the root or its ancestors), directory at a required file path, content at the new operation path, or conflicting content in a reserved location blocks setup. Inspect exact paths as well as the listing. Report conflicts with their paths and preserve all existing project notes. If a config and both navigation documents already exist and are usable, report setup as complete without a write.
3. Propose only missing setup documents. Use a plain Markdown index and recent summary when creating them. Follow the [project conventions](../metabrain-wiki-cli/SKILL.md#follow-project-conventions) when drafting a new index. Link to the wiki's own filing rules if present. Otherwise include a short filing and format example consistent with the selected mode and any adopted records. Leave an adopted index intact and report any missing guidance. Add one ordinary Markdown record at `<root>/_wiki/operations/<operation-UUID>.md` in the same operation. Use the operation's UUID in its name, record the date, purpose and changed paths, and link to related notes. Link the new recent summary to this record. Historical operation notes are never changed by this workflow.
4. Draft a JSON operation with `operationID` (a fresh UUID), `project` (`{"rawValue":"<root>"}`), and a `documents` array. Each entry contains `path` (`{"rawValue":"/full/virtual/path"}`), `body` (a string, including for JSON content), `tags` (array), `metadata` (object), and `references` (array). Save the draft and preview outside the store in local temporary files.
5. Run `mb operation inspect` with the selected options and draft filename, saving its JSON output. Verify its `storePath` identifies the selected store (accounting for filesystem aliases), and review its `storeIdentity`, project, and targets. Setup creates documents only: every target must be version zero with no document ID. If a target appeared during planning, stop and report the new collision. Present the additions, adopted documents, conflicts, and selected store, connection, and root.
6. Apply the inspected preview with `mb operation apply` when the user asks to set up or adopt the wiki. For an explicit preview, report the proposed changes. On a conflict, reread and rebuild if the intended setup remains clear. After an uncertain response, retry the same preview to recover its receipt. Setup never uses `put`, moves, deletes, or pruning to resolve a collision.

# Enable, pause, or run maintenance

Follow [autonomous maintenance](references/maintenance.md) to enable or pause a project, process supplied sources under an enabled policy, catch up on project changes, or review and undo a past operation. An ordinary setup preserves the existing policy.

# Route a request

Use this skill for setup. Check the active host's available skills before handing off.

- [metabrain-reconcile](../metabrain-reconcile/SKILL.md) to compare a local and shared wiki, pull knowledge or reconcile both.
- [metabrain-upload](../metabrain-upload/SKILL.md) to consolidate local knowledge into the current remote wiki.
- [metabrain-personal-double](../metabrain-personal-double/SKILL.md) for a cross-project personal profile or a question about the owner's preferences.
- [metabrain-personal-double-maintain](../metabrain-personal-double-maintain/SKILL.md) for enabling, pausing or running maintenance on that profile.
- `metabrain-wiki-cli` for inspection and navigation.
- `metabrain-wiki-ingest` for supplied originals and claim evidence.
- `metabrain-wiki-query` for an answer grounded in the selected project.
- `metabrain-wiki-retrieve` for ranked passages and versioned references.
- `metabrain-autoresearch` for a bounded research dossier that starts with project evidence.
- `metabrain-defuddle` for an offline URL capture plan or capture of supplied HTML or Markdown.
- `metabrain-think` for a recommendation that weighs evidence and states how to test the decision.
- `metabrain-wiki-lint` for an audit or a selected repair.
- `metabrain-wiki-mode` for a filing suggestion or a reviewed change to the filing mode.
- `metabrain-wiki-fold` for a summary of raw operation-log entries.
- `metabrain-save` for preserving the user's selected answer or insight.
- `metabrain-canvas` for inspecting a JSON Canvas board or previewing an added node.
- `metabrain-markdown` for working with Markdown properties, links, passages, and embeds.
- `metabrain-bases` for inspecting or editing a saved table.

If the requested skill is unavailable, say so and identify any supported read on the selected connection that matches the request.
