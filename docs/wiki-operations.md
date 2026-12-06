# Work with project wikis from the CLI

Use reviewed operations to write related notes together, retain original files,
and inspect or undo wiki changes. These commands work on a selected metaBrain
store. For agent-led setup and day-to-day use, see
[Use metaBrain with Codex or Claude Code](skills.md).

## Commit related notes together

Create an operation file such as `operation.json` with a fresh UUID for each logical change. Each document is a full replacement with the same field semantics as `put`. The project is a virtual directory below the store root. All document paths must be unique descendants of it.

```json
{
  "operationID": "a744f24c-317e-4e89-a1d4-cff18c642a54",
  "project": {"rawValue": "/projects/atlas"},
  "documents": [
    {"path": {"rawValue": "/projects/atlas/review.md"}, "body": "Support offline work. ^offline", "tags": [], "metadata": {}, "references": []},
    {"path": {"rawValue": "/projects/atlas/decision.md"}, "body": "See [[/projects/atlas/review.md#^offline]].", "tags": [], "metadata": {}, "references": []}
  ]
}
```

```sh
mb operation inspect operation.json > preview.json
cat preview.json
mb operation apply preview.json
```

Inspection records the canonical store path, store identity, expected document IDs and versions, and a SHA-256 digest. Apply uses the reviewed file. Changed targets cause a conflict before any proposed note is written. After a lost response, submit the **same preview** to recover the committed receipt, even if the documents have since changed. The CLI reads these files locally in either connection mode.

## Review and undo wiki maintenance

Enable autonomous maintenance with the wiki skill and select the managed sources and pages. During ingest the agent updates the affected synthesis, citations and catalog as a single operation. To see the impact of a source change, run the following against the same store and connection. Replace `UUID` with an ID from history.

```sh
mb operation changes /projects/atlas
mb operation history --project /projects/atlas
mb operation review UUID --project /projects/atlas
mb operation undo UUID --project /projects/atlas > undo-preview.json
mb operation apply undo-preview.json
```

Review includes the receipt, before and after revision numbers, retained snapshots, current page and line edits. Undo creates a preview for a new operation. Applying it preserves independent later edits, retires newly created pages with `wiki-status=retired`, and preserves original evidence and append-only wiki logs. Overlapping edits, revisions outside retention, and unsupported legacy receipts produce an explanation. Inspect the preview after a conflict and replan on current revisions. Retry the identical apply after an uncertain response. [Maintenance skill and checkpoints](../skills/metabrain-wiki/references/maintenance.md)

## Record claims and evidence

Use a project operation to attach claims to a decision note. Each claim has its own ID, state, and supporting or contradicting versioned passages. The CLI and daemon return claims on current and historical reads. Run `mb lint PROJECT --format text` to check whether the cited passages and source assessments still support the recorded decision. [Worked example and acceptance rules](claim-evidence.md)

## Capture and recover an original file

Stage the original before inspecting the operation. This example attaches a local `review.pdf` to the first note in the operation above. It uses `jq` and `uuidgen`. Supply the file's origin and, if text was extracted for the note, the method used. An opaque binary can have an empty note body.

```sh
mb source stage review.pdf --origin "Design review, 2026-11-21" --media-type application/pdf > capture.json
jq --arg id "$(uuidgen)" --slurpfile capture capture.json '.operationID = $id | .documents[0].sourceCapture = $capture[0]' operation.json > ingest.json
mb operation inspect ingest.json > preview.json
mb operation apply preview.json
mb source export /projects/atlas/review.md --output recovered.pdf
cmp review.pdf recovered.pdf
```

Staging saves the original under its SHA-256 digest. Applying the operation attaches the original and its provenance to the note revision. A second note can cite the same file under a different origin while sharing the stored bytes. A move preserves the attachment. Export accepts a current path or `--id ID` and an optional retained `--version N`. The destination is replaced after the complete file passes verification. The same commands work with a directly opened store or a daemon.

## Preview a wiki board or saved view

```sh
mb preview /projects/atlas/review.canvas --project /projects/atlas
mb preview /projects/atlas/reviews.base --project /projects/atlas --body-file reviews.base
```

Pass the exact virtual path strictly below an explicit project root. The command reads the current saved body, or uses a local UTF-8 draft with `--body-file`. It prints one JSON board object for `.canvas` or an array of table views for `.base`. A saved-view definition must pass validation before the command loads the project's current rows. Preview leaves stored content and read counts unchanged. [Wiki formats and workflows](skills.md)
