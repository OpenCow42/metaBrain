import Foundation
import Testing
@testable import MetaBrainCore

/// Commits a separate writer's changes after the reader has acquired its snapshot.
private actor SnapshotInterleaving {
    private var change: (@Sendable () async throws -> Void)?
    private(set) var captures = 0

    func afterNextCapture(_ change: @escaping @Sendable () async throws -> Void) {
        self.change = change
        captures = 0
    }

    func didCapture() async {
        captures += 1
        guard let change else { return }
        self.change = nil

        let (finished, signal) = AsyncStream<Result<Void, any Error>>.makeStream()
        Task.detached {
            do {
                try await change()
                signal.yield(.success(()))
            } catch {
                signal.yield(.failure(error))
            }
        }
        let timeout = Task {
            try await Task.sleep(for: .seconds(10))
            signal.finish()
        }
        var events = finished.makeAsyncIterator()
        if let result = await events.next() {
            if case let .failure(error) = result { Issue.record(error) }
        } else {
            Issue.record("The writer could not commit while the reader held its snapshot.")
        }
        timeout.cancel()
        signal.finish()
    }
}

@Test(arguments: [false, true])
func snapshotUntrackedGetKeepsIdentityBodyAndAccessMetadata(readByID: Bool) async throws {
    try await withTemporaryStoreFixture { fixture in
        let interleaving = SnapshotInterleaving()
        let store = try MetaBrainStore(url: fixture.storeURL, afterReadSnapshot: { await interleaving.didCapture() })
        let path = try DocumentPath("/project/note")
        let archived = try DocumentPath("/archive/note")
        let original = try await store.putDocument(DocumentInput(path: path, title: "Original", body: "before"))
        let reference: DocumentReference = readByID ? .documentID(original.id) : .path(path)
        let before = try #require(try await store.getDocumentEntry(reference, trackingRead: false))
        #expect(before.entryMetadata.access.readCount == 0)

        await interleaving.afterNextCapture {
            _ = try await store.moveDocument(.documentID(original.id), to: archived)
            _ = try await store.getDocument(.path(archived), trackingRead: true)
            _ = try await store.putDocument(DocumentInput(path: path, body: "replacement"))
        }
        let during = try await store.getDocumentEntry(reference, trackingRead: false)
        #expect(await interleaving.captures == 1)
        #expect(during == before)

        let moved = try #require(try await store.getDocumentEntry(.documentID(original.id), trackingRead: false))
        #expect(moved.document.path == archived)
        #expect(moved.document.currentVersion == 2)
        #expect(moved.entryMetadata.access.readCount == 1)
        let replacement = try #require(try await store.getDocument(.path(path), trackingRead: false))
        #expect(replacement.id != original.id)
        #expect(replacement.body == "replacement")
    }
}

@Test(arguments: [DocumentDumpVersionSelection.current, .allRetained])
func snapshotDumpKeepsSubtreeMembershipAndRetainedVersions(selection: DocumentDumpVersionSelection) async throws {
    try await withTemporaryStoreFixture { fixture in
        let interleaving = SnapshotInterleaving()
        let store = try MetaBrainStore(url: fixture.storeURL, afterReadSnapshot: { await interleaving.didCapture() })
        let project = try DocumentPath("/project")
        let leaf = try DocumentPath("/project/nested/note")
        let archive = try DocumentPath("/archive/note")
        let added = try DocumentPath("/project/new/leaf")
        _ = try await store.putDocument(DocumentInput(path: project, body: "index"))
        let original = try await store.putDocument(DocumentInput(path: leaf, body: "first", retention: .keepAll))
        _ = try await store.putDocument(DocumentInput(path: leaf, body: "second"))
        let query = DocumentDumpQuery(path: project, versionSelection: selection)
        let before = try await store.dump(query)
        let history = before.filter { $0.documentID == original.id }
        #expect(history.map(\.version) == (selection == .allRetained ? [1, 2] : [2]))
        #expect(history.filter(\.isCurrent).map(\.version) == [2])

        await interleaving.afterNextCapture {
            _ = try await store.moveDocument(.documentID(original.id), to: archive)
            _ = try await store.removeVersion(documentID: original.id, sequence: 1)
            _ = try await store.putDocument(DocumentInput(path: added, body: "new branch"))
        }
        let during = try await store.dump(query)
        #expect(await interleaving.captures == 1)
        #expect(during == before)

        let after = try await store.dump(query)
        #expect(Set(after.map(\.path)) == Set([project, added]))
        #expect(try await store.getDocument(.documentID(original.id), version: 1) == nil)
    }
}

