import Foundation
import LevelDBTyped
import LevelDBZstd
@testable import MetaBrainCore
import swift_leveldb
import Testing

private struct StoredNote: Codable, Equatable, Sendable {
    var id: String
    var title: String
    var body: String
}

private struct StoredDocumentRecordFixture: Codable, Equatable, Sendable {
    var document: StoredDocument
    var retention: VersionRetentionPolicy
}

private struct TreeRecordFixture: Codable, Sendable {
    var parentPath: DocumentPath
    var entry: DocumentTreeEntry

    init(path: String, hasChildren: Bool, document: StoredDocument? = nil) throws {
        let path = try DocumentPath(path)
        parentPath = try #require(path.parent)
        entry = DocumentTreeEntry(
            path: path,
            name: path.name,
            hasChildren: hasChildren,
            documentID: document?.id,
            createdAt: document?.createdAt,
            updatedAt: document?.updatedAt
        )
    }
}

private func storeTestCodec<Value: Codable & Sendable>(
    options: MetaBrainStoreOptions,
    for type: Value.Type
) -> ZstdCodec<JSONCodec<MetaBrainRecordEnvelope<Value>>> {
    ZstdCodec(
        wrapping: JSONCodec<MetaBrainRecordEnvelope<Value>>(),
        compressionLevel: options.zstdCompressionLevel,
        storageStrategy: .adaptive(
            minimumCompressionSavingsRatio: options.zstdAdaptiveMinimumSavingsRatio
        )
    )
}

@Test func opensTemporaryMetaBrainStore() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)

        #expect(store.url == fixture.storeURL)
        #expect(store.options.zstdCompressionLevel == 9)
        #expect(store.options.paranoidChecks)
        #expect(FileManager.default.fileExists(atPath: fixture.storeURL.path))
    }
}

@Test func explicitInitializationSeedsAndPreservesTheAgentGuide() async throws {
    try await withTemporaryStoreFixture { fixture in
        try fixture.createStoreDirectory()
        let path = try DocumentPath("/AGENTS.md")
        let store = try await MetaBrainStore.initialize(at: fixture.storeURL)
        let original = try #require(try await store.getDocument(.path(path), trackingRead: false))

        #expect(original.currentVersion == 1)
        #expect(original.metadata["guide-revision"] == "16")
        #expect(original.body.contains("Markdown or other text files"))
        #expect(original.body.contains("notes/deployment.md"))
        #expect(original.body.contains("mb get --ref"))
        #expect(original.body.contains("--ref-id"))
        #expect(try await store.listDirectory().map(\.path) == [path])
        // A term can appear in overlapping passages of the same guide.
        for term in ["credentials", "conventions"] {
            let results = try await store.search(SearchQuery(text: term))
            #expect(Set(results.map(\.path)) == [path])
        }

        try await store.putDocument(DocumentInput(path: path, body: "Custom store guidance."))
        await store.close()

        let reopened = try await MetaBrainStore.initialize(at: fixture.storeURL)
        let edited = try #require(try await reopened.getDocument(.path(path), trackingRead: false))
        #expect(edited.id == original.id)
        #expect(edited.body == "Custom store guidance.")
        #expect(edited.currentVersion == 2)
        let movedPath = try DocumentPath("/guide.md")
        _ = try await reopened.moveDocument(.path(path), to: movedPath)
        await reopened.close()

        let moved = try await MetaBrainStore.initialize(at: fixture.storeURL, empty: true)
        #expect(try await moved.listDirectory().map(\.path) == [movedPath])
        #expect(try await moved.deleteDocument(.path(movedPath)))
        await moved.close()

        let deleted = try await MetaBrainStore.initialize(at: fixture.storeURL)
        #expect(try await deleted.listDirectory().isEmpty)
        await deleted.close()
    }
}

@Test(arguments: [false, true]) func explicitInitializationPreservesExistingEmptyStore(
    createdWithEmptyFlag: Bool
) async throws {
    try await withTemporaryStoreFixture { fixture in
        let original: MetaBrainStore
        if createdWithEmptyFlag {
            original = try await MetaBrainStore.initialize(at: fixture.storeURL, empty: true)
        } else {
            original = try MetaBrainStore(url: fixture.storeURL)
        }
        #expect(try await original.listDirectory().isEmpty)
        await original.close()

        let reopened = try await MetaBrainStore.initialize(at: fixture.storeURL)
        #expect(try await reopened.listDirectory().isEmpty)
        await reopened.close()
    }
}

@Test func opensStoreFromStringPathAndPreservesCustomOptions() async throws {
    try await withTemporaryStoreFixture { fixture in
        let options = MetaBrainStoreOptions(
            createIfMissing: true,
            errorIfExists: false,
            paranoidChecks: false,
            zstdCompressionLevel: 5,
            zstdAdaptiveMinimumSavingsRatio: 0.25,
            lruCacheCapacity: nil,
            bloomFilterBitsPerKey: nil
        )
        let store = try MetaBrainStore(path: fixture.storeURL.path, options: options)

        #expect(store.url.path == fixture.storeURL.path)
        #expect(store.options == options)
    }
}

@Test func closeReleasesStoreLockAndPreventsFurtherUse() async throws {
    try await withTemporaryStoreFixture { fixture in
        let path = try DocumentPath("/notes/close")
        let store = try MetaBrainStore(url: fixture.storeURL)
        try await store.putDocument(DocumentInput(path: path, body: "closed cleanly"))

        await store.close()

        await #expect(throws: MetaBrainStoreError.operationFailed(message: "metaBrain store is closed.")) {
            try await store.getDocument(.path(path), trackingRead: false)
        }

        let reopenedStore = try MetaBrainStore(
            url: fixture.storeURL,
            options: MetaBrainStoreOptions(createIfMissing: false)
        )

        let reopenedDocument = try await reopenedStore.getDocument(.path(path), trackingRead: false)
        await reopenedStore.close()
        #expect(reopenedDocument?.body == "closed cleanly")
    }
}

@Test func existingOnlyOpenDoesNotCreateMissingStoresOrLevelDBArtifacts() async throws {
    try await withTemporaryStoreFixture { fixture in
        let fileManager = FileManager.default
        let options = MetaBrainStoreOptions(createIfMissing: false)
        let url = fixture.storeURL
        let error = MetaBrainStoreError.storeNotFound(path: url.path)

        #expect(!MetaBrainStore.exists(at: url))
        #expect(throws: error) {
            try MetaBrainStore(url: url, options: options)
        }
        #expect(!fileManager.fileExists(atPath: url.path))

        try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
        #expect(throws: error) {
            try MetaBrainStore(url: url, options: options)
        }
        #expect(try fileManager.contentsOfDirectory(atPath: url.path).isEmpty)
    }
}

@Test func defaultCompressionReadsAndUpdatesLevelThreeDocuments() async throws {
    try await withTemporaryStoreFixture { fixture in
        let path = try DocumentPath("/notes/legacy.md")
        let originalBody = String(repeating: "A durable note written at compression level three.\n", count: 200)
        let legacyStore = try MetaBrainStore(url: fixture.storeURL, options: .init(zstdCompressionLevel: 3))
        #expect(legacyStore.options.zstdCompressionLevel == 3)
        let original = try await legacyStore.putDocument(DocumentInput(path: path, body: originalBody))
        await legacyStore.close()

        let store = try MetaBrainStore(url: fixture.storeURL)
        #expect(store.options.zstdCompressionLevel == 9)
        #expect(try await store.getDocument(.path(path), trackingRead: false)?.body == originalBody)
        let updatedBody = originalBody + "Updated with the new default.\n"
        let updated = try await store.putDocument(DocumentInput(path: path, body: updatedBody))
        #expect(updated.id == original.id)
        await store.close()

        let reopened = try MetaBrainStore(url: fixture.storeURL)
        let versions = try await reopened.listVersions(of: .path(path))
        #expect(versions.sorted { $0.sequence < $1.sequence }.map(\.snapshot.body) == [originalBody, updatedBody])
        #expect(try await reopened.getDocument(.path(path), trackingRead: false)?.body == updatedBody)
        await reopened.close()
    }
}

@Test func storeErrorsHaveActionableDescriptions() async throws {
    let path = try DocumentPath("/taken")
    let id = try DocumentID(rawValue: "doc-1")

    #expect(MetaBrainStoreError.storeNotFound(path: "/tmp/store").description == "No metaBrain store found at /tmp/store.")
    #expect(MetaBrainStoreError.openFailed(path: "/tmp/store", message: "locked").description == "Could not open metaBrain store at /tmp/store: locked")
    #expect(MetaBrainStoreError.operationFailed(message: "write failed").description == "LevelDB operation failed: write failed")
    #expect(MetaBrainStoreError.documentNotFound("/missing").description == "Document not found: /missing.")
    #expect(MetaBrainStoreError.pathAlreadyExists(path, existingID: id).description == "Document path /taken already points to document doc-1.")
    #expect(MetaBrainStoreError.currentVersionCannotBeRemoved(id, sequence: 3).description == "Cannot remove current version 3 of document doc-1.")
    #expect(MetaBrainStoreError.unsupportedRecordSchemaVersion(0).description == "Unsupported metaBrain record schema version: 0.")
    #expect(
        MetaBrainStoreError.newerRecordSchemaVersion(2, operation: "update document").description
            == "This metaBrain store contains record schema version 2, which is newer than this tool can safely modify during update document. Upgrade metaBrain to modify these records."
    )
    #expect(MetaBrainStore.storeError(from: .operationFailed("boom"), path: "/tmp/store") == .operationFailed(message: "boom"))
    await #expect(throws: MetaBrainStoreError.operationFailed(message: "boom")) {
        try await MetaBrainStore.mapLevelDBErrors(path: "/tmp/store") {
            throw LevelDBError.operationFailed("boom")
        }
    }
}

@Test func deleteDocumentRemovesDocumentIndexesVersionsAndTreeEntry() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let target = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/refs/delete-target"),
            body: "target body"
        ))
        let source = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/delete/source"),
            title: "Source",
            body: "delete needle searchable",
            tags: ["delete-tag"],
            metadata: ["status": "delete-me"],
            references: [.documentID(target.id)],
            retention: .keepAll
        ))
        _ = try await store.putDocument(DocumentInput(
            path: source.path,
            title: "Source",
            body: "delete needle searchable updated",
            tags: ["delete-tag"],
            metadata: ["status": "delete-me"],
            references: [.documentID(target.id)],
            retention: .keepAll
        ))

        #expect(try await store.deleteDocument(.path(source.path)) == true)

        #expect(try await store.getDocument(.path(source.path)) == nil)
        #expect(try await store.listVersions(of: .documentID(source.id)).isEmpty)
        #expect(try await store.search(SearchQuery(text: "needle")).isEmpty)
        #expect(try await store.search(SearchQuery(text: "delete", tags: ["delete-tag"])).isEmpty)
        #expect(try await store.search(SearchQuery(text: "delete", metadata: ["status": "delete-me"])).isEmpty)
        #expect(try await store.outboundReferences(from: source.id).isEmpty)
        #expect(try await store.inboundReferences(to: target.id).isEmpty)
        #expect(try await store.listDirectory(path: try DocumentPath("/delete")).isEmpty)
        #expect(try await store.deleteDocument(.path(source.path)) == false)
    }
}

@Test func deleteDocumentKeepsDirectoryWhenDescendantDocumentsRemain() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let parent = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/topic"),
            body: "parent"
        ))
        let child = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/topic/child"),
            body: "child"
        ))

        #expect(try await store.deleteDocument(.documentID(parent.id)) == true)

        let entries = try await store.listDirectory(path: try DocumentPath("/"))
        let topic = entries.first { $0.path.rawValue == "/topic" }
        #expect(topic?.documentID == nil)
        #expect(topic?.hasChildren == true)
        #expect(try await store.getDocument(.path(child.path)) == child)
    }
}

@Test func deleteDocumentKeepsAncestorDocumentWhenChildIsRemoved() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let parent = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/topic"),
            body: "parent"
        ))
        let child = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/topic/child"),
            body: "child"
        ))

        #expect(try await store.deleteDocument(.documentID(child.id)) == true)

        let entries = try await store.listDirectory(path: try DocumentPath("/"))
        let topic = entries.first { $0.path.rawValue == "/topic" }
        #expect(topic?.documentID == parent.id)
        #expect(topic?.hasChildren == false)
        #expect(try await store.getDocument(.path(parent.path)) == parent)
        #expect(try await store.getDocument(.path(child.path)) == nil)
    }
}

@Test func deleteDocumentIgnoresMalformedDescendantPathKeys() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let path = try DocumentPath("/delete/corrupt")
        let document = try await store.putDocument(DocumentInput(
            path: path,
            body: "delete corrupt path"
        ))

        try await store.writeRawValue(
            Data("bad-id".utf8),
            forKey: MetaBrainKeyspace.documentPathDescendantPrefix(path) + "\u{0}"
        )

        #expect(try await store.deleteDocument(.documentID(document.id)) == true)
        #expect(try await store.listDirectory(path: try DocumentPath("/delete")).isEmpty)
    }
}

