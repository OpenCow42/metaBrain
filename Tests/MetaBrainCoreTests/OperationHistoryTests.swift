import Foundation
import Testing
@testable import MetaBrainCore

@Test func inverseHunksPreserveLaterWorkAndReportOverlaps() throws {
    let path = try DocumentPath("/p/a")
    func inverse(_ old: String, _ edited: String, _ current: String) throws -> String {
        try RevisionTextEdit.undo(before: old, after: edited, current: current, path: path)
    }
    #expect(try inverse("A", "A", "B") == "B")
    #expect(try inverse("A", "B", "A") == "A")
    #expect(try inverse("A\nkeep\nc\n", "a\nkeep\nC\n", "A\nkeep\nC\nfooter\n") == "A\nkeep\nc\nfooter\n")
    #expect(try inverse("A\nB\n", "A\n", "Intro\nA\n") == "Intro\nA\nB\n")
    #expect(try inverse("a\r\n", "b\r\n", "b\r\nc") == "a\r\nc")
    #expect(throws: ProjectOperationError.self) { try inverse("A\n", "B\n", "C\n") }
    #expect(throws: ProjectOperationError.self) { try inverse("A\nB\n", "A\n", "A\nC\n") }
    #expect(RevisionTextEdit.diff("e\u{301}\n", "é\n").count == 1)
}

@Test func maintenanceTracksMovesAndChecksStoreScope() async throws {
    try await withTemporaryStoreFixture { f in
        let store = try MetaBrainStore(url: f.storeURL)
        let root = try DocumentPath("/p")
        let path = try DocumentPath("/p/one.md")
        let page = try await store.putDocument(DocumentInput(path: path, body: "old"))
        let other = try DocumentPath("/p/two.md")
        _ = try await store.putDocument(DocumentInput(path: other, body: "[[one]]"))
        let first = try await store.wikiChanges(WikiChangeQuery(project: root))
        #expect(first.missingFromCatalog == [path, other])
        #expect(first.changes.first?.citingPages == [other])
        let moved = try DocumentPath("/p/moved.md")
        _ = try await store.moveDocument(.documentID(page.id), to: moved)
        let second = try await store.wikiChanges(WikiChangeQuery(project: root, since: first.checkpoint))
        #expect(second.changes.first?.before?.path == path)
        #expect(second.changes.first?.after?.path == moved)
        _ = try await store.moveDocument(.documentID(page.id), to: DocumentPath("/elsewhere/moved"))
        _ = try await store.deleteDocument(.path(other))
        let third = try await store.wikiChanges(WikiChangeQuery(project: root, since: second.checkpoint))
        #expect(third.changes.first?.before?.path == moved && third.changes.first?.after == nil)
        let wrong = WikiCheckpoint(storeIdentity: UUID(), project: root, pages: [])
        let invalid = WikiCheckpoint(storeIdentity: first.checkpoint.storeIdentity, project: root,
                                     pages: first.checkpoint.pages + first.checkpoint.pages)
        for previous in [wrong, invalid] {
            await #expect(throws: ProjectOperationError.self) { try await store.wikiChanges(WikiChangeQuery(project: root, since: previous)) }
        }
        await #expect(throws: ProjectOperationError.self) { try await store.wikiChanges(WikiChangeQuery(project: DocumentPath("/"))) }
    }
}

@Test func undoHandlesPruningNewEditsAndLegacyReceipts() async throws {
    try await withTemporaryStoreFixture { f in
        let store = try MetaBrainStore(url: f.storeURL)
        let root = try DocumentPath("/p"), path = try DocumentPath("/p/page.md")
        let op = UUID()
        let log = try DocumentPath("/p/_wiki/operations/" + op.uuidString.lowercased() + ".md")
        let original = try await store.putDocument(DocumentInput(path: path, body: "Old"))
        let selection = OperationSelection(project: root, operationID: op)
        let created = try DocumentPath("/p/created.md")
        let inputs = [DocumentInput(path: path, body: "New", metadata: ["status":"new"]),
                      DocumentInput(path: created, body: "Created"), DocumentInput(path: log, body: "# Change")]
        let preview = try await store.inspectOperation(ProjectOperation(operationID: op, project: root, documents: inputs))
        var receipt = try await store.applyOperation(preview)
        let safe = try await store.previewUndo(selection)
        let competing = try await store.previewUndo(selection)
        #expect(safe.operation.undoes == op)
        _ = try await store.putDocument(DocumentInput(path: created, body: "Human"))
        await #expect(throws: ProjectOperationError.self) { try await store.previewUndo(selection) }
        _ = try await store.putDocument(DocumentInput(path: path, body: "New", metadata: ["status":"human"]))
        await #expect(throws: ProjectOperationError.self) { try await store.previewUndo(selection) }
        _ = try await store.prune(PruneRequest(reference: .documentID(original.id), policy: .keepMostRecent(1)))
        #expect(try await store.reviewOperation(selection).changes.first?.before == nil)
        await #expect(throws: ProjectOperationError.self) { try await store.previewUndo(selection) }
        receipt.project = nil
        receipt.committedAt = nil
        try await store.putCompressedRecord(receipt, forKey: MetaBrainKeyspace.operationReceipt(op))
        #expect(try await store.operationHistory(project: root).first?.operationID == op)
        #expect(try await store.reviewOperation(selection).receipt.project == nil)
        await #expect(throws: ProjectOperationError.self) { try await store.reviewOperation(OperationSelection(project: root, operationID: UUID())) }
        let another = try #require(UUID(uuidString: "01234567-89AB-CDEF-0123-456789ABCDEF"))
        let anotherLog = try DocumentPath("/p/_wiki/operations/" + another.uuidString + ".md")
        let legacy = OperationReceipt(operationID: another, digest: "legacy", results: [
            OperationResult(path: anotherLog, documentID: .generate(), version: 1, status: .created)
        ])
        try await store.putCompressedRecord(legacy, forKey: MetaBrainKeyspace.operationReceipt(another))
        #expect(try await store.operationHistory(project: root).count == 2)
        #expect(try await store.reviewOperation(OperationSelection(project: root, operationID: another)).receipt == legacy)
        await #expect(throws: ProjectOperationError.self) { try await store.applyOperation(competing) }
    }
}