@Test func closingStoreReleasesSnapshotWhileReadIsSuspended() async throws {
    try await withTemporaryStoreFixture { fixture in
        let interleaving = SnapshotInterleaving()
        let url = fixture.storeURL
        let store = try MetaBrainStore(url: url, afterReadSnapshot: { await interleaving.didCapture() })
        let path = try DocumentPath("/project/note")
        _ = try await store.putDocument(DocumentInput(path: path, body: "before"))
        await interleaving.afterNextCapture {
            await store.close()
            let reopened = try MetaBrainStore(url: url)
            _ = try await reopened.putDocument(DocumentInput(path: path, body: "after"))
            await reopened.close()
        }
        await #expect(throws: MetaBrainStoreError.operationFailed(message: "metaBrain store is closed.")) {
            try await store.getDocument(.path(path), trackingRead: false)
        }
        #expect(await interleaving.captures == 1)
        let reopened = try MetaBrainStore(url: url)
        #expect(try await reopened.getDocument(.path(path), trackingRead: false)?.body == "after")
    }
}

@Test(arguments: ["needle", "fieldmatch"])
func snapshotSearchKeepsFiltersChunksOutgoingLinksAndBacklinksTogether(term: String) async throws {
    try await withTemporaryStoreFixture { fixture in
        let interleaving = SnapshotInterleaving()
        let store = try MetaBrainStore(url: fixture.storeURL, afterReadSnapshot: { await interleaving.didCapture() })
        let project = try DocumentPath("/project")
        let path = try DocumentPath("/project/note.md")
        let target = try await store.putDocument(DocumentInput(path: DocumentPath("/project/target.md"), body: "target"))
        let cited = try await store.putDocument(DocumentInput(path: DocumentPath("/project/cited.md"), body: "cited"))
        let body = "[[/project/cited.md]]\n" + String(repeating: "before ", count: 600) + "needle qualified"
        let note = try await store.putDocument(DocumentInput(
            path: path, title: "Fieldmatch", body: body, tags: ["review"], metadata: ["status": "active"],
            references: [.documentID(target.id)]
        ))
        let source = try await store.putDocument(DocumentInput(
            path: DocumentPath("/project/source"), body: "source", references: [.documentID(note.id)]
        ))
        let citing = try await store.putDocument(DocumentInput(
            path: DocumentPath("/project/citing.md"), body: "[[/project/note.md]]"
        ))
        let query = SearchQuery(
            text: term, pathPrefix: project, tags: ["review"], metadata: ["status": "active"],
            includeLinkedDocuments: true, includeBacklinks: true
        )
        let before = try await store.search(query)
        let result = try #require(before.first)
        #expect(before.count == 1)
        #expect(result.documentID == note.id)
        #expect(!result.context.isEmpty)
        #expect(Set(result.linkedDocuments) == [.documentID(target.id), .documentID(cited.id)])
        #expect(Set(result.backlinks) == [.documentID(source.id), .documentID(citing.id)])

        await interleaving.afterNextCapture {
            _ = try await store.putDocument(DocumentInput(path: path, body: "needle revised", tags: ["archived"]))
            _ = try await store.deleteDocument(.documentID(source.id))
            _ = try await store.deleteDocument(.documentID(citing.id))
        }
        let during = try await store.search(query)
        #expect(await interleaving.captures == 1)
        #expect(during == before)
        #expect(try await store.search(query).isEmpty)
        let revised = try #require(try await store.search(SearchQuery(
            text: "needle", tags: ["archived"], includeLinkedDocuments: true, includeBacklinks: true
        )).first)
        #expect(revised.snippet == "needle revised")
        #expect(revised.linkedDocuments.isEmpty)
        #expect(revised.backlinks.isEmpty)
    }
}