@Test func deleteDocumentRemovesBacklinkIndexesWhenTargetIsRemoved() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let target = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/refs/remove-target"),
            body: "target body"
        ))
        let source = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/refs/remove-source"),
            body: "source body",
            references: [.documentID(target.id)]
        ))

        #expect(try await store.inboundReferences(to: target.id) == [source.id])
        #expect(try await store.outboundReferences(from: source.id) == [target.id])

        #expect(try await store.deleteDocument(.documentID(target.id)) == true)

        #expect(try await store.inboundReferences(to: target.id).isEmpty)
        #expect(try await store.outboundReferences(from: source.id).isEmpty)
        #expect(try await store.getDocument(.documentID(source.id))?.references == [.documentID(target.id)])
    }
}

@Test func removeVersionDeletesNonCurrentVersionOnly() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let path = try DocumentPath("/versions/remove")
        let created = try await store.putDocument(DocumentInput(
            path: path,
            body: "v1",
            retention: .keepAll
        ))
        _ = try await store.putDocument(DocumentInput(path: path, body: "v2"))
        let current = try await store.putDocument(DocumentInput(path: path, body: "v3"))

        #expect(try await store.removeVersion(documentID: created.id, sequence: 2) == true)
        #expect(try await store.listVersions(of: .documentID(created.id)).map(\.sequence) == [1, 3])
        #expect(try await store.removeVersion(documentID: created.id, sequence: 2) == false)
        #expect(try await store.getDocument(.path(path)) == current)

        await #expect(throws: MetaBrainStoreError.currentVersionCannotBeRemoved(created.id, sequence: 3)) {
            try await store.removeVersion(documentID: created.id, sequence: 3)
        }
    }
}

@Test func removeVersionOfMissingDocumentReturnsFalse() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)

        #expect(try await store.removeVersion(
            documentID: try DocumentID(rawValue: "missing-document"),
            sequence: 1
        ) == false)
    }
}

@Test func writesAndReadsCompressedCodableRecords() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let note = StoredNote(
            id: "note-1",
            title: "Storage",
            body: String(repeating: "compressed Codable JSON envelope ", count: 128)
        )

        try await store.putCompressedRecord(note, forKey: "test/notes/1")

        let stored = try await store.compressedRecord(
            forKey: "test/notes/1",
            as: StoredNote.self
        )
        let raw = try await store.rawValue(forKey: "test/notes/1")
        let uncompressedJSONEnvelope = try JSONEncoder().encode(
            MetaBrainRecordEnvelope(payload: note)
        )

        #expect(stored == note)
        #expect(raw != nil)
        #expect(raw != uncompressedJSONEnvelope)
    }
}

@Test func missingCompressedRecordReturnsNil() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)

        let missing = try await store.compressedRecord(
            forKey: "test/missing",
            as: StoredNote.self
        )

        #expect(missing == nil)
    }
}

@Test func recordSchemaVersionParsesFutureVersions() throws {
    let data = Data(#"{"schemaVersion":2,"payload":{"id":"note-1","title":"Future","body":"body"}}"#.utf8)
    let envelope = try JSONDecoder().decode(MetaBrainRecordEnvelope<StoredNote>.self, from: data)

    #expect(envelope.schemaVersion == .future(2))
    #expect(envelope.schemaVersion.rawValue == 2)
    #expect(envelope.schemaVersion.isFuture)
    #expect(!envelope.schemaVersion.isCurrent)
    #expect(!MetaBrainRecordSchemaVersion.current.isFuture)
    #expect(String(describing: envelope.schemaVersion) == "2")
    #expect(
        [MetaBrainRecordSchemaVersion.future(2), .v1, .unsupported(0)].sorted()
            == [.unsupported(0), .v1, .future(2)]
    )
}

@Test func futureCompressedRecordSchemaVersionReadsCompatiblePayload() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let note = StoredNote(id: "note-1", title: "Future Schema", body: "body")
        let futureEnvelope = MetaBrainRecordEnvelope(
            schemaVersion: 2,
            payload: note
        )
        let data = try storeTestCodec(options: store.options, for: StoredNote.self)
            .encode(futureEnvelope)

        try await store.writeRawValue(data, forKey: "test/future-schema")

        let stored = try await store.compressedRecord(
            forKey: "test/future-schema",
            as: StoredNote.self
        )

        #expect(stored == note)
    }
}

@Test func unsupportedCompressedRecordSchemaVersionThrows() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let invalidEnvelope = MetaBrainRecordEnvelope(
            schemaVersion: 0,
            payload: StoredNote(id: "note-1", title: "Bad Schema", body: "body")
        )
        let data = try storeTestCodec(options: store.options, for: StoredNote.self)
            .encode(invalidEnvelope)

        try await store.writeRawValue(data, forKey: "test/bad-schema")

        await #expect(throws: MetaBrainStoreError.unsupportedRecordSchemaVersion(0)) {
            try await store.compressedRecord(
                forKey: "test/bad-schema",
                as: StoredNote.self
            )
        }
    }
}

@Test func futureVersionAndChunkSchemaVersionsReadCompatiblePayloads() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let id = try DocumentID(rawValue: "doc-1")
        let path = try DocumentPath("/bad/schema")
        let version = DocumentVersion(
            documentID: id,
            sequence: 1,
            snapshot: DocumentInput(path: path, body: "bad version"),
            createdAt: Date(timeIntervalSince1970: 0)
        )
        let chunk = MetaBrainChunkRecord(
            documentID: id,
            versionSequence: 1,
            ordinal: 0,
            text: "bad chunk",
            startOffset: 0,
            endOffset: 9
        )
        let versionData = try storeTestCodec(options: store.options, for: DocumentVersion.self)
            .encode(MetaBrainRecordEnvelope(schemaVersion: 2, payload: version))
        let chunkData = try storeTestCodec(options: store.options, for: MetaBrainChunkRecord.self)
            .encode(MetaBrainRecordEnvelope(schemaVersion: 2, payload: chunk))

        try await store.writeRawValue(versionData, forKey: MetaBrainKeyspace.version(id: id, sequence: 1))
        try await store.writeRawValue(chunkData, forKey: MetaBrainKeyspace.currentChunk(id: id, ordinal: 0))

        #expect(try await store.listVersions(of: .documentID(id)) == [version])
        #expect(try await store.currentChunks(for: id) == [chunk])
    }
}

@Test func futureDocumentRecordsReadButMutationsRequireUpgrade() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let path = try DocumentPath("/future/document")
        let created = try await store.putDocument(DocumentInput(
            path: path,
            body: "future document",
            retention: .keepAll
        ))
        let futureRecord = StoredDocumentRecordFixture(document: created, retention: .keepAll)
        let data = try storeTestCodec(options: store.options, for: StoredDocumentRecordFixture.self)
            .encode(MetaBrainRecordEnvelope(schemaVersion: 2, payload: futureRecord))

        try await store.writeRawValue(data, forKey: MetaBrainKeyspace.document(id: created.id))

        let entry = try #require(try await store.getDocumentEntry(.path(path)))
        #expect(entry.document == created)
        #expect(entry.entryMetadata.access.readCount == 0)
        #expect(try await store.listDirectory(path: try DocumentPath("/future")).map(\.documentID) == [created.id])

        await #expect(throws: MetaBrainStoreError.newerRecordSchemaVersion(2, operation: "update document")) {
            try await store.putDocument(DocumentInput(path: path, body: "cannot downgrade"))
        }
        await #expect(throws: MetaBrainStoreError.newerRecordSchemaVersion(2, operation: "update document")) {
            try await store.writeDocument(DocumentInput(path: path, body: created.body), ifVersion: 1)
        }
        await #expect(throws: MetaBrainStoreError.newerRecordSchemaVersion(2, operation: "delete document")) {
            try await store.deleteDocument(.documentID(created.id))
        }
    }
}

@Test func futureVersionRecordsReadButMutationsRequireUpgrade() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let path = try DocumentPath("/future/version")
        let created = try await store.putDocument(DocumentInput(
            path: path,
            body: "v1",
            retention: .keepAll
        ))
        _ = try await store.putDocument(DocumentInput(path: path, body: "v2"))
        let version = try #require(
            try await store.listVersions(of: .documentID(created.id)).first { $0.sequence == 1 }
        )
        let data = try storeTestCodec(options: store.options, for: DocumentVersion.self)
            .encode(MetaBrainRecordEnvelope(schemaVersion: 2, payload: version))

        try await store.writeRawValue(data, forKey: MetaBrainKeyspace.version(id: created.id, sequence: 1))

        #expect(try await store.listVersions(of: .documentID(created.id)).map(\.sequence) == [1, 2])

        await #expect(throws: MetaBrainStoreError.newerRecordSchemaVersion(2, operation: "prune versions")) {
            try await store.prune(PruneRequest(reference: .documentID(created.id), policy: .keepMostRecent(1)))
        }
        await #expect(throws: MetaBrainStoreError.newerRecordSchemaVersion(2, operation: "remove version")) {
            try await store.removeVersion(documentID: created.id, sequence: 1)
        }
        await #expect(throws: MetaBrainStoreError.newerRecordSchemaVersion(2, operation: "update document versions")) {
            try await store.putDocument(DocumentInput(path: path, body: "v3"))
        }
    }
}

@Test func futureEntryMetadataReadsButIsNotOverwrittenByTrackedRead() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let path = try DocumentPath("/future/metadata")
        let document = try await store.putDocument(DocumentInput(path: path, body: "metadata"))
        let futureMetadata = DocumentEntryMetadata(
            access: DocumentAccessCounts(readCount: 7, patchCount: 1, fullWriteCount: 2)
        )
        let data = try storeTestCodec(options: store.options, for: DocumentEntryMetadata.self)
            .encode(MetaBrainRecordEnvelope(schemaVersion: 2, payload: futureMetadata))
        let key = MetaBrainKeyspace.documentMetadata(id: document.id)

        try await store.writeRawValue(data, forKey: key)

        #expect(try await store.getDocument(.path(path)) == document)

        let rawMetadata = try #require(try await store.rawValue(forKey: key))
        let envelope = try storeTestCodec(options: store.options, for: DocumentEntryMetadata.self)
            .decode(rawMetadata)
        #expect(envelope.schemaVersion == .future(2))
        #expect(envelope.payload.access.readCount == 7)

        await #expect(throws: MetaBrainStoreError.newerRecordSchemaVersion(2, operation: "update document metadata")) {
            try await store.putDocument(DocumentInput(path: path, body: "updated"))
        }
    }
}

@Test func updatingDocumentWithoutEntryMetadataSidecarRecreatesMetadata() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let path = try DocumentPath("/metadata/recreated")
        let document = try await store.putDocument(DocumentInput(
            path: path,
            title: "Original",
            body: "original",
            tags: ["metadata"]
        ))

        try await store.deleteRawValue(
            forKey: MetaBrainKeyspace.documentMetadata(id: document.id)
        )

        let updated = try await store.putDocument(DocumentInput(
            path: path,
            title: "Updated",
            body: "updated",
            tags: ["metadata"]
        ))
        let metadata = try #require(
            try await store.entryMetadata(for: .documentID(document.id))
        )

        #expect(updated.currentVersion == 2)
        #expect(metadata.featureFlags == ["body", "tags", "title"])
        #expect(metadata.access == DocumentAccessCounts(
            readCount: 0,
            patchCount: 0,
            fullWriteCount: 1
        ))
    }
}

@Test func openingLockedStoreSurfacesClearOpenFailure() async throws {
    try await withTemporaryStoreFixture { fixture in
        let firstStore = try MetaBrainStore(url: fixture.storeURL)
        _ = firstStore

        do {
            _ = try MetaBrainStore(url: fixture.storeURL)
            Issue.record("Expected opening an already-open LevelDB store to fail.")
        } catch let error as MetaBrainStoreError {
            guard case .openFailed(let path, let message) = error else {
                Issue.record("Expected openFailed, got \\(error).")
                return
            }

            #expect(path == fixture.storeURL.path)
            #expect(!message.isEmpty)
        } catch {
            Issue.record("Expected MetaBrainStoreError.openFailed, got \\(error).")
        }

        #expect(firstStore.url == fixture.storeURL)
    }
}

@Test func createsDocumentAndFetchesByIDAndPath() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let path = try DocumentPath("/notes/today")
        let input = DocumentInput(
            path: path,
            title: "Today",
            body: "First durable note",
            tags: ["daily"],
            metadata: ["source": "test"]
        )

        let created = try await store.putDocument(input)
        let byID = try await store.getDocument(.documentID(created.id))
        let byPath = try await store.getDocument(.path(path))
        let versions = try await store.listVersions(of: .documentID(created.id))

        #expect(created.path == path)
        #expect(created.currentVersion == 1)
        #expect(created.createdAt == created.updatedAt)
        #expect(byID == created)
        #expect(byPath == created)
        #expect(versions.count == 1)
        #expect(versions.first?.sequence == 1)
        #expect(versions.first?.snapshot == input)
    }
}