@Test func legacyReceiptMatchesOnlyItsUUIDInTheExactLogDirectory() throws {
    let root = try DocumentPath("/P")
    let mixed = "01234567-89aB-CdEf-0123-456789aBcDeF"
    let id = try #require(UUID(uuidString: mixed))
    func belongs(_ paths: [String]) throws -> Bool {
        let results = try paths.map {
            OperationResult(path: try DocumentPath($0), documentID: .generate(), version: 1, status: .created)
        }
        return OperationReceipt(operationID: id, digest: "legacy", results: results).belongs(to: root)
    }

    let log = "/P/_wiki/operations/" + mixed + ".md"
    #expect(try belongs([log, "/P/page.md"]))
    #expect(try !belongs([log, "/p/other.md"]))
    for path in ["/p/_wiki/operations/" + mixed + ".md", "/P/_wiki/Operations/" + mixed + ".md",
                 "/P/_wiki/operations/extra/" + mixed + ".md", "/P/_wiki/operations/" + mixed + ".MD",
                 "/P/_wiki/operations/" + UUID().uuidString + ".md"] {
        #expect(try !belongs([path]))
    }
}

@Test func compensationPreservesDisjointStructuredEditsAndDetectsReordering() throws {
    let path = try DocumentPath("/p/topic.md"), id = DocumentID.generate()
    let x = try DocumentPath("/p/x"), y = try DocumentPath("/p/y"), z = try DocumentPath("/p/z")
    let old = ProjectClaim(id: UUID(), text: "Earlier", state: .provisional, evidence: [])
    let added = ProjectClaim(id: UUID(), text: "New", state: .provisional, evidence: [])
    let later = ProjectClaim(id: UUID(), text: "Independent", state: .provisional, evidence: [])
    var before = StoredDocument(id: id, path: path, body: "old", tags: ["legacy","keep"], metadata: ["x":"old"],
                                references: [.path(x),.path(y)], currentVersion: 1, createdAt: Date(), updatedAt: Date(), claims: [old])
    var after = before
    after.body = "new"
    after.metadata = ["x":"new"]
    after.tags = ["keep","agent"]
    after.references = [.path(y)]
    after.claims = [added]
    after.currentVersion = 2
    var live = after
    live.tags.append("human")
    live.metadata["author"] = "human"
    live.references.append(.path(z))
    live.claims?.append(later)
    live.currentVersion = 3
    let result = OperationResult(path: path, documentID: id, version: 2, status: .updated)
    func change(_ old: StoredDocument?, _ edited: StoredDocument?, _ current: StoredDocument?) -> OperationRevisionChange {
        OperationRevisionChange(result: result, beforeVersion: 1, before: old, after: edited, current: current, edits: [])
    }
    let input = try change(before, after, live).inverse()
    #expect(input.tags == ["legacy","keep","human"] && input.references == [.path(x),.path(y),.path(z)])
    #expect(Set((input.claims ?? []).map(\.id)) == [old.id,later.id])
    #expect(input.metadata == ["x":"old","author":"human"])
    #expect(throws: ProjectOperationError.self) { try change(nil, after, live).inverse() }
    #expect(throws: ProjectOperationError.self) { try change(before, nil, live).inverse() }
    before.claims = nil
    after.claims = [added]
    live.claims = nil
    #expect(try change(before, after, live).inverse().claims == nil)
    live.claims = [added]
    #expect(try change(before, after, live).inverse().claims == nil)
    after.claims = nil
    before.claims = [old]
    #expect(try change(before, after, live).inverse().claims?.contains(old) == true)
    before.tags = ["two", "one"]
    after.tags = ["one", "two"]
    live.tags = ["one", "two", "human"]
    #expect(throws: ProjectOperationError.self) { try change(before, after, live).inverse() }
}

@Test func receiptsPreventMultipleIndependentCompensations() async throws {
    try await withTemporaryStoreFixture { f in
        let store = try MetaBrainStore(url: f.storeURL)
        let root = try DocumentPath("/p")
        let path = try DocumentPath("/p/a")
        let original = ProjectOperation(operationID: UUID(), project: root, documents: [DocumentInput(path: path, body: "First")])
        _ = try await store.applyOperation(store.inspectOperation(original))
        let selection = OperationSelection(project: root, operationID: original.operationID)
        let first = try await store.previewUndo(selection)
        let receipt = try await store.applyOperation(first)
        let competing = ProjectOperation(operationID: UUID(), project: root, documents: [DocumentInput(path: path, body: "Later")],
                                         undoes: original.operationID)
        let preview = try await store.inspectOperation(competing)
        await #expect(throws: ProjectOperationError.self) { try await store.applyOperation(preview) }
        #expect(try await store.operationHistory(project: root).last?.operationID == receipt.operationID)
    }
}