@Test(arguments: [false, true])
func snapshotFilterOnlyRefsKeepMembershipAndWholeBodyRanges(useProperties: Bool) async throws {
    try await withTemporaryStoreFixture { fixture in
        let interleaving = SnapshotInterleaving()
        let store = try MetaBrainStore(url: fixture.storeURL, afterReadSnapshot: { await interleaving.didCapture() })
        let root = try DocumentPath("/project/report")
        let child = try DocumentPath("/project/report/child")
        let archived = try DocumentPath("/archive/report")
        let first = try await store.putDocument(DocumentInput(
            path: root, body: "same tree", tags: ["keep"], metadata: ["status": "active"]
        ))
        let second = try await store.putDocument(DocumentInput(
            path: child, body: "prior details", tags: ["keep"], metadata: ["status": "active"]
        ))
        let query = useProperties
            ? SearchQuery(text: "", tags: ["keep"], metadata: ["status": "active"])
            : SearchQuery(text: "", pathPrefix: root)
        let before = try await store.searchEvidence(query, view: .refs)
        #expect(before.items.map(\.ref) == [first, second].map {
            EvidenceReference(document: $0, location: .range(0..<$0.body.count))
        })
        await interleaving.afterNextCapture {
            _ = try await store.moveDocument(.documentID(first.id), to: archived)
            _ = try await store.putDocument(DocumentInput(path: archived, body: "archived"))
            _ = try await store.putDocument(DocumentInput(
                path: child, body: "new", tags: ["keep"], metadata: ["status": "active"]
            ))
        }

        let during = try await store.searchEvidence(query, view: .refs)
        #expect(await interleaving.captures == 1)
        #expect(during == before)
        let after = try await store.searchEvidence(query, view: .refs)
        #expect(after.items.map(\.ref) == [try EvidenceReference("\(second.id)@2#0-3")])
    }
}

@Test(arguments: [EvidenceSearchView.refs, .evidence])
func snapshotTextEvidenceKeepsRankedReferencesAndQuotations(view: EvidenceSearchView) async throws {
    try await withTemporaryStoreFixture { fixture in
        let interleaving = SnapshotInterleaving()
        let store = try MetaBrainStore(url: fixture.storeURL, afterReadSnapshot: { await interleaving.didCapture() })
        let path = try DocumentPath("/project/decision")
        let original = try await store.putDocument(DocumentInput(
            path: path, body: "Keep one index. However, use two during failover.", tags: ["review"]
        ))
        let query = SearchQuery(text: "index", pathPrefix: try DocumentPath("/project"), tags: ["review"])
        let before = try await store.searchEvidence(query, view: view)
        let hit = try #require(before.items.first)
        #expect(hit.ref.documentID == original.id)
        #expect(hit.ref.version == 1)
        #expect(hit.text == (view == .evidence ? original.body : nil))

        await interleaving.afterNextCapture {
            _ = try await store.putDocument(DocumentInput(path: path, body: "Rebuild the index.", tags: ["review"]))
        }
        let during = try await store.searchEvidence(query, view: view)
        #expect(await interleaving.captures == 1)
        #expect(during == before)
        let revised = try #require(try await store.searchEvidence(query, view: view).items.first)
        #expect(revised.ref.version == 2)
        #expect(revised.text == (view == .evidence ? "Rebuild the index." : nil))
        #expect(try await store.getEvidence(hit.ref).items.first?.text == original.body)
    }
}