@Test func entryMetadataSidecarTracksCreateFeaturesAndDirectReads() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let target = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/refs/target"),
            body: "target"
        ))
        let path = try DocumentPath("/notes/metadata")
        let document = try await store.putDocument(DocumentInput(
            path: path,
            title: "Metadata",
            body: "featureful body",
            tags: ["metadata"],
            metadata: ["source": "test"],
            references: [.documentID(target.id)]
        ))

        let initialMetadata = try #require(
            try await store.entryMetadata(for: .documentID(document.id))
        )
        #expect(initialMetadata.formatTag == DocumentEntryMetadata.defaultFormatTag)
        #expect(initialMetadata.featureFlags == [
            "body",
            "references",
            "tags",
            "title",
            "user-metadata"
        ])
        #expect(initialMetadata.access == DocumentAccessCounts(
            readCount: 0,
            patchCount: 0,
            fullWriteCount: 1
        ))

        let entry = try #require(try await store.getDocumentEntry(.path(path)))
        #expect(entry.document == document)
        #expect(entry.id == document.id)
        #expect(entry.entryMetadata.access == DocumentAccessCounts(
            readCount: 1,
            patchCount: 0,
            fullWriteCount: 1
        ))

        #expect(try await store.getDocument(.documentID(document.id)) == document)
        let afterSecondRead = try #require(
            try await store.entryMetadata(for: .documentID(document.id))
        )
        #expect(afterSecondRead.access.readCount == 2)
        #expect(afterSecondRead.access.patchCount == 0)
        #expect(afterSecondRead.access.fullWriteCount == 1)

        let untrackedEntry = try #require(
            try await store.getDocumentEntry(.path(path), trackingRead: false)
        )
        #expect(untrackedEntry.document == document)
        #expect(untrackedEntry.entryMetadata.access.readCount == 2)
        #expect(try await store.getDocument(.documentID(document.id), trackingRead: false) == document)
        let afterUntrackedReads = try #require(
            try await store.entryMetadata(for: .documentID(document.id))
        )
        #expect(afterUntrackedReads.access.readCount == 2)
    }
}

@Test func entryMetadataSeparatesWholeWriteAndPatchCounters() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let path = try DocumentPath("/notes/counters")
        let created = try await store.putDocument(DocumentInput(
            path: path,
            body: "created\n"
        ))
        _ = try await store.putDocument(DocumentInput(
            path: path,
            body: "updated\n"
        ))
        let movedPath = try DocumentPath("/notes/counters-renamed")
        _ = try await store.updateDocument(
            .documentID(created.id),
            with: DocumentInput(
                path: movedPath,
                body: "renamed\n"
            )
        )
        let patch = """
        @@ -1 +1 @@
        -renamed
        +patched
        """

        _ = try await store.patchDocument(DocumentPatchRequest(
            reference: .documentID(created.id),
            unifiedDiff: patch
        ))

        let metadata = try #require(
            try await store.entryMetadata(for: .path(movedPath))
        )
        #expect(metadata.access.readCount == 0)
        #expect(metadata.access.patchCount == 1)
        #expect(metadata.access.fullWriteCount == 3)
    }
}

@Test func nonDirectDocumentAccessDoesNotIncrementReadCount() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let path = try DocumentPath("/notes/indirect")
        let document = try await store.putDocument(DocumentInput(
            path: path,
            body: "alpha beta searchable\nbefore\n",
            tags: ["indirect"],
            metadata: ["kind": "counter-test"]
        ))
        let patch = """
        @@ -1,2 +1,2 @@
         alpha beta searchable
        -before
        +after
        """

        try await store.checkDocumentPatch(DocumentPatchRequest(
            reference: .path(path),
            unifiedDiff: patch
        ))
        #expect(try await store.dump(DocumentDumpQuery(path: path)).map(\.documentID) == [document.id])
        #expect(try await store.listDirectory(recursive: true).map(\.documentID).contains(document.id))
        #expect(try await store.tree().map(\.documentID).contains(document.id))
        #expect(try await store.search(SearchQuery(
            text: "alpha",
            tags: ["indirect"],
            metadata: ["kind": "counter-test"]
        )).map(\.documentID) == [document.id])
        #expect(try await store.listVersions(of: .documentID(document.id)).map(\.sequence) == [1])
        #expect(try await store.prune(PruneRequest(
            reference: .documentID(document.id),
            policy: .keepAll
        )).prunedVersionCount == 0)

        let metadata = try #require(
            try await store.entryMetadata(for: .documentID(document.id))
        )
        #expect(metadata.access.readCount == 0)
        #expect(metadata.access.patchCount == 0)
        #expect(metadata.access.fullWriteCount == 1)
    }
}

@Test func missingEntryMetadataSidecarDefaultsWithoutMigration() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        #expect(try await store.entryMetadata(for: .path(try DocumentPath("/missing"))) == nil)

        let document = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/legacy/document"),
            title: "Legacy",
            body: "legacy body",
            tags: ["legacy"]
        ))

        try await store.deleteRawValue(
            forKey: MetaBrainKeyspace.documentMetadata(id: document.id)
        )

        let defaultMetadata = try #require(
            try await store.entryMetadata(for: .documentID(document.id))
        )
        #expect(defaultMetadata.formatTag == DocumentEntryMetadata.defaultFormatTag)
        #expect(defaultMetadata.featureFlags == ["body", "tags", "title"])
        #expect(defaultMetadata.access == DocumentAccessCounts())

        #expect(try await store.getDocument(.documentID(document.id)) == document)

        let afterRead = try #require(
            try await store.entryMetadata(for: .documentID(document.id))
        )
        #expect(afterRead.access == DocumentAccessCounts(
            readCount: 1,
            patchCount: 0,
            fullWriteCount: 0
        ))
    }
}

@Test func entryMetadataAccessCountersSaturateAtUInt64Max() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let document = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/metadata/saturated"),
            body: "saturated counters"
        ))
        let saturatedMetadata = DocumentEntryMetadata(
            access: DocumentAccessCounts(
                readCount: .max,
                patchCount: .max,
                fullWriteCount: .max
            )
        )
        let data = try storeTestCodec(options: store.options, for: DocumentEntryMetadata.self)
            .encode(MetaBrainRecordEnvelope(payload: saturatedMetadata))

        try await store.writeRawValue(
            data,
            forKey: MetaBrainKeyspace.documentMetadata(id: document.id)
        )

        #expect(try await store.getDocument(.documentID(document.id)) == document)

        let metadata = try #require(
            try await store.entryMetadata(for: .documentID(document.id))
        )
        #expect(metadata.access.readCount == .max)
        #expect(metadata.access.patchCount == .max)
        #expect(metadata.access.fullWriteCount == .max)
    }
}

@Test func updatesDocumentAtSamePathAndPreservesStableID() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let path = try DocumentPath("/notes/today")
        let created = try await store.putDocument(DocumentInput(
            path: path,
            title: "Draft",
            body: "Initial body"
        ))

        let updatedInput = DocumentInput(
            path: path,
            title: "Published",
            body: "Updated body",
            tags: ["edited"],
            metadata: ["revision": "2"]
        )
        let updated = try await store.putDocument(updatedInput)
        let versions = try await store.listVersions(of: .path(path))

        #expect(updated.id == created.id)
        #expect(updated.currentVersion == 2)
        #expect(updated.createdAt == created.createdAt)
        #expect(updated.updatedAt >= created.updatedAt)
        #expect(try await store.getDocument(.documentID(created.id)) == updated)
        #expect(versions.map(\.sequence) == [1, 2])
        #expect(versions.last?.snapshot == updatedInput)
    }
}

@Test func conditionalDocumentWritesCreateAndRetryWithoutSideEffects() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let path = try DocumentPath("/notes/conditional")
        let initial = DocumentInput(path: path, title: "Draft", body: "first")
        let edited = DocumentInput(path: path, title: "Published", body: "second")

        await #expect(throws: MetaBrainStoreError.documentVersionConflict(path, expected: 1, actual: nil)) {
            try await store.writeDocument(initial, ifVersion: 1)
        }
        let created = try await store.writeDocument(initial, ifVersion: 0)
        #expect(created.status == .created)
        #expect(created.document.currentVersion == 1)
        let createRetry = try await store.writeDocument(initial, ifVersion: 0)
        #expect(createRetry.status == .unchanged)
        #expect(createRetry.document == created.document)
        #expect(try await store.putDocument(initial) == created.document)

        await #expect(throws: MetaBrainStoreError.documentVersionConflict(path, expected: 0, actual: 1)) {
            try await store.writeDocument(edited, ifVersion: 0)
        }
        let updated = try await store.writeDocument(edited, ifVersion: 1)
        #expect(updated.status == .updated)
        #expect(updated.document.id == created.document.id)
        #expect(updated.document.currentVersion == 2)
        let retry = try await store.writeDocument(edited, ifVersion: 1)
        #expect(retry.status == .unchanged)
        #expect(retry.document == updated.document)
        let sameVersion = try await store.writeDocument(edited, ifVersion: 2)
        #expect(sameVersion.status == .unchanged)
        #expect(sameVersion.document == updated.document)

        await #expect(throws: MetaBrainStoreError.documentVersionConflict(path, expected: 1, actual: 2)) {
            try await store.writeDocument(initial, ifVersion: 1)
        }
        await #expect(throws: MetaBrainStoreError.documentVersionConflict(path, expected: 0, actual: 2)) {
            try await store.writeDocument(edited, ifVersion: 0)
        }
        let versions = try await store.listVersions(of: .path(path))
        #expect(versions.map(\.sequence) == [1, 2])
        #expect(versions.map(\.snapshot) == [initial, edited])
        #expect(try await store.entryMetadata(for: .path(path))?.access == DocumentAccessCounts(fullWriteCount: 2))
    }
}

@Test func bodyOnlyDocumentWritesPreserveFieldsAndRetention() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let path = try DocumentPath("/notes/body-only")
        var bodyEdit = DocumentInput(path: path, body: "replacement")
        await #expect(throws: MetaBrainStoreError.documentNotFound(path.rawValue)) {
            try await store.writeDocument(bodyEdit, bodyOnly: true)
        }
        await #expect(throws: MetaBrainStoreError.bodyOnlyCannotCreate) {
            try await store.writeDocument(bodyEdit, ifVersion: 0, bodyOnly: true)
        }
        #expect(try await store.getDocument(.path(path), trackingRead: false) == nil)

        let target = try await store.putDocument(DocumentInput(path: try DocumentPath("/target"), body: "target"))
        let original = try await store.putDocument(DocumentInput(
            path: path,
            title: "Preserved",
            body: "original",
            tags: ["preserved"],
            metadata: ["source": "original"],
            references: [.documentID(target.id)],
            retention: .keepMostRecent(2)
        ))
        bodyEdit.retention = .keepAll
        let first = try await store.writeDocument(bodyEdit, ifVersion: 1, bodyOnly: true)
        bodyEdit.body = "third body"
        let second = try await store.writeDocument(bodyEdit, ifVersion: 2, bodyOnly: true)
        let retry = try await store.writeDocument(bodyEdit, ifVersion: 2, bodyOnly: true)

        var expected = original
        expected.body = bodyEdit.body
        expected.currentVersion = 3
        expected.updatedAt = second.document.updatedAt
        #expect(first.status == .updated)
        #expect(second.status == .updated)
        #expect(second.document == expected)
        #expect(retry.status == .unchanged)
        #expect(retry.document == second.document)
        #expect(try await store.inboundReferences(to: target.id) == [original.id])
        #expect(try await store.listVersions(of: .path(path)).map(\.sequence) == [2, 3])

        var full = DocumentInput(path: path, body: bodyEdit.body)
        let replaced = try await store.writeDocument(full)
        #expect(replaced.status == .updated)
        #expect(replaced.document.title == nil)
        #expect(replaced.document.metadata.isEmpty)
        #expect(replaced.document.tags.isEmpty)
        #expect(replaced.document.references.isEmpty)
        #expect(try await store.listVersions(of: .path(path)).map(\.sequence) == [3, 4])
        full.retention = .keepMostRecent(1)
        let retentionEdit = try await store.writeDocument(full)
        #expect(retentionEdit.status == .updated)
        #expect(try await store.listVersions(of: .path(path)).map(\.sequence) == [5])
        full.retention = nil
        #expect(try await store.writeDocument(full).status == .unchanged)
        #expect(try await store.entryMetadata(for: .path(path))?.access == DocumentAccessCounts(fullWriteCount: 5))
    }
}

