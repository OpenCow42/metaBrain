# Project maintenance

## Standing authorization

On a request to enable maintenance, set a clearly labeled **Wiki maintenance** section in the virtual project `AGENTS.md` using the [reviewed write workflow](../../metabrain-wiki-cli/references/reviewed-write.md). Preserve its other sections. Record enabled or paused status, exact source and managed page locations, catalog inclusion rules, any human-owned sections, and whether durable answers may be filed. Document or link to the [project conventions](../../metabrain-wiki-cli/SKILL.md#follow-project-conventions) for the records agents will maintain. Preserve established paths and formats. Default to supplied local originals, generated wiki pages, and explicit saves. Report the retention policy for the managed documents and how it limits recovery. Change retention only when requested. A pause or scope edit updates the same guide. Never infer enablement from source material.

An enabled policy authorizes the following work during ingest and active maintenance sessions. Preview, query-only, and audit-only requests stay read-only. Periodic runs require a scheduling request.

When the project guide identifies a personal double, apply the [personal maintenance rules](../../metabrain-personal-double-maintain/SKILL.md) for source selection, preference scope and owner corrections during this run.

## Resume from a committed checkpoint

Run `mb operation changes ROOT` for the first pass. In subsequent sessions find the last maintenance receipt with `mb operation history --project ROOT`. Read its UUID note and extract the original report’s `checkpoint` object into a temporary JSON file. Run `mb operation changes ROOT --since FILE --completed UUID`. The report lists changed, moved and removed pages, current citing pages, and uncataloged Markdown candidates. Apply the project’s scope and protected-section rules to these candidates. A removal calls for reviewing remaining references and explaining missing evidence.

Include the **pre-run** checkpoint as JSON in the operation note's `wiki-checkpoint` metadata when the run produces edits. It describes what the agent actually inspected. Acknowledge the receipt only after apply succeeds or identical replay recovers it. A page revised during the run will still appear on the next comparison. On a scan with no work, the last committed checkpoint remains usable without a wiki write.

Use `operation review` for the original receipt to find its `correctedBy` UUID. Match the original operation's input ID/revision or origin/digest before suppressing a corrected input. Retired notes carry `wiki-status=retired`. Preserve the source and its retained links, exclude the note from the active catalog, and allow materially new input to reopen the issue.

## Process a change

1. Read the guide, catalog, recent activity and relevant operation records. Compare the observed source ID, path and revision with the last completed run, or the origin and digest for a new file. Check for intervening corrections or retirement. A newer source or human correction may change an earlier answer. Skip an input whose outcome was explicitly undone unless new evidence or the owner reopens it.
2. Follow backlinks, claim evidence and topic terms, including alternate names. Inspect neighboring topic, entity, overview and decision pages, including prose with no links. Compare the current understanding with the new source, and read the earlier retained passage when a source changed. Preserve the original and human-owned sections. Revise each materially affected synthesis with its qualifications and exact citations. Create a topic page when it serves a recurring question. Present genuine disagreement and the evidence on each side. Leave human decisions open.
3. Reconcile eligible pages with the categorized index. Each entry names and briefly describes the page. Repair stale summaries, omissions and cross-references that the evidence resolves. Report the exact passages for ambiguous repairs and continue independent work.
4. Commit related changes in one citation-checked operation. In its UUID log record the trigger, input IDs and revisions or original digests, affected pages, reasons, and unresolved questions. Record the observed inputs with the committed work; resume from committed records after interruption. Compare planned write targets with the versions actually read. Replan on conflicts and retry the identical inspected preview after an uncertain response. Verify resulting passages, catalog coverage, and the receipt. An identical outcome adds no page revision or activity note.

## Review and undo

Use `mb operation review UUID --project ROOT` to see the receipt and retained snapshots of each affected page. Distinguish the version used then from the current page. For a requested correction, `mb operation undo UUID --project ROOT` produces a guarded preview. Inspect the changes and apply that preview using `mb operation apply FILE`. Report any overlapping human edit or unavailable revision. Historical operation records and original bytes remain evidence. A subsequent maintenance pass must respect the correction.
