---
name: metabrain-upload
description: Upload selected local metaBrain knowledge to a shared server by checking the live remote wiki and consolidating additions with its existing notes and evidence.
---

# Upload local knowledge

Use this for one-way contributions from this machine. Keep local documents and history unchanged. A request to preview, plan or compare stays read-only. For a pull or two-way merge use [reconcile](../metabrain-reconcile/SKILL.md).

1. Establish the exact local wiki or selected subset and the intended shared wiki using [both connections](../metabrain-reconcile/SKILL.md#select-two-copies). Report the HTTPS origin and destination root without credentials. A request to upload a project covers that project's selected knowledge alone. Exclude credentials, device-only details, protected content and unrelated personal material. Transfer personal knowledge only for an explicitly selected profile and audience. Everyone with the server token can access the entire database.
2. Run the [live comparison](../metabrain-reconcile/SKILL.md#compare-current-knowledge) on every invocation, even after an earlier preview. Load the remote guides, catalog and current candidate pages before drafting. Find equivalent or renamed topics and inspect their evidence. Never treat a failed search, outdated cache or a local-only filename as proof a remote creation is appropriate.
3. Follow [consolidation and guarded writes](../metabrain-reconcile/references/consolidate.md) with the remote as the only destination. Integrate complementary details into existing pages, skip facts already represented and protect remote edits. Report unresolved differences separately. For a preview show the proposed mapping and changes locally without sending drafts or staging files.
4. An upload request authorizes the scoped remote write. Refresh live matches, rebuild on conflicts, apply the inspected remote operation and verify it against the source. Report what was created, consolidated, skipped or deferred and identify the remote receipt. If the remote becomes unavailable, stop and retain the last verified state. Never substitute a local write or queue a later upload.