@Test func conditionalDocumentWritesSerializeSameBase() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let path = try DocumentPath("/notes/competing-writes.md")
        _ = try await store.putDocument(DocumentInput(path: path, body: "base"))

        var targets: [StoredDocument] = []
        for number in 1...16 {
            let target = try await store.putDocument(DocumentInput(path: DocumentPath("/target-\(number)"), body: ""))
            targets.append(target)
        }
        let contenders = targets.map { DocumentInput(path: path, body: "[[\($0.path.rawValue)]]") }
        let outcomes = await withTaskGroup(of: Result<DocumentWriteResult, Error>.self) { group in
            for contender in contenders {
                group.addTask {
                    do {
                        return .success(try await store.writeDocument(contender, ifVersion: 1))
                    } catch {
                        return .failure(error)
                    }
                }
            }
            var collected: [Result<DocumentWriteResult, Error>] = []
            for await outcome in group {
                collected.append(outcome)
            }
            return collected
        }

        let successes = outcomes.compactMap { try? $0.get() }
        #expect(successes.count == 1)
        let winner = try #require(successes.first)
        #expect(winner.status == .updated)
        for case .failure(let error) in outcomes {
            #expect(error as? MetaBrainStoreError == .documentVersionConflict(path, expected: 1, actual: 2))
        }
        #expect(try await store.getDocument(.path(path), trackingRead: false) == winner.document)
        let target = try #require(targets.first { winner.document.body == "[[\($0.path.rawValue)]]" })
        let outgoing = try await store.links(for: .path(path))
        #expect(outgoing.map(\.targetID) == [target.id])
        #expect(outgoing.map(\.sourceVersion) == [winner.document.currentVersion])
        for candidate in targets {
            let incoming = try await store.links(for: .documentID(candidate.id), direction: .incoming)
            #expect(incoming == (target.id == candidate.id ? outgoing : []))
        }
        let versions = try await store.listVersions(of: .path(path))
        #expect(versions.map(\.sequence) == [1, 2])
        #expect(versions.last?.snapshot.body == winner.document.body)
        #expect(try await store.entryMetadata(for: .path(path))?.access == DocumentAccessCounts(fullWriteCount: 2))
    }
}

@Test func conditionalDocumentWritesHandleTheMaximumVersion() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let path = try DocumentPath("/notes/max-version")
        let input = DocumentInput(path: path, body: "maximum")
        var document = try await store.putDocument(input)
        document.currentVersion = .max
        let record = StoredDocumentRecordFixture(document: document, retention: .keepAll)
        try await store.putCompressedRecord(record, forKey: MetaBrainKeyspace.document(id: document.id))

        #expect(try await store.writeDocument(input, ifVersion: .max).status == .unchanged)
        #expect(try await store.writeDocument(input, ifVersion: UInt64.max - 1).status == .unchanged)
        await #expect(throws: MetaBrainStoreError.documentVersionExhausted(path)) {
            try await store.writeDocument(DocumentInput(path: path, body: "overflow"), ifVersion: .max)
        }
        #expect(try await store.getDocument(.path(path), trackingRead: false) == document)
    }
}

@Test func conditionalDocumentWritesCompareExactBodyBytes() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let path = try DocumentPath("/notes/body-bytes")
        _ = try await store.putDocument(DocumentInput(path: path, body: "\u{E9}"))
        let decomposed = "e\u{301}"
        let updated = try await store.writeDocument(DocumentInput(path: path, body: decomposed), ifVersion: 1, bodyOnly: true)

        #expect(updated.status == .updated)
        #expect(updated.document.body.utf8.elementsEqual(decomposed.utf8))
        #expect(try await store.listVersions(of: .path(path)).map(\.sequence) == [1, 2])
    }
}

@Test func renamesDocumentPathAliasWithoutChangingID() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let oldPath = try DocumentPath("/notes/draft")
        let newPath = try DocumentPath("/notes/archive/final")
        let created = try await store.putDocument(DocumentInput(
            path: oldPath,
            title: "Draft",
            body: "Before rename"
        ))

        let renamed = try await store.updateDocument(
            .documentID(created.id),
            with: DocumentInput(
                path: newPath,
                title: "Final",
                body: "After rename"
            )
        )

        #expect(renamed.id == created.id)
        #expect(renamed.path == newPath)
        #expect(renamed.currentVersion == 2)
        #expect(try await store.getDocument(.path(oldPath)) == nil)
        #expect(try await store.getDocument(.path(newPath)) == renamed)
        #expect(try await store.getDocument(.documentID(created.id)) == renamed)
    }
}

@Test func moveDocumentPreservesIdentityContentAndIDBasedRelationships() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let target = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/refs/target"),
            body: "target"
        ))
        let source = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/notes/source"),
            title: "Source",
            body: "source body",
            tags: ["move"],
            metadata: ["kind": "test"],
            references: [.documentID(target.id)]
        ))
        let backlink = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/refs/backlink"),
            body: "backlink",
            references: [.documentID(source.id)]
        ))
        let destinationPath = try DocumentPath("/archive/source")

        let result = try await store.moveDocument(
            .path(source.path),
            to: destinationPath
        )
        let moved = result.document

        #expect(result.sourcePath == source.path)
        #expect(result.destinationPath == moved.path)
        #expect(result.moved)
        #expect(moved.id == source.id)
        #expect(moved.path == destinationPath)
        #expect(moved.title == source.title)
        #expect(moved.body == source.body)
        #expect(moved.tags == source.tags)
        #expect(moved.metadata == source.metadata)
        #expect(moved.references == source.references)
        #expect(moved.currentVersion == 2)
        #expect(try await store.getDocument(.path(source.path)) == nil)
        #expect(try await store.getDocument(.path(moved.path)) == moved)
        #expect(try await store.getDocument(.documentID(source.id)) == moved)
        #expect(try await store.outboundReferences(from: source.id) == [target.id])
        #expect(try await store.inboundReferences(to: source.id) == [backlink.id])
    }
}

@Test func moveDocumentDoesNotRewritePathReferencesToMovedDocument() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let target = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/refs/path-target"),
            body: "target"
        ))
        let source = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/refs/path-source"),
            body: "source",
            references: [.path(target.path)]
        ))

        _ = try await store.moveDocument(
            .documentID(target.id),
            to: try DocumentPath("/refs/moved-target")
        )
        let reloadedSource = try #require(try await store.getDocument(.documentID(source.id)))

        #expect(reloadedSource.references == [.path(try DocumentPath("/refs/path-target"))])
        #expect(try await store.inboundReferences(to: target.id) == [source.id])

        let sameInput = DocumentInput(
            path: source.path,
            body: source.body,
            references: reloadedSource.references
        )
        #expect(try await store.putDocument(sameInput) == source)

        #expect(try await store.outboundReferences(from: source.id) == [])
        #expect(try await store.inboundReferences(to: target.id) == [])

        let replacedTarget = try await store.putDocument(DocumentInput(path: target.path, body: "different target"))
        let refreshed = try await store.writeDocument(sameInput, ifVersion: 1)
        #expect(refreshed.status == .unchanged)
        #expect(refreshed.document == source)
        #expect(try await store.outboundReferences(from: source.id) == [replacedTarget.id])
        #expect(try await store.inboundReferences(to: replacedTarget.id) == [source.id])
        #expect(try await store.listVersions(of: .documentID(source.id)).map(\.sequence) == [1])
        #expect(try await store.entryMetadata(for: .documentID(source.id))?.access.fullWriteCount == 1)
    }
}

@Test func moveDocumentMissingReferenceThrowsWithoutCreatingDestination() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let missingPath = try DocumentPath("/missing/source")
        let missingID = try DocumentID(rawValue: "missing-id")
        let missingURL = try #require(URL(string: "https://example.com/missing"))
        let destinationPath = try DocumentPath("/missing/destination")

        do {
            _ = try await store.moveDocument(.path(missingPath), to: destinationPath)
            Issue.record("Expected missing source move to fail.")
        } catch let error as MetaBrainStoreError {
            #expect(error == .documentNotFound(missingPath.rawValue))
        } catch {
            Issue.record("Expected MetaBrainStoreError.documentNotFound, got \(error).")
        }

        await #expect(throws: MetaBrainStoreError.documentNotFound(missingID.rawValue)) {
            try await store.moveDocument(.documentID(missingID), to: destinationPath)
        }
        await #expect(throws: MetaBrainStoreError.documentNotFound(missingURL.absoluteString)) {
            try await store.moveDocument(.externalURL(missingURL), to: destinationPath)
        }

        #expect(try await store.getDocument(.path(destinationPath)) == nil)
    }
}

@Test func moveDocumentToSamePathIsNoop() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let document = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/same/path"),
            body: "same"
        ))

        let result = try await store.moveDocument(.documentID(document.id), to: document.path)

        #expect(!result.moved)
        #expect(result.document == document)
        #expect(try await store.listVersions(of: .documentID(document.id)).map(\.sequence) == [1])
    }
}

@Test func updateMissingReferenceCreatesDocument() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let input = DocumentInput(
            path: try DocumentPath("/created/from-missing-reference"),
            body: "created"
        )

        let document = try await store.updateDocument(
            .path(try DocumentPath("/missing/reference")),
            with: input
        )

        #expect(document.currentVersion == 1)
        #expect(document.path == input.path)
        #expect(try await store.getDocument(.path(input.path)) == document)
    }
}

@Test func putDocumentWithDanglingPathAliasCreatesFreshDocument() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let fakeID = try DocumentID(rawValue: "fake-doc")
        let path = try DocumentPath("/created/from-dangling-alias")

        try await store.writeRawValue(
            Data(fakeID.rawValue.utf8),
            forKey: MetaBrainKeyspace.documentPath(path)
        )

        let document = try await store.putDocument(DocumentInput(
            path: path,
            body: "created despite stale alias"
        ))

        #expect(document.id != fakeID)
        #expect(try await store.getDocument(.path(path)) == document)
    }
}

@Test func updatingDocumentToOccupiedPathThrowsAndPreservesAliases() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let firstPath = try DocumentPath("/notes/first")
        let secondPath = try DocumentPath("/notes/second")
        let first = try await store.putDocument(DocumentInput(
            path: firstPath,
            body: "first"
        ))
        let second = try await store.putDocument(DocumentInput(
            path: secondPath,
            body: "second"
        ))

        do {
            _ = try await store.updateDocument(
                .documentID(first.id),
                with: DocumentInput(path: secondPath, body: "conflict")
            )
            Issue.record("Expected occupied path update to fail.")
        } catch let error as MetaBrainStoreError {
            #expect(error == .pathAlreadyExists(secondPath, existingID: second.id))
        } catch {
            Issue.record("Expected MetaBrainStoreError.pathAlreadyExists, got \(error).")
        }

        #expect(try await store.getDocument(.path(firstPath)) == first)
        #expect(try await store.getDocument(.path(secondPath)) == second)
        #expect(try await store.listVersions(of: .documentID(first.id)).map(\.sequence) == [1])
    }
}

@Test func keepAllRetentionPreservesEveryFullSnapshotVersion() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let path = try DocumentPath("/retention/all")
        let created = try await store.putDocument(DocumentInput(
            path: path,
            body: "v1",
            retention: .keepAll
        ))
        _ = try await store.putDocument(DocumentInput(path: path, body: "v2"))
        _ = try await store.putDocument(DocumentInput(path: path, body: "v3"))

        let versions = try await store.listVersions(of: .documentID(created.id))

        #expect(versions.map(\.sequence) == [1, 2, 3])
        #expect(versions.map(\.snapshot.body) == ["v1", "v2", "v3"])
    }
}

@Test func keepMostRecentRetentionPrunesOnWrite() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let path = try DocumentPath("/retention/last")
        let created = try await store.putDocument(DocumentInput(
            path: path,
            body: "v1",
            retention: .keepMostRecent(2)
        ))
        _ = try await store.putDocument(DocumentInput(path: path, body: "v2"))
        _ = try await store.putDocument(DocumentInput(path: path, body: "v3"))
        _ = try await store.putDocument(DocumentInput(path: path, body: "v4"))

        let versions = try await store.listVersions(of: .documentID(created.id))

        #expect(versions.map(\.sequence) == [3, 4])
        #expect(versions.map(\.snapshot.body) == ["v3", "v4"])
    }
}

@Test func timeWindowRetentionKeepsCurrentVersionAndPrunesOlderSnapshots() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let path = try DocumentPath("/retention/window")
        let created = try await store.putDocument(DocumentInput(
            path: path,
            body: "old",
            retention: .keepWithin(0)
        ))
        _ = try await store.putDocument(DocumentInput(path: path, body: "current"))

        let versions = try await store.listVersions(of: .documentID(created.id))

        #expect(versions.map(\.sequence) == [2])
        #expect(versions.map(\.snapshot.body) == ["current"])
    }
}

@Test func explicitPruneAppliesRetentionPolicyToExistingVersions() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let path = try DocumentPath("/retention/manual")
        let created = try await store.putDocument(DocumentInput(path: path, body: "v1"))
        _ = try await store.putDocument(DocumentInput(path: path, body: "v2"))
        _ = try await store.putDocument(DocumentInput(path: path, body: "v3"))

        let result = try await store.prune(PruneRequest(
            reference: .documentID(created.id),
            policy: .keepMostRecent(1)
        ))
        let versions = try await store.listVersions(of: .documentID(created.id))

        #expect(result.prunedVersionCount == 2)
        #expect(result.retainedVersionCount == 1)
        #expect(versions.map(\.sequence) == [3])
        #expect(versions.map(\.snapshot.body) == ["v3"])
    }
}

@Test func explicitPruneCanRetainAllExistingVersions() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let path = try DocumentPath("/retention/noop")
        let created = try await store.putDocument(DocumentInput(path: path, body: "v1"))
        _ = try await store.putDocument(DocumentInput(path: path, body: "v2"))

        let result = try await store.prune(PruneRequest(
            reference: .documentID(created.id),
            policy: .keepAll
        ))

        #expect(result == PruneResult(prunedVersionCount: 0, retainedVersionCount: 2))
        #expect(try await store.listVersions(of: .documentID(created.id)).map(\.sequence) == [1, 2])
    }
}

