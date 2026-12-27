---
name: metabrain-personal-double
description: Create, adopt, or consult a personal metaBrain wiki of the owner's preferences, decisions, and working habits across projects.
---

For a profile request across workspaces, resolve the owner's [personal binding](../metabrain-wiki-cli/SKILL.md) with `--personal` before reading. Honor an explicit selection. Keep the profile separate from any current project's connection and verify the owner on the selected wiki. A request to consult it does not authorize copying preferences or sources into another store.

# Create or adopt

1. Establish whose profile this is and the owner's selected store, connection and dedicated virtual wiki root. A root such as `/personal` can sit alongside project wikis. Use the [wiki setup workflow](../metabrain-wiki/SKILL.md) for guide discovery, exact path spelling, adoption and collision checks. On an existing root, verify that its purpose and owner match before extending it. A planning or preview request covers inspection only.
2. Set up any missing wiki scaffolding first. Then use [reviewed writes](../metabrain-wiki-cli/references/reviewed-write.md) for the profile, catalog and guide. These operations can be resumed independently. Preserve existing filing conventions and human-authored text. For a fresh Generic wiki, use `entities/<owner>.md` as the entry point, with links to `notes/preferences.md` and `notes/decision-principles.md` as material becomes available. Adopt existing pages by role and exact path. Create a minimal owner page even if no preferences have been supplied.
3. Add a **Personal double** section to the virtual project `AGENTS.md` recording the owner, the actual entry and topic paths, and how to interpret the pages. Document or link to the profile’s [project conventions](../metabrain-wiki-cli/SKILL.md#follow-project-conventions) for naming sources and updating topic entries. When invoked for this root, direct ingest and maintenance to the [personal maintenance skill](../metabrain-personal-double-maintain/SKILL.md). Keep the packaged skills and examples free of the owner's data. Seed the live wiki only with the selected material, following the evidence and scope rules in that skill. Include the guide, available topic pages and owner entry in the wiki's navigation. Compare existing content on reruns and skip unchanged operations.
4. If the owner also requests autonomous upkeep, enable it under the same root using the maintenance skill. A profile can be created or consulted without enabling standing writes. For cross-project use, give the owner the exact store, connection, root and entry path a future session should read. Edit host-wide instructions only on request.

# Consult

Start at the recorded entry point and use the [query workflow](../metabrain-wiki-query/SKILL.md) to reopen relevant evidence. Read the preference's scope, exceptions, and any newer correction before applying it to the current situation. For “what would I choose?”, cite the owner's actual statements or comparable decisions, identify what you extrapolated, and say when the wiki has insufficient evidence. A profile query is read-only. The profile supplies context for a recommendation. Taking an action on the owner's behalf requires authority from the task.
