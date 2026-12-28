---
name: metabrain-save
description: Save the answer, decision, or insight the user selected into a metaBrain project wiki with its supporting evidence.
---

Pin the project with the [CLI skill](../metabrain-wiki-cli/SKILL.md) and use [reviewed wiki writes](../metabrain-wiki-cli/references/reviewed-write.md). File under the returned canonical root. If shared discovery reports an unregistered name, establish the intended destination before preparing a write.

- Identify the exact answer, conclusion, or excerpt the user selected. Preserve its wording, relevant qualifiers, and versioned citations. Leave unrelated turns and transcript material out. Use the [retrieval skill](../metabrain-wiki-retrieve/SKILL.md) to reopen cited passages and check project scope. Retain applicable support and contradiction and surface unavailable citations as such. Ask for the selected material if it is genuinely ambiguous.
- Check the [project conventions](../metabrain-wiki-cli/SKILL.md#follow-project-conventions) for the record type and format. Search the project by topic or note name first. Read a likely match at the exact path returned and use that path for an update. When a new note is appropriate, check its parent folder for the proposed filename and case variants before adding it to the draft. Skip an identical saved selection with the same evidence. Preserve existing fields and unrelated text. If maintaining structured claims, preserve their IDs and use verified references and accurate claim states.
- Keep verified retained references clickable in the saved Markdown with `[Source](metabrain-ref:REF)`. Inspect the chosen text, citations, destination, index, recent summary, and UUID log in one operation with `--check-citations`. Verify the returned retained passages before applying when asked to save. For a preview request, report the proposed changes.

During enabled maintenance, the [project maintenance policy](../metabrain-wiki/references/maintenance.md) may authorize filing a durable conclusion without another request. Use the same evidence and replay checks, and preserve human decisions as such.