@Test func retentionPoliciesPreservePinnedVersions() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let keepRecentID = try DocumentID(rawValue: "pinned-recent")
        let keepWithinID = try DocumentID(rawValue: "pinned-window")
        let path = try DocumentPath("/retention/pinned")
        let oldDate = Date(timeIntervalSince1970: 0)

        for version in [
            DocumentVersion(documentID: keepRecentID, sequence: 1, snapshot: DocumentInput(path: path, body: "pinned"), createdAt: oldDate, isPinned: true),
            DocumentVersion(documentID: keepRecentID, sequence: 2, snapshot: DocumentInput(path: path, body: "middle"), createdAt: oldDate),
            DocumentVersion(documentID: keepRecentID, sequence: 3, snapshot: DocumentInput(path: path, body: "current"), createdAt: oldDate),
            DocumentVersion(documentID: keepWithinID, sequence: 1, snapshot: DocumentInput(path: path, body: "pinned"), createdAt: oldDate, isPinned: true),
            DocumentVersion(documentID: keepWithinID, sequence: 2, snapshot: DocumentInput(path: path, body: "middle"), createdAt: oldDate),
            DocumentVersion(documentID: keepWithinID, sequence: 3, snapshot: DocumentInput(path: path, body: "current"), createdAt: oldDate)
        ] {
            let data = try storeTestCodec(options: store.options, for: DocumentVersion.self)
                .encode(MetaBrainRecordEnvelope(payload: version))
            try await store.writeRawValue(
                data,
                forKey: MetaBrainKeyspace.version(id: version.documentID, sequence: version.sequence)
            )
        }

        let recentResult = try await store.prune(PruneRequest(
            reference: .documentID(keepRecentID),
            policy: .keepMostRecent(1)
        ))
        let windowResult = try await store.prune(PruneRequest(
            reference: .documentID(keepWithinID),
            policy: .keepWithin(0)
        ))

        #expect(recentResult == PruneResult(prunedVersionCount: 1, retainedVersionCount: 2))
        #expect(windowResult == PruneResult(prunedVersionCount: 1, retainedVersionCount: 2))
        #expect(try await store.listVersions(of: .documentID(keepRecentID)).map(\.sequence) == [1, 3])
        #expect(try await store.listVersions(of: .documentID(keepWithinID)).map(\.sequence) == [1, 3])
    }
}

@Test func explicitPruneOfMissingDocumentReportsZeroCounts() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)

        let result = try await store.prune(PruneRequest(
            reference: .path(try DocumentPath("/missing")),
            policy: .keepMostRecent(1)
        ))

        #expect(result == PruneResult(prunedVersionCount: 0, retainedVersionCount: 0))
        #expect(try await store.listVersions(of: .path(try DocumentPath("/missing"))) == [])
    }
}

@Test func explicitPruneOfDocumentIDWithNoVersionsReportsZeroCounts() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let missingID = try DocumentID(rawValue: "missing-id")

        let result = try await store.prune(PruneRequest(
            reference: .documentID(missingID),
            policy: .keepAll
        ))

        #expect(result == PruneResult(prunedVersionCount: 0, retainedVersionCount: 0))
    }
}

@Test func currentVersionChunksIncludeConfiguredOverlap() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let body = String(repeating: "a", count: 3_600)
            + String(repeating: "b", count: 400)
            + String(repeating: "c", count: 200)
        let document = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/index/chunks"),
            body: body
        ))

        let chunks = try await store.currentChunks(for: document.id)

        #expect(chunks.count == 2)
        #expect(chunks.map(\.ordinal) == [0, 1])
        #expect(chunks[0].startOffset == 0)
        #expect(chunks[0].endOffset == 4_000)
        #expect(chunks[1].startOffset == 3_600)
        #expect(chunks[1].endOffset == 4_200)
        #expect(chunks[0].text.suffix(400) == chunks[1].text.prefix(400))
    }
}

@Test func currentVersionChunksPreserveUnicodeOffsetsAndOverlap() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let body = String(repeating: "é", count: 3_600)
            + String(repeating: "界", count: 400)
            + String(repeating: "🙂", count: 200)
        let document = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/index/unicode-chunks"),
            body: body
        ))

        let chunks = try await store.currentChunks(for: document.id)

        #expect(chunks.count == 2)
        #expect(chunks.map(\.ordinal) == [0, 1])
        #expect(chunks.map(\.startOffset) == [0, 3_600])
        #expect(chunks.map(\.endOffset) == [4_000, 4_200])
        #expect(chunks[0].text.count == 4_000)
        #expect(chunks[1].text.count == 600)
        #expect(chunks[0].text.suffix(400) == chunks[1].text.prefix(400))
    }
}

@Test func emptyDocumentBodyStoresCurrentEmptyChunkButNoTermIndexes() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let document = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/index/empty"),
            body: ""
        ))

        let chunks = try await store.currentChunks(for: document.id)

        #expect(chunks.count == 1)
        #expect(chunks.first?.ordinal == 0)
        #expect(chunks.first?.text == "")
        #expect(chunks.first?.startOffset == 0)
        #expect(chunks.first?.endOffset == 0)
        #expect(try await store.search(SearchQuery(text: "anything")) == [])
    }
}

@Test func tokenizationLowercasesTermsAndSplitsOnPunctuation() {
    #expect(MetaBrainStore.tokenize("Swift, SWIFT! café-42/path") == [
        "swift",
        "swift",
        "café",
        "42",
        "path"
    ])
}

@Test func editingDocumentReplacesCurrentTermIndexes() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let path = try DocumentPath("/index/terms")
        let created = try await store.putDocument(DocumentInput(
            path: path,
            body: "legacy-only term survives nowhere"
        ))

        #expect(try await store.documentIDs(matchingTerm: "legacy") == [created.id])
        #expect(try await store.documentIDs(matchingTerm: "fresh") == [])

        let updated = try await store.putDocument(DocumentInput(
            path: path,
            body: "fresh searchable term"
        ))

        #expect(updated.id == created.id)
        #expect(try await store.documentIDs(matchingTerm: "legacy") == [])
        #expect(try await store.documentIDs(matchingTerm: "fresh") == [created.id])
    }
}

@Test func editingDocumentRemovesStaleTagAndMetadataIndexes() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let path = try DocumentPath("/index/filter-edits")
        let created = try await store.putDocument(DocumentInput(
            path: path,
            body: "filterable content",
            tags: ["Legacy"],
            metadata: ["status": "draft"]
        ))

        _ = try await store.putDocument(DocumentInput(
            path: path,
            body: "filterable content",
            tags: ["Fresh"],
            metadata: ["status": "published"]
        ))

        #expect(try await store.documentIDs(tagged: "legacy") == [])
        #expect(try await store.documentIDs(tagged: "fresh") == [created.id])
        #expect(try await store.documentIDs(metadataKey: "status", value: "draft") == [])
        #expect(try await store.documentIDs(metadataKey: "status", value: "published") == [created.id])
    }
}

@Test func tagAndMetadataIndexesCanBeScanned() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let first = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/index/first"),
            body: "first",
            tags: ["Swift Notes", "Daily"],
            metadata: ["source/type": "Daily Note", "status": "draft"]
        ))
        let second = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/index/second"),
            body: "second",
            tags: ["Daily"],
            metadata: ["status": "draft"]
        ))

        #expect(try await store.documentIDs(tagged: "swift notes") == [first.id])
        #expect(try await store.documentIDs(tagged: "daily") == [first.id, second.id].sorted())
        #expect(try await store.documentIDs(metadataKey: "source/type", value: "daily note") == [first.id])
        #expect(try await store.documentIDs(metadataKey: "status", value: "draft") == [first.id, second.id].sorted())
    }
}

@Test func referencesCreateOutboundAndInboundIndexRecords() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let targetPath = try DocumentPath("/refs/target")
        let target = try await store.putDocument(DocumentInput(
            path: targetPath,
            body: "target"
        ))
        let source = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/refs/source"),
            body: "source",
            references: [
                .documentID(target.id),
                .path(targetPath),
                .externalURL(try #require(URL(string: "https://example.com/reference")))
            ]
        ))

        #expect(try await store.outboundReferences(from: source.id) == [target.id])
        #expect(try await store.inboundReferences(to: target.id) == [source.id])

        _ = try await store.putDocument(DocumentInput(
            path: source.path,
            body: "source without refs"
        ))

        #expect(try await store.outboundReferences(from: source.id) == [])
        #expect(try await store.inboundReferences(to: target.id) == [])
    }
}

@Test func unresolvedAndExternalReferencesDoNotCreateEdges() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let source = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/refs/unresolved-source"),
            body: "source",
            references: [
                .path(try DocumentPath("/refs/missing-target")),
                .externalURL(try #require(URL(string: "https://example.com/missing")))
            ]
        ))

        #expect(try await store.outboundReferences(from: source.id) == [])

        let target = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/refs/missing-target"),
            body: "target"
        ))

        #expect(try await store.outboundReferences(from: source.id) == [])
        #expect(try await store.inboundReferences(to: target.id) == [])
    }
}

@Test func searchRanksMultiTermMatchesByCoverageAndFrequency() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let strong = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/search/strong"),
            title: "Strong",
            body: "alpha beta alpha beta alpha"
        ))
        let weak = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/search/weak"),
            title: "Weak",
            body: "alpha alpha scattered"
        ))

        let results = try await store.search(SearchQuery(text: "alpha beta"))

        #expect(results.map(\.documentID).contains(strong.id))
        #expect(results.map(\.documentID).contains(weak.id))
        #expect(results.first?.documentID == strong.id)
        #expect((results.first?.score ?? 0) > (results.last?.score ?? 0))
    }
}

@Test func searchSortsTiesByDocumentIDAndChunkOrdinal() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let first = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/search/tie-a"),
            body: "needle"
        ))
        let second = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/search/tie-b"),
            body: "needle"
        ))
        let longBody = String(repeating: "filler ", count: 650) + " needle"
        let multiChunk = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/search/tie-c"),
            body: longBody
        ))

        let results = try await store.search(SearchQuery(text: "needle"))
        let ids = results.map(\.documentID)

        #expect(ids.contains(first.id))
        #expect(ids.contains(second.id))
        #expect(ids.contains(multiChunk.id))
        #expect(results.first { $0.documentID == multiChunk.id }?.chunkOrdinal == 1)
    }
}

@Test func searchSortsSameDocumentTieByChunkOrdinal() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let body = "needle " + String(repeating: "filler ", count: 650) + "needle"
        let document = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/search/chunk-tie"),
            body: body
        ))

        let results = try await store.search(SearchQuery(text: "needle"))

        #expect(results.filter { $0.documentID == document.id }.map(\.chunkOrdinal) == [0, 1])
    }
}

@Test func searchLimitMatchesFullSearchPrefix() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        _ = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/search/limit-strong"),
            body: "alpha beta alpha beta alpha"
        ))
        _ = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/search/limit-medium"),
            body: "alpha beta"
        ))
        _ = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/search/limit-weak"),
            body: "alpha only"
        ))

        let full = try await store.search(SearchQuery(text: "alpha beta", limit: 10))
        let limited = try await store.search(SearchQuery(text: "alpha beta", limit: 2))

        #expect(limited == Array(full.prefix(2)))
    }
}

@Test func searchLimitPreservesTieOrdering() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        _ = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/search/limit-tie-a"),
            body: "needle"
        ))
        _ = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/search/limit-tie-b"),
            body: "needle"
        ))
        _ = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/search/limit-tie-c"),
            body: "needle"
        ))

        let full = try await store.search(SearchQuery(text: "needle", limit: 10))
        let limited = try await store.search(SearchQuery(text: "needle", limit: 2))

        #expect(limited == Array(full.prefix(2)))
        #expect(limited.map(\.documentID) == Array(full.map(\.documentID).prefix(2)))
    }
}

@Test func searchLimitKeepsLaterHigherScoringChunk() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let body = "alpha "
            + String(repeating: "filler ", count: 700)
            + "alpha beta beta beta"
        let document = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/search/limit-later-stronger"),
            body: body
        ))

        let results = try await store.search(SearchQuery(text: "alpha beta", limit: 1))

        #expect(results.map(\.documentID) == [document.id])
        #expect(results.map(\.chunkOrdinal) == [1])
    }
}

@Test func searchLimitEvictsWeakTailWhenLaterDocumentRanksHigher() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let paths = try [
            DocumentPath("/search/limit-evict-a"),
            DocumentPath("/search/limit-evict-b"),
            DocumentPath("/search/limit-evict-c")
        ]
        var created: [StoredDocument] = []
        for path in paths {
            created.append(try await store.putDocument(DocumentInput(path: path, body: "placeholder")))
        }
        let sorted = created.sorted { $0.id < $1.id }
        let weakDocuments = sorted.prefix(2)
        let strongDocument = try #require(sorted.last)

        for document in weakDocuments {
            _ = try await store.putDocument(DocumentInput(
                path: document.path,
                body: "alpha weak"
            ))
        }
        _ = try await store.putDocument(DocumentInput(
            path: strongDocument.path,
            body: "alpha beta beta beta"
        ))

        let results = try await store.search(SearchQuery(text: "alpha beta", limit: 2))

        #expect(results.count == 2)
        #expect(results.first?.documentID == strongDocument.id)
        #expect(results.map(\.documentID).contains(strongDocument.id))
    }
}

@Test func searchLimitPreservesReferenceHintsOnRetainedResults() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let target = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/search/limit-target"),
            body: "target target target"
        ))
        let source = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/search/limit-source"),
            body: "source source source",
            references: [.documentID(target.id)]
        ))
        _ = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/search/limit-source-loser"),
            body: "source"
        ))
        _ = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/search/limit-target-loser"),
            body: "target"
        ))

        let outbound = try #require(try await store.search(SearchQuery(
            text: "source",
            includeLinkedDocuments: true,
            limit: 1
        )).first)
        let inbound = try #require(try await store.search(SearchQuery(
            text: "target",
            includeBacklinks: true,
            limit: 1
        )).first)

        #expect(outbound.documentID == source.id)
        #expect(outbound.linkedDocuments == [.documentID(target.id)])
        #expect(inbound.documentID == target.id)
        #expect(inbound.backlinks == [.documentID(source.id)])
    }
}

@Test func searchSkipsDanglingDocumentAndChunkPostings() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let fakeID = try DocumentID(rawValue: "fake-doc")
        let document = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/search/dangling"),
            body: "dangling"
        ))

        try await store.writeRawValue(
            Data(),
            forKey: MetaBrainKeyspace.term("ghost", id: fakeID, ordinal: 0)
        )
        try await store.writeRawValue(
            Data(),
            forKey: MetaBrainKeyspace.term("dangling", id: document.id, ordinal: 99)
        )

        #expect(try await store.search(SearchQuery(text: "ghost")) == [])
        #expect(try await store.search(SearchQuery(text: "dangling")).map(\.chunkOrdinal) == [0])
    }
}

@Test func nonTokenTermsAndExternalReferencesResolveToNoDocuments() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let url = try #require(URL(string: "https://example.com/doc"))

        #expect(try await store.documentIDs(matchingTerm: "!!!") == [])
        #expect(try await store.getDocument(.externalURL(url)) == nil)
    }
}

@Test func malformedIndexKeysUseDefensiveFallbacks() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let id = try DocumentID(rawValue: "doc-1")

        try await store.writeRawValue(Data(), forKey: MetaBrainKeyspace.tagPrefix("empty"))
        await #expect(throws: MetaBrainDomainError.invalidDocumentID("")) {
            try await store.documentIDs(tagged: "empty")
        }

        try await store.writeRawValue(Data(), forKey: MetaBrainKeyspace.termPrefix("bad"))
        await #expect(throws: MetaBrainDomainError.invalidDocumentID("")) {
            try await store.search(SearchQuery(text: "bad"))
        }

        try await store.writeRawValue(
            Data(),
            forKey: MetaBrainKeyspace.termPrefix("noordinal") + id.rawValue
        )
        try await store.writeRawValue(
            Data(),
            forKey: MetaBrainKeyspace.termPrefix("notnumber") + id.rawValue + "/not-a-number"
        )

        #expect(try await store.search(SearchQuery(text: "noordinal")) == [])
        #expect(try await store.search(SearchQuery(text: "notnumber")) == [])
    }
}

@Test func searchPathPrefixMatchesExactPathAndDescendantsOnly() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let exact = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/projects/meta"),
            body: "prefix needle"
        ))
        let child = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/projects/meta/child"),
            body: "prefix needle"
        ))
        _ = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/projects/metabrain"),
            body: "prefix needle"
        ))

        let results = try await store.search(SearchQuery(
            text: "needle",
            pathPrefix: try DocumentPath("/projects/meta")
        ))

        #expect(results.map(\.documentID).sorted() == [exact.id, child.id].sorted())
    }
}

@Test func searchAppliesPathTagAndMetadataFilters() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let matching = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/projects/metabrain/search"),
            body: "lexical context retrieval",
            tags: ["Search"],
            metadata: ["status": "active", "kind": "design"]
        ))
        _ = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/projects/other/search"),
            body: "lexical context retrieval",
            tags: ["Search"],
            metadata: ["status": "active", "kind": "design"]
        ))
        _ = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/projects/metabrain/draft"),
            body: "lexical context retrieval",
            tags: ["Draft"],
            metadata: ["status": "active", "kind": "design"]
        ))
        _ = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/projects/metabrain/archived"),
            body: "lexical context retrieval",
            tags: ["Search"],
            metadata: ["status": "archived", "kind": "design"]
        ))

        let results = try await store.search(SearchQuery(
            text: "lexical retrieval",
            pathPrefix: try DocumentPath("/projects/metabrain"),
            tags: ["search"],
            metadata: ["status": "active", "kind": "design"]
        ))

        #expect(results.map(\.documentID) == [matching.id])
        #expect(results.first?.path == matching.path)
    }
}

@Test func searchIntersectsMultipleTagAndMetadataFilters() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let matching = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/filters/matching"),
            body: "multi filter needle",
            tags: ["Search", "Daily"],
            metadata: ["status": "active", "kind": "design"]
        ))
        _ = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/filters/tag-miss"),
            body: "multi filter needle",
            tags: ["Search"],
            metadata: ["status": "active", "kind": "design"]
        ))
        _ = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/filters/meta-miss"),
            body: "multi filter needle",
            tags: ["Search", "Daily"],
            metadata: ["status": "active", "kind": "draft"]
        ))

        let tagAndMetadataResults = try await store.search(SearchQuery(
            text: "needle",
            tags: ["search", "daily"],
            metadata: ["status": "active", "kind": "design"]
        ))
        let metadataOnlyResults = try await store.search(SearchQuery(
            text: "needle",
            metadata: ["status": "active"]
        ))

        #expect(tagAndMetadataResults.map(\.documentID) == [matching.id])
        #expect(metadataOnlyResults.map(\.documentID).contains(matching.id))
    }
}

@Test func searchContextSortsNeighborsAndDropsDistantChunks() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let body = String(repeating: "before ", count: 600)
            + "needle "
            + String(repeating: "after ", count: 600)
        _ = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/search/context-sort"),
            body: body
        ))

        let result = try #require(try await store.search(SearchQuery(text: "needle")).first)

        #expect(result.chunkOrdinal == 1)
        #expect(result.context.map(\.ordinal) == [0, 2])
    }
}

@Test func searchReturnsNeighboringContextChunks() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let firstChunkText = String(repeating: "first context ", count: 340)
        let secondChunkText = "needle second context"
        let document = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/search/context"),
            body: firstChunkText + secondChunkText
        ))

        let result = try #require(try await store.search(SearchQuery(text: "needle")).first)

        #expect(result.documentID == document.id)
        #expect(result.chunkOrdinal == 1)
        #expect(result.snippet.contains("needle"))
        #expect(result.context.map(\.ordinal) == [0])
        #expect(result.context[0].text.contains("first context"))
    }
}

@Test func searchCanIncludeLinkedDocumentAndBacklinkHints() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let target = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/search/target"),
            body: "target clue"
        ))
        let source = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/search/source"),
            body: "source clue",
            references: [.documentID(target.id)]
        ))

        let outbound = try #require(try await store.search(SearchQuery(
            text: "source",
            includeLinkedDocuments: true
        )).first)
        let inbound = try #require(try await store.search(SearchQuery(
            text: "target",
            includeBacklinks: true
        )).first)

        #expect(outbound.documentID == source.id)
        #expect(outbound.linkedDocuments == [.documentID(target.id)])
        #expect(inbound.documentID == target.id)
        #expect(inbound.backlinks == [.documentID(source.id)])
    }
}

@Test func searchPreservesMultiChunkResultsFiltersAndReferenceHints() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let target = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/grouped/target"),
            body: "target clue"
        ))
        let sourceBody = "needle first "
            + String(repeating: "context ", count: 650)
            + "needle second"
        let source = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/grouped/source"),
            body: sourceBody,
            tags: ["grouped"],
            metadata: ["kind": "search"],
            references: [.documentID(target.id)]
        ))
        _ = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/grouped/other"),
            body: "needle filtered out",
            tags: ["grouped"],
            metadata: ["kind": "other"]
        ))

        let results = try await store.search(SearchQuery(
            text: "needle",
            pathPrefix: try DocumentPath("/grouped"),
            tags: ["grouped"],
            metadata: ["kind": "search"],
            includeLinkedDocuments: true,
            limit: 10
        ))

        #expect(results.map(\.documentID) == [source.id, source.id])
        #expect(results.map(\.chunkOrdinal) == [0, 1])
        #expect(results.allSatisfy { $0.linkedDocuments == [.documentID(target.id)] })
        #expect(results.first?.context.map(\.ordinal) == [1])
        #expect(results.last?.context.map(\.ordinal) == [0])
    }
}

@Test func searchReturnsNoResultsForMissingTermsAndEmptyQueries() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        _ = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/search/no-results"),
            body: "indexed content"
        ))

        #expect(try await store.search(SearchQuery(text: "absent")) == [])
        #expect(try await store.search(SearchQuery(text: "   ")) == [])
        #expect(try await store.search(SearchQuery(text: "indexed", limit: 0)) == [])
    }
}

@Test func searchSkipsDanglingChunkPostingsForExistingDocuments() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let document = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/search/missing-chunk"),
            body: "real content"
        ))
        try await store.writeRawValue(
            Data(),
            forKey: MetaBrainKeyspace.term("dangling", id: document.id, ordinal: 99)
        )

        let results = try await store.search(SearchQuery(text: "dangling"))

        #expect(results.isEmpty)
    }
}

@Test func searchCachesBacklinkHintsAcrossMultipleResultsForSameDocument() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let firstChunkText = "needle " + String(repeating: "alpha ", count: 700)
        let secondChunkText = "needle beta"
        let target = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/search/backlink-target"),
            body: firstChunkText + secondChunkText
        ))
        let source = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/search/backlink-source"),
            body: "source reference",
            references: [.documentID(target.id)]
        ))

        let results = try await store.search(SearchQuery(
            text: "needle",
            includeBacklinks: true,
            limit: 10
        ))
        let targetResults = results.filter { $0.documentID == target.id }

        #expect(targetResults.count == 2)
        #expect(targetResults.allSatisfy { $0.backlinks == [.documentID(source.id)] })
    }
}

@Test func patchDocumentUpdatesBodyAndPreservesDocumentFields() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let target = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/refs/target"),
            body: "target reference"
        ))
        let sourcePath = try DocumentPath("/notes/patch")
        let source = try await store.putDocument(DocumentInput(
            path: sourcePath,
            title: "Patchable",
            body: "alpha beta searchable\nstale term\nomega\n",
            tags: ["patch"],
            metadata: ["status": "active"],
            references: [.documentID(target.id)],
            retention: .keepAll
        ))
        let patch = """
        --- a/notes/patch
        +++ b/notes/patch
        @@ -1,3 +1,3 @@
         alpha beta searchable
        -stale term
        +fresh term
         omega
        """

        let patched = try await store.patchDocument(DocumentPatchRequest(
            reference: .path(sourcePath),
            unifiedDiff: patch
        ))

        #expect(patched.id == source.id)
        #expect(patched.path == sourcePath)
        #expect(patched.title == "Patchable")
        #expect(patched.tags == ["patch"])
        #expect(patched.metadata == ["status": "active"])
        #expect(patched.references == [.documentID(target.id)])
        #expect(patched.currentVersion == 2)
        #expect(patched.body == "alpha beta searchable\nfresh term\nomega\n")
        #expect(try await store.outboundReferences(from: source.id) == [target.id])
        #expect(try await store.search(SearchQuery(text: "fresh", tags: ["patch"])).map(\.documentID) == [source.id])
        #expect(try await store.search(SearchQuery(text: "stale")).isEmpty)

        let versions = try await store.listVersions(of: .path(sourcePath))
        #expect(versions.map(\.sequence) == [1, 2])
        #expect(versions.map(\.snapshot.body) == [
            "alpha beta searchable\nstale term\nomega\n",
            "alpha beta searchable\nfresh term\nomega\n"
        ])
    }
}

@Test func checkDocumentPatchDoesNotWriteNewVersion() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let path = try DocumentPath("/notes/check")
        let document = try await store.putDocument(DocumentInput(
            path: path,
            body: "one\ntwo\n"
        ))
        let patch = """
        @@ -1,2 +1,2 @@
         one
        -two
        +TWO
        """

        try await store.checkDocumentPatch(DocumentPatchRequest(
            reference: .documentID(document.id),
            unifiedDiff: patch
        ))

        let fetched = try await store.getDocument(.path(path))
        let versions = try await store.listVersions(of: .path(path))
        #expect(fetched?.currentVersion == 1)
        #expect(fetched?.body == "one\ntwo\n")
        #expect(versions.map(\.sequence) == [1])
    }
}

@Test func patchDocumentAppliesRetentionAndRejectsMissingDocuments() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let path = try DocumentPath("/notes/retained-patch")
        try await store.putDocument(DocumentInput(
            path: path,
            body: "before\n"
        ))
        let patch = """
        @@ -1 +1 @@
        -before
        +after
        """

        try await store.patchDocument(DocumentPatchRequest(
            reference: .path(path),
            unifiedDiff: patch,
            retention: .keepMostRecent(1)
        ))

        let versions = try await store.listVersions(of: .path(path))
        #expect(versions.map(\.sequence) == [2])

        await #expect(throws: MetaBrainPatchError.documentNotFound) {
            try await store.patchDocument(DocumentPatchRequest(
                reference: .path(try DocumentPath("/missing")),
                unifiedDiff: patch
            ))
        }
    }
}

@Test func listDirectoryReadsIndexedDirectRecursiveAndDirectoryOnlyEntries() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)

        #expect(try await store.listDirectory().isEmpty)

        let notes = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/notes"),
            body: "folder document"
        ))
        let today = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/notes/today"),
            body: "daily note"
        ))
        let archived = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/notes/archive/final"),
            body: "archived note"
        ))
        _ = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/refs/source"),
            body: "reference note"
        ))

        let rootEntries = try await store.listDirectory()
        let notesEntry = try #require(rootEntries.first { $0.path == notes.path })
        let notesChildren = try await store.listDirectory(path: notes.path)
        let noteDirectories = try await store.listDirectory(
            path: notes.path,
            directoriesOnly: true
        )
        let recursiveNotes = try await store.listDirectory(path: notes.path, recursive: true)
        let recursiveDirectories = try await store.listDirectory(
            path: try DocumentPath("/"),
            recursive: true,
            directoriesOnly: true
        )

        #expect(rootEntries.map(\.path.rawValue) == ["/notes", "/refs"])
        #expect(notesEntry.hasChildren)
        #expect(notesEntry.documentID == notes.id)
        #expect(notesEntry.createdAt == notes.createdAt)
        #expect(notesEntry.updatedAt == notes.updatedAt)
        #expect(notesChildren.map(\.path.rawValue) == ["/notes/archive", "/notes/today"])
        #expect(notesChildren.map(\.hasChildren) == [true, false])
        #expect(noteDirectories.map(\.path.rawValue) == ["/notes/archive"])
        #expect(recursiveNotes.map(\.path.rawValue) == [
            "/notes/archive",
            "/notes/archive/final",
            "/notes/today"
        ])
        #expect(recursiveNotes.first { $0.path == today.path }?.documentID == today.id)
        #expect(recursiveNotes.first { $0.path == archived.path }?.documentID == archived.id)
        #expect(recursiveDirectories.map(\.path.rawValue) == [
            "/notes",
            "/notes/archive",
            "/refs"
        ])
    }
}

@Test func treeHonorsDepthAndDirectoryOnlyOptions() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        _ = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/a/b/c"),
            body: "deep note"
        ))
        _ = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/a/root"),
            body: "shallow note"
        ))

        let rootOnly = try await store.tree(TreeQuery(maxDepth: 0))
        let oneLevel = try await store.tree(TreeQuery(maxDepth: 1))
        let twoLevels = try await store.tree(TreeQuery(maxDepth: 2))
        let directoriesOnly = try await store.tree(TreeQuery(directoriesOnly: true))

        #expect(rootOnly == [])
        #expect(oneLevel.map(\.path.rawValue) == ["/a"])
        #expect(twoLevels.map(\.path.rawValue) == ["/a", "/a/b", "/a/root"])
        #expect(directoriesOnly.map(\.path.rawValue) == ["/a", "/a/b"])
    }
}

@Test func treeIndexRemovesOldEmptyAncestorsAfterRename() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let created = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/old/path/doc"),
            body: "before rename"
        ))

        let renamed = try await store.updateDocument(
            .documentID(created.id),
            with: DocumentInput(
                path: try DocumentPath("/new/path/doc"),
                body: "after rename"
            )
        )

        let rootEntries = try await store.listDirectory()
        let oldEntries = try await store.listDirectory(path: try DocumentPath("/old"), recursive: true)
        let newEntries = try await store.listDirectory(path: try DocumentPath("/new/path"))

        #expect(renamed.id == created.id)
        #expect(rootEntries.map(\.path.rawValue) == ["/new"])
        #expect(oldEntries == [])
        #expect(newEntries.map(\.path.rawValue) == ["/new/path/doc"])
        #expect(newEntries.first?.documentID == created.id)
    }
}

@Test func treeIndexPreservesSharedOldAncestorsAfterRename() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let moved = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/old/path/moved"),
            body: "move me"
        ))
        let sibling = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/old/path/sibling"),
            body: "stay here"
        ))

        _ = try await store.updateDocument(
            .documentID(moved.id),
            with: DocumentInput(
                path: try DocumentPath("/new/path/moved"),
                body: "moved"
            )
        )

        let rootEntries = try await store.listDirectory()
        let oldPathEntries = try await store.listDirectory(path: try DocumentPath("/old/path"))
        let newPathEntries = try await store.listDirectory(path: try DocumentPath("/new/path"))

        #expect(rootEntries.map(\.path.rawValue) == ["/new", "/old"])
        #expect(oldPathEntries.map(\.path.rawValue) == ["/old/path/sibling"])
        #expect(oldPathEntries.first?.documentID == sibling.id)
        #expect(newPathEntries.map(\.path.rawValue) == ["/new/path/moved"])
        #expect(newPathEntries.first?.documentID == moved.id)
    }
}

@Test func treeIndexPreservesDocumentThatIsAlsoDirectoryAfterChildRename() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let parent = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/topic"),
            body: "parent document"
        ))
        let child = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/topic/child"),
            body: "child document"
        ))

        _ = try await store.updateDocument(
            .documentID(child.id),
            with: DocumentInput(
                path: try DocumentPath("/other/child"),
                body: "moved child"
            )
        )

        let rootEntries = try await store.listDirectory()
        let topicEntries = try await store.listDirectory(path: try DocumentPath("/topic"))
        let topicEntry = try #require(rootEntries.first { $0.path == parent.path })

        #expect(rootEntries.map(\.path.rawValue) == ["/other", "/topic"])
        #expect(topicEntry.documentID == parent.id)
        #expect(!topicEntry.hasChildren)
        #expect(topicEntries == [])
    }
}

@Test func treeIndexUpdatesDocumentEntryInPlaceWithoutChangingBranches() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let original = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/same/path/doc"),
            body: "before"
        ))

        let updated = try await store.putDocument(DocumentInput(
            path: original.path,
            body: "after"
        ))
        let entries = try await store.listDirectory(path: try DocumentPath("/same/path"))

        #expect(entries.map(\.path) == [original.path])
        #expect(entries.first?.documentID == original.id)
        #expect(entries.first?.updatedAt == updated.updatedAt)
    }
}

@Test func caseSensitiveTreePathsRemainDistinctAcrossWritesAndExports() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let root = try DocumentPath("/")
        let rootDocument = try await store.putDocument(DocumentInput(path: root, body: "root"))
        let upperParent = try await store.putDocument(DocumentInput(path: try DocumentPath("/Topic"), body: "upper parent"))
        let lowerParent = try await store.putDocument(DocumentInput(path: try DocumentPath("/topic"), body: "lower parent"))
        let upperLeaf = try await store.putDocument(DocumentInput(path: try DocumentPath("/Topic/Sub/Note"), body: "upper leaf"))
        let lowerLeaf = try await store.putDocument(DocumentInput(path: try DocumentPath("/Topic/Sub/note"), body: "lower leaf"))
        let otherBranchLeaf = try await store.putDocument(DocumentInput(path: try DocumentPath("/topic/Sub/Note"), body: "other branch"))

        #expect(try await store.listDirectory().map(\.documentID) == [upperParent.id, lowerParent.id])
        #expect(try await store.listDirectory(path: try DocumentPath("/Topic/Sub")).map(\.documentID) == [upperLeaf.id, lowerLeaf.id])
        #expect(try await store.tree(TreeQuery(path: try DocumentPath("/topic"))).compactMap(\.documentID) == [otherBranchLeaf.id])
        #expect(try await store.listDirectory(path: try DocumentPath("/Topic/sub")).isEmpty)
        #expect(try await store.dump(DocumentDumpQuery(path: upperParent.path)).map(\.documentID) == [upperParent.id, upperLeaf.id, lowerLeaf.id])
        #expect(try await store.dump(DocumentDumpQuery(path: lowerParent.path)).map(\.documentID) == [lowerParent.id, otherBranchLeaf.id])
        #expect(try await store.dump(DocumentDumpQuery(path: root)).map(\.documentID) == [rootDocument.id, upperParent.id, upperLeaf.id, lowerLeaf.id, lowerParent.id, otherBranchLeaf.id])

        let movedPath = try DocumentPath("/Topic/Sub/NOTE")
        let moved = try await store.moveDocument(.path(upperLeaf.path), to: movedPath)
        #expect(moved.document.id == upperLeaf.id)
        #expect(try await store.getDocument(.path(upperLeaf.path)) == nil)
        #expect(try await store.getDocument(.path(lowerLeaf.path), trackingRead: false) == lowerLeaf)
        #expect(try await store.deleteDocument(.path(otherBranchLeaf.path)))
        #expect(try await store.listDirectory(path: lowerParent.path).isEmpty)
        #expect(try await store.listDirectory(path: try DocumentPath("/Topic/Sub")).map(\.path) == [movedPath, lowerLeaf.path])
        #expect(try await store.dump(DocumentDumpQuery(path: root)).map(\.documentID) == [rootDocument.id, upperParent.id, upperLeaf.id, lowerLeaf.id, lowerParent.id])
    }
}

@Test func caseSensitiveTreeMigrationRebuildsLegacyCollisions() async throws {
    try await withTemporaryStoreFixture { fixture in
        let legacyStore = try MetaBrainStore(url: fixture.storeURL)
        let parent = try await seedLegacyDocument(in: legacyStore, id: "z-parent", path: "/Folder")
        let upper = try await seedLegacyDocument(in: legacyStore, id: "a-upper", path: "/Folder/Page", schemaVersion: 2)
        let lower = try await seedLegacyDocument(in: legacyStore, id: "b-lower", path: "/folder/page")
        let legacyRootKey = "tree/%2F/folder"
        let obsoleteKey = "tree/%2F/obsolete"
        try await legacyStore.putCompressedRecord(TreeRecordFixture(path: "/folder", hasChildren: true), forKey: legacyRootKey)
        try await legacyStore.putCompressedRecord(TreeRecordFixture(path: "/folder/page", hasChildren: false, document: lower), forKey: "tree/%2Ffolder/page")
        try await legacyStore.putCompressedRecord(TreeRecordFixture(path: "/obsolete", hasChildren: true), forKey: obsoleteKey)
        await legacyStore.close()

        let store = try MetaBrainStore(url: fixture.storeURL)
        let root = try DocumentPath("/")
        #expect(try await store.getDocument(.path(upper.path), trackingRead: false) == upper)
        #expect(try await store.rawValue(forKey: MetaBrainKeyspace.treeLayout) == nil)

        async let rootEntries = store.listDirectory()
        async let folderEntries = store.listDirectory(path: parent.path, recursive: true)
        async let dump = store.dump(DocumentDumpQuery(path: root, versionSelection: .allRetained))
        let (rootList, folderList, exportedVersions) = try await (rootEntries, folderEntries, dump)

        #expect(rootList.map(\.path.rawValue) == ["/Folder", "/folder"])
        #expect(rootList.first?.documentID == parent.id)
        #expect(rootList.first?.hasChildren == true)
        #expect(rootList.first?.createdAt == parent.createdAt)
        #expect(folderList.map(\.documentID) == [upper.id])
        #expect(exportedVersions.map(\.documentID) == [parent.id, parent.id, upper.id, upper.id, lower.id, lower.id])
        #expect(exportedVersions.map(\.version) == [1, 2, 1, 2, 1, 2])
        #expect(try await store.rawValue(forKey: obsoleteKey) == nil)
        #expect(try await store.rawValue(forKey: MetaBrainKeyspace.treeLayout) != nil)
        await store.close()

        let reopened = try MetaBrainStore(url: fixture.storeURL)
        #expect(try await reopened.dump(DocumentDumpQuery(path: root)).map(\.documentID) == [parent.id, upper.id, lower.id])
    }
}

@Test func caseSensitiveTreeMigrationPreservesFutureRecordsAndCanRetry() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let document = try await seedLegacyDocument(in: store, id: "archive", path: "/Archive")
        let newPath = try DocumentPath("/New")
        let foldedKey = "tree/%2F/archive"
        let caseSensitiveKey = "tree/%2F/Archive"
        let record = try TreeRecordFixture(path: "/Archive", hasChildren: false, document: document)
        let data = try storeTestCodec(options: store.options, for: TreeRecordFixture.self).encode(
            MetaBrainRecordEnvelope(schemaVersion: 2, payload: record)
        )
        try await store.writeRawValue(data, forKey: foldedKey)

        await #expect(throws: MetaBrainStoreError.newerRecordSchemaVersion(2, operation: "rebuild document tree")) {
            try await store.putDocument(DocumentInput(path: newPath, body: "first attempt"))
        }
        #expect(try await store.getDocument(.path(newPath), trackingRead: false) == nil)
        #expect(try await store.rawValue(forKey: foldedKey) == data)
        #expect(try await store.rawValue(forKey: caseSensitiveKey) == nil)
        #expect(try await store.rawValue(forKey: MetaBrainKeyspace.treeLayout) == nil)

        try await store.deleteRawValue(forKey: foldedKey)
        try await store.writeRawValue(data, forKey: caseSensitiveKey)
        async let new = store.putDocument(DocumentInput(path: newPath, body: "second attempt"))
        async let list = store.listDirectory()
        let (created, entries) = try await (new, list)
        #expect(entries.contains { $0.documentID == document.id })
        #expect(try await store.listDirectory().map(\.documentID) == [document.id, created.id])
        #expect(try await store.rawValue(forKey: caseSensitiveKey) == data)
        await #expect(throws: MetaBrainStoreError.newerRecordSchemaVersion(2, operation: "delete document tree")) {
            try await store.deleteDocument(.documentID(document.id))
        }
    }
}

private func seedLegacyDocument(
    in store: MetaBrainStore,
    id rawID: String,
    path rawPath: String,
    schemaVersion: UInt8 = 1
) async throws -> StoredDocument {
    let id = try DocumentID(rawValue: rawID)
    let path = try DocumentPath(rawPath)
    let createdAt = Date(timeIntervalSince1970: 1)
    let updatedAt = Date(timeIntervalSince1970: 2)
    let document = StoredDocument(id: id, path: path, body: "current", currentVersion: 2, createdAt: createdAt, updatedAt: updatedAt)
    let data = try storeTestCodec(options: store.options, for: StoredDocumentRecordFixture.self)
        .encode(MetaBrainRecordEnvelope(schemaVersion: schemaVersion, payload: StoredDocumentRecordFixture(document: document, retention: .keepAll)))
    try await store.writeRawValue(data, forKey: MetaBrainKeyspace.document(id: id))
    try await store.writeRawValue(Data(id.rawValue.utf8), forKey: MetaBrainKeyspace.documentPath(path))
    for (sequence, date, body) in [(UInt64(1), createdAt, "previous"), (UInt64(2), updatedAt, document.body)] {
        let version = DocumentVersion(documentID: id, sequence: sequence, snapshot: DocumentInput(path: path, body: body), createdAt: date)
        try await store.putCompressedRecord(version, forKey: MetaBrainKeyspace.version(id: id, sequence: sequence))
    }
    return document
}

@Test func treeIndexIgnoresMalformedDescendantPathKeys() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let path = try DocumentPath("/corrupt")

        try await store.writeRawValue(
            Data("bad-id".utf8),
            forKey: MetaBrainKeyspace.documentPathDescendantPrefix(path) + "\u{0}"
        )
        let document = try await store.putDocument(DocumentInput(
            path: path,
            body: "before"
        ))

        let updated = try await store.putDocument(DocumentInput(
            path: document.path,
            body: "after"
        ))
        let entries = try await store.listDirectory()

        #expect(updated.id == document.id)
        #expect(entries.map(\.path) == [path])
        #expect(entries.first?.documentID == document.id)
        #expect(entries.first?.hasChildren == false)
    }
}

@Test func rootPathDocumentDoesNotCreateSyntheticTreeChild() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let root = try DocumentPath("/")
        let document = try await store.putDocument(DocumentInput(
            path: root,
            body: "root document"
        ))

        #expect(try await store.getDocument(.path(root)) == document)
        #expect(try await store.listDirectory().isEmpty)
        #expect(try await store.tree().isEmpty)
    }
}

@Test func dumpCurrentDocumentsIncludesExactPathAndDescendantDocumentsOnly() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let target = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/refs/target"),
            body: "reference target"
        ))
        let notes = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/notes"),
            title: "Notes",
            body: "root note é",
            tags: ["dump"],
            metadata: ["kind": "folder"],
            references: [
                .documentID(target.id),
                .path(target.path),
                .externalURL(try #require(URL(string: "https://example.com/dump")))
            ]
        ))
        let archived = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/notes/archive/final"),
            body: "archived"
        ))
        let today = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/notes/today.md"),
            body: "today"
        ))
        _ = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/other"),
            body: "outside"
        ))

        let entries = try await store.dump(DocumentDumpQuery(path: try DocumentPath("/notes")))

        #expect(entries.map(\.documentID) == [notes.id, archived.id, today.id])
        #expect(entries.map(\.path.rawValue) == ["/notes", "/notes/archive/final", "/notes/today.md"])
        #expect(entries.map(\.version) == [1, 1, 1])
        #expect(entries.allSatisfy { $0.isCurrent })
        #expect(entries.first?.title == "Notes")
        #expect(entries.first?.body == "root note é")
        #expect(entries.first?.bodyCharacterCount == 11)
        #expect(entries.first?.bodyUTF8ByteCount == 12)
        #expect(entries.first?.tags == ["dump"])
        #expect(entries.first?.metadata == ["kind": "folder"])
        #expect(entries.first?.references == [
            DocumentDumpReference(kind: .documentID, value: target.id.rawValue),
            DocumentDumpReference(kind: .path, value: target.path.rawValue),
            DocumentDumpReference(kind: .externalURL, value: "https://example.com/dump")
        ])
        #expect(entries.first?.fileSystemPath == nil)
    }
}

@Test func dumpCanIncludeRootDocumentAndReportsMissingPathAsEmpty() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let root = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/"),
            body: "root body"
        ))
        let child = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/child"),
            body: "child body"
        ))

        let rootEntries = try await store.dump(DocumentDumpQuery(path: try DocumentPath("/")))
        let missingEntries = try await store.dump(DocumentDumpQuery(path: try DocumentPath("/missing")))

        #expect(rootEntries.map(\.documentID) == [root.id, child.id])
        #expect(rootEntries.map(\.path.rawValue) == ["/", "/child"])
        #expect(missingEntries.isEmpty)
    }
}

@Test func dumpAllRetainedVersionsPreservesVersionSnapshotsAndCurrentFlag() async throws {
    try await withTemporaryStoreFixture { fixture in
        let store = try MetaBrainStore(url: fixture.storeURL)
        let target = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/refs/version-target"),
            body: "target"
        ))
        let created = try await store.putDocument(DocumentInput(
            path: try DocumentPath("/history/doc"),
            title: "Draft",
            body: "v1",
            tags: ["old"],
            metadata: ["stage": "draft"],
            references: [.documentID(target.id)],
            retention: .keepAll
        ))
        let updated = try await store.updateDocument(
            .documentID(created.id),
            with: DocumentInput(
                path: try DocumentPath("/history/archive/doc"),
                title: "Final",
                body: "v2",
                tags: ["new"],
                metadata: ["stage": "final"],
                references: [.path(target.path)]
            )
        )

        let entries = try await store.dump(DocumentDumpQuery(
            path: try DocumentPath("/history/archive"),
            versionSelection: .allRetained
        ))

        #expect(entries.map(\.documentID) == [created.id, created.id])
        #expect(entries.map(\.path.rawValue) == ["/history/doc", "/history/archive/doc"])
        #expect(entries.map(\.title) == ["Draft", "Final"])
        #expect(entries.map(\.body) == ["v1", "v2"])
        #expect(entries.map(\.version) == [1, 2])
        #expect(entries.map(\.isCurrent) == [false, true])
        #expect(entries.map(\.tags) == [["old"], ["new"]])
        #expect(entries.map(\.metadata) == [["stage": "draft"], ["stage": "final"]])
        #expect(entries.map(\.references) == [
            [DocumentDumpReference(kind: .documentID, value: target.id.rawValue)],
            [DocumentDumpReference(kind: .path, value: target.path.rawValue)]
        ])
        #expect(entries.last?.versionCreatedAt == updated.updatedAt)
    }
}

@Test func dumpFileWriterMirrorsPathsAndWritesVersionedUTF8Copies() throws {
    let id = try DocumentID(rawValue: "doc-1")
    let outputDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("MetaBrainDumpWriterTests-\(UUID().uuidString)", isDirectory: true)
    defer {
        try? FileManager.default.removeItem(at: outputDirectory)
    }
    let utc = TimeZone(secondsFromGMT: 0)!
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = utc
    let date = try #require(calendar.date(from: DateComponents(
        timeZone: utc,
        year: 2026,
        month: 5,
        day: 17,
        hour: 11,
        minute: 2,
        second: 3
    )))
    let entries = [
        DocumentDumpEntry(
            documentID: id,
            path: try DocumentPath("/notes/readme.md"),
            title: "Read Me",
            body: "hello é",
            version: 7,
            versionCreatedAt: date,
            isCurrent: true,
            tags: [],
            metadata: [:],
            references: []
        ),
        DocumentDumpEntry(
            documentID: id,
            path: try DocumentPath("/"),
            title: nil,
            body: "root",
            version: 2,
            versionCreatedAt: Date(timeIntervalSince1970: 0),
            isCurrent: false,
            tags: [],
            metadata: [:],
            references: []
        ),
        DocumentDumpEntry(
            documentID: id,
            path: try DocumentPath("/bad:name"),
            title: nil,
            body: "colon",
            version: 3,
            versionCreatedAt: Date(timeIntervalSince1970: 0),
            isCurrent: false,
            tags: [],
            metadata: [:],
            references: []
        ),
        DocumentDumpEntry(
            documentID: id,
            path: try DocumentPath("/notes/config"),
            title: nil,
            body: #"{"enabled":true}"#,
            version: 4,
            versionCreatedAt: Date(timeIntervalSince1970: 0),
            isCurrent: false,
            tags: [],
            metadata: [:],
            references: []
        ),
        DocumentDumpEntry(
            documentID: id,
            path: try DocumentPath("/notes/list"),
            title: nil,
            body: #"[{"name":"first"}]"#,
            version: 5,
            versionCreatedAt: Date(timeIntervalSince1970: 0),
            isCurrent: false,
            tags: [],
            metadata: [:],
            references: []
        )
    ]

    let copied = try DocumentDumpFileWriter().write(entries, to: outputDirectory)
    let readmeURL = outputDirectory
        .appendingPathComponent("notes", isDirectory: true)
        .appendingPathComponent("readme__doc-1__v7__20260517T110203Z.md")
    let rootURL = outputDirectory.appendingPathComponent("root__doc-1__v2__19700101T000000Z.md")
    let colonURL = outputDirectory.appendingPathComponent("bad_name__doc-1__v3__19700101T000000Z.md")
    let jsonURL = outputDirectory
        .appendingPathComponent("notes", isDirectory: true)
        .appendingPathComponent("config__doc-1__v4__19700101T000000Z.json")
    let jsonArrayURL = outputDirectory
        .appendingPathComponent("notes", isDirectory: true)
        .appendingPathComponent("list__doc-1__v5__19700101T000000Z.json")

    #expect(copied.map(\.fileSystemPath) == [
        readmeURL.path,
        rootURL.path,
        colonURL.path,
        jsonURL.path,
        jsonArrayURL.path
    ])
    #expect(try String(contentsOf: readmeURL, encoding: .utf8) == "hello é")
    #expect(try String(contentsOf: rootURL, encoding: .utf8) == "root")
    #expect(try String(contentsOf: colonURL, encoding: .utf8) == "colon")
    #expect(try String(contentsOf: jsonURL, encoding: .utf8) == #"{"enabled":true}"#)
    #expect(try String(contentsOf: jsonArrayURL, encoding: .utf8) == #"[{"name":"first"}]"#)
}

@Test func dumpEntryEncodesStableJSONFields() throws {
    let entry = DocumentDumpEntry(
        documentID: try DocumentID(rawValue: "doc-1"),
        path: try DocumentPath("/notes/readme.md"),
        title: "Read Me",
        body: "hello",
        version: 7,
        versionCreatedAt: Date(timeIntervalSince1970: 0),
        isCurrent: true,
        tags: ["docs"],
        metadata: ["kind": "note"],
        references: [
            DocumentDumpReference(kind: .path, value: "/notes/source")
        ],
        fileSystemPath: "/tmp/readme.md"
    )
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    let data = try encoder.encode(entry)
    let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let references = try #require(object["references"] as? [[String: String]])

    #expect(object["documentID"] as? String == "doc-1")
    #expect(object["path"] as? String == "/notes/readme.md")
    #expect(object["title"] as? String == "Read Me")
    #expect(object["body"] as? String == "hello")
    #expect(object["version"] as? Int == 7)
    #expect(object["versionCreatedAt"] as? String == "1970-01-01T00:00:00Z")
    #expect(object["isCurrent"] as? Bool == true)
    #expect(object["tags"] as? [String] == ["docs"])
    #expect(object["metadata"] as? [String: String] == ["kind": "note"])
    #expect(references == [["kind": "path", "value": "/notes/source"]])
    #expect(object["bodyCharacterCount"] as? Int == 5)
    #expect(object["bodyUTF8ByteCount"] as? Int == 5)
    #expect(object["fileSystemPath"] as? String == "/tmp/readme.md")
}
