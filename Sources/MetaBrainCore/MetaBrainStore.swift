import Crypto
import Foundation
import LevelDBTyped
import LevelDBZstd
import swift_leveldb

public struct MetaBrainStoreOptions: Equatable, Sendable {
    public static let `default` = MetaBrainStoreOptions()

    public var createIfMissing: Bool
    public var errorIfExists: Bool
    public var paranoidChecks: Bool
    public var zstdCompressionLevel: Int32
    public var zstdAdaptiveMinimumSavingsRatio: Double
    public var lruCacheCapacity: Int?
    public var bloomFilterBitsPerKey: Int?

    public init(
        createIfMissing: Bool = true,
        errorIfExists: Bool = false,
        paranoidChecks: Bool = true,
        zstdCompressionLevel: Int32 = 9,
        zstdAdaptiveMinimumSavingsRatio: Double = 0.10,
        lruCacheCapacity: Int? = 64 * 1024 * 1024,
        bloomFilterBitsPerKey: Int? = 10
    ) {
        self.createIfMissing = createIfMissing
        self.errorIfExists = errorIfExists
        self.paranoidChecks = paranoidChecks
        self.zstdCompressionLevel = zstdCompressionLevel
        self.zstdAdaptiveMinimumSavingsRatio = zstdAdaptiveMinimumSavingsRatio
        self.lruCacheCapacity = lruCacheCapacity
        self.bloomFilterBitsPerKey = bloomFilterBitsPerKey
    }

    var levelDBOptions: LevelDBStoreOptions {
        LevelDBStoreOptions(
            createIfMissing: createIfMissing,
            errorIfExists: errorIfExists,
            paranoidChecks: paranoidChecks,
            compression: Database.OpenOptions.Compression.none,
            lruCacheCapacity: lruCacheCapacity,
            bloomFilterBitsPerKey: bloomFilterBitsPerKey
        )
    }
}

public enum MetaBrainStoreError: Error, Equatable, Sendable, CustomStringConvertible {
    case storeNotFound(path: String)
    case openFailed(path: String, message: String)
    case operationFailed(message: String)
    case documentNotFound(String)
    case lintScopeNotFound(DocumentPath)
    case documentVersionNotFound(reference: String, version: UInt64)
    case invalidDocumentVersion(UInt64)
    case pathAlreadyExists(DocumentPath, existingID: DocumentID)
    case documentVersionConflict(DocumentPath, expected: UInt64, actual: UInt64?)
    case documentVersionExhausted(DocumentPath)
    case bodyOnlyCannotCreate
    case currentVersionCannotBeRemoved(DocumentID, sequence: UInt64)
    case unsupportedRecordSchemaVersion(UInt8)
    case newerRecordSchemaVersion(UInt8, operation: String)

    public var description: String {
        switch self {
        case .storeNotFound(let path):
            "No metaBrain store found at \(path)."
        case .openFailed(let path, let message):
            "Could not open metaBrain store at \(path): \(message)"
        case .operationFailed(let message):
            "LevelDB operation failed: \(message)"
        case .documentNotFound(let reference):
            "Document not found: \(reference)."
        case .lintScopeNotFound(let path):
            "No document or descendants found at lint path \(path)."
        case .documentVersionNotFound(let reference, let version):
            "Document version \(version) not found for \(reference). Check the document reference and retained versions."
        case .invalidDocumentVersion(let version):
            "Document version must be greater than zero, got \(version)."
        case .pathAlreadyExists(let path, let existingID):
            "Document path \(path.rawValue) already points to document \(existingID.rawValue)."
        case .documentVersionConflict(let path, let expected, let actual):
            if let actual {
                "Version conflict at \(path.rawValue): expected version \(expected), found version \(actual)."
            } else {
                "Version conflict at \(path.rawValue): expected version \(expected), document does not exist."
            }
        case .documentVersionExhausted(let path):
            "Document \(path.rawValue) has reached the maximum version number."
        case .bodyOnlyCannotCreate:
            "A body-only write cannot be combined with create-only version 0."
        case .currentVersionCannotBeRemoved(let id, let sequence):
            "Cannot remove current version \(sequence) of document \(id.rawValue)."
        case .unsupportedRecordSchemaVersion(let version):
            "Unsupported metaBrain record schema version: \(version)."
        case .newerRecordSchemaVersion(let version, let operation):
            "This metaBrain store contains record schema version \(version), which is newer than this tool can safely modify during \(operation). Upgrade metaBrain to modify these records."
        }
    }
}

public final class MetaBrainStore: Sendable {
    public let url: URL
    public let options: MetaBrainStoreOptions

    private let records: MetaBrainStoreDatabase
    private let canonicalOperationStorePath: String
    private let operationStoreIdentity: Result<UUID, MetaBrainStoreError>
    private let writes = MetaBrainWriteCoordinator()
    private let treeIndex = MetaBrainIndexPreparation()
    private let searchFieldIndex = MetaBrainIndexPreparation()
    private let citationIndex = MetaBrainIndexPreparation()
    private let sourceManifests = LastSourceManifest()
    private static let chunkTargetCharacterCount = 4_000
    private static let chunkOverlapCharacterCount = 400
    private static let emptyIndexValue = Data()
    private static let bulkReadOptions = Database.ReadOptions(fillCache: false)
    private static let caseSensitiveTreeLayout = Data([1])
    private static let currentSearchFieldLayout = Data([2])
    private static let currentCitationLayout = Data([3])

    public convenience init(path: String, options: MetaBrainStoreOptions = .default) throws {
        try self.init(url: URL(fileURLWithPath: path, isDirectory: true), options: options)
    }

    /// Returns whether the path contains LevelDB's marker for an initialized store.
    /// Opening the store still validates its manifest and records.
    public static func exists(at url: URL) -> Bool {
        let marker = url.appendingPathComponent("CURRENT", isDirectory: false)
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: marker.path, isDirectory: &isDirectory)
            && !isDirectory.boolValue
    }

    /// Checks for an existing store without opening LevelDB or creating any files.
    public static func requireExistingStore(at url: URL) throws {
        guard exists(at: url) else {
            throw MetaBrainStoreError.storeNotFound(path: url.path)
        }
    }

    public convenience init(url: URL, options: MetaBrainStoreOptions = .default) throws {
        try self.init(url: url, options: options, openOptions: options.levelDBOptions)
    }

    private init(url: URL, options: MetaBrainStoreOptions, openOptions: LevelDBStoreOptions) throws {
        if !openOptions.createIfMissing {
            // LevelDB creates the database directory and lock before checking its manifest.
            try Self.requireExistingStore(at: url)
        }
        self.url = url
        self.options = options
        let databasePath = url.resolvingSymlinksInPath().standardizedFileURL.path

        do {
            let openedRecords = try LevelDBStore(
                path: databasePath,
                keyCodec: StringCodec(),
                valueCodec: DataCodec(),
                options: openOptions
            )
            // An existing directory resolves consistently on the first open and later retries.
            canonicalOperationStorePath = url.resolvingSymlinksInPath().standardizedFileURL.path
            // Seed legacy and new stores under LevelDB's exclusive lock, before inspect or apply.
            operationStoreIdentity = Self.loadOperationStoreIdentity(at: databasePath)
            records = MetaBrainStoreDatabase(openedRecords)
        } catch let error as LevelDBError {
            throw Self.storeError(from: error, path: url.path)
        }
    }

    static func loadOperationStoreIdentity(at path: String) -> Result<UUID, MetaBrainStoreError> {
        let identityURL = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("metabrain-identity")
        do {
            let data = try Data(contentsOf: identityURL)
            guard let uuid = UUID(uuidString: String(decoding: data, as: UTF8.self)) else {
                return .failure(.operationFailed(message: "Invalid project operation store identity."))
            }
            return .success(uuid)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            let identity = UUID()
            do {
                try Data(identity.uuidString.utf8).write(to: identityURL, options: .atomic)
                return .success(identity)
            } catch {
                return .failure(.operationFailed(message: "Unable to initialize project operation store identity: \(error)"))
            }
        } catch {
            return .failure(.operationFailed(message: "Unable to read project operation store identity: \(error)"))
        }
    }

    /// Opens a store, writing the agent guide only when creating a new database.
    /// Pass `empty: true` to create a database with no initial documents.
    public static func initialize(at url: URL, empty: Bool = false) async throws -> MetaBrainStore {
        try await initialize(at: url, empty: empty) { store in
            try await store.writeNewDocument(MetaBrainAgentGuide.document, writeOptions: .init(sync: true))
        }
    }

    static func initialize(
        at url: URL,
        empty: Bool,
        seed: (MetaBrainStore) async throws -> Void
    ) async throws -> MetaBrainStore {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if empty {
            return try MetaBrainStore(url: url)
        }

        // LevelDB checks for a database under its lock, including in an existing directory.
        let options = MetaBrainStoreOptions.default
        var openOptions = options.levelDBOptions
        openOptions.errorIfExists = true
        let store: MetaBrainStore
        do {
            store = try MetaBrainStore(url: url, options: options, openOptions: openOptions)
        } catch MetaBrainStoreError.openFailed(_, let message)
            where message.hasSuffix(": exists (error_if_exists is true)") {
            // Require the existing database on the second open to avoid creating an unseeded store.
            openOptions.errorIfExists = false
            openOptions.createIfMissing = false
            return try MetaBrainStore(url: url, options: options, openOptions: openOptions)
        }

        do {
            try await seed(store)
            return store
        } catch {
            await store.close()
            throw error
        }
    }

    public func close() async {
        await records.close()
    }

    private func currentRecords() async throws -> LevelDBStore<StringCodec, DataCodec> {
        try await records.store()
    }

    @discardableResult
    public func putDocument(_ input: DocumentInput) async throws -> StoredDocument {
        try await writeDocument(input).document
    }

    /// Installs the bundled /AGENTS.md once. An existing guide, including a
    /// locally edited one, is returned without changing its content or version.
    public func ensureAgentGuide() async throws -> DocumentWriteResult {
        try await writes.run {
            let guide = MetaBrainAgentGuide.document
            if let existing = try await self.getDocument(.path(guide.path), trackingRead: false) {
                return DocumentWriteResult(document: existing, status: .unchanged)
            }
            let created = try await self.writeNewDocument(guide)
            return DocumentWriteResult(document: created, status: .created)
        }
    }

    /// Writes a full replacement or updates only the body of an existing document.
    /// Version zero allows creation. A matching write at the current version or its immediate
    /// predecessor returns `.unchanged` without creating a version.
    @discardableResult
    public func writeDocument(
        _ input: DocumentInput,
        ifVersion: UInt64? = nil,
        bodyOnly: Bool = false
    ) async throws -> DocumentWriteResult {
        try Self.validateUnreviewedInput(input)
        if bodyOnly, ifVersion == 0 {
            throw MetaBrainStoreError.bodyOnlyCannotCreate
        }

        return try await writes.run {
            guard let id = try await self.documentID(forPath: input.path),
                  let record = try await self.currentDocumentRecord(id: id, operation: "update document") else {
                if let ifVersion, ifVersion != 0 {
                    throw MetaBrainStoreError.documentVersionConflict(input.path, expected: ifVersion, actual: nil)
                }
                if bodyOnly {
                    throw MetaBrainStoreError.documentNotFound(input.path.rawValue)
                }

                let document = try await self.writeNewDocument(input)
                return DocumentWriteResult(document: document, status: .created)
            }

            let current = record.document
            let version = current.currentVersion
            let effectiveInput = bodyOnly ? record.bodyReplacement(input.body) : input

            let unchanged: Bool
            if let ifVersion, ifVersion != version {
                guard version > ifVersion, version - ifVersion == 1, record.matches(effectiveInput) else {
                    throw MetaBrainStoreError.documentVersionConflict(input.path, expected: ifVersion, actual: version)
                }
                unchanged = true
            } else {
                unchanged = record.matches(effectiveInput)
            }
            if unchanged {
                try await self.refreshPathReferenceIndexes(for: current)
                return DocumentWriteResult(document: current, status: .unchanged)
            }

            let document = try await self.writeDocumentUpdate(id: id, existingRecord: record, input: effectiveInput)
            return DocumentWriteResult(document: document, status: .updated)
        }
    }

    /// Inspects the current document identities and versions without changing the store.
    public func inspectOperation(_ operation: ProjectOperation, checkCitations: Bool = false) async throws -> OperationPreview {
        try operation.validate()
        return try await writes.run {
            let current = try await self.operationState(for: operation)
            var preview = try OperationPreview.make(
                operation: operation, storePath: self.canonicalOperationStorePath,
                storeIdentity: try self.operationStoreIdentity.get(), targets: current.targets
            )
            if checkCitations || operation.documents.contains(where: { $0.claims?.isEmpty == false }) {
                let prepared = try await self.prepareProjectOperation(operation, current: current.records)
                try await self.validateOperationClaims(operation, prepared: prepared)
                if checkCitations {
                    let checks = try await self.checkOperationReferences(prepared, project: operation.project)
                    preview = try OperationPreview.make(
                        operation: operation, storePath: preview.storePath, storeIdentity: preview.storeIdentity,
                        targets: current.targets, referenceGuard: checks.fingerprint()
                    )
                    preview.citationChecks = checks.citations
                    preview.referenceChecks = checks.references
                }
            }
            return preview
        }
    }

    /// Applies a reviewed operation once, or returns its original receipt on an identical retry.
    public func applyOperation(_ preview: OperationPreview) async throws -> OperationReceipt {
        try preview.verify()
        guard preview.storePath.utf8.elementsEqual(canonicalOperationStorePath.utf8),
              preview.storeIdentity == (try operationStoreIdentity.get()) else {
            throw ProjectOperationError.conflict("The preview identifies a different store.")
        }

        return try await writes.run {
            let operation = preview.operation
            let receiptKey = MetaBrainKeyspace.operationReceipt(operation.operationID)
            if let receipt = try await self.compressedStoredRecord(forKey: receiptKey, as: OperationReceipt.self) {
                try receipt.requireCurrentSchemaVersion(operation: "replay project operation")
                guard receipt.payload.operationID == operation.operationID, receipt.payload.digest == preview.digest else {
                    throw ProjectOperationError.conflict("The operation ID was already used with a different preview.")
                }
                return receipt.payload
            }

            let current = try await self.operationState(for: operation)
            guard current.targets == preview.targets else {
                throw ProjectOperationError.conflict("A target document changed after inspection. Inspect the operation again.")
            }

            let prepared = try await self.prepareProjectOperation(operation, current: current.records)
            try await self.validateOperationClaims(operation, prepared: prepared)
            if let expected = preview.referenceGuard {
                let checks = try await self.checkOperationReferences(prepared, project: operation.project)
                guard try checks.fingerprint() == expected else {
                    throw ProjectOperationError.conflict("A checked reference changed after inspection. Inspect the operation again.")
                }
                guard !checks.references.contains(where: { $0.blocksApply == true }) else {
                    throw ProjectOperationError.invalid("The proposed operation has invalid references. Inspect it with --check-citations for details.")
                }
            }
            return try await self.commitOperation(preview, prepared: prepared, receiptKey: receiptKey)
        }
    }

    private func operationState(
        for operation: ProjectOperation
    ) async throws -> (targets: [OperationTarget], records: [DocumentPath: MetaBrainDocumentRecord]) {
        var targets: [OperationTarget] = []
        var records: [DocumentPath: MetaBrainDocumentRecord] = [:]
        var plannedIDs: Set<DocumentID> = []
        for input in operation.documents {
            try input.sourceProfile?.validate()
            try await validateSourceCapture(input.sourceCapture)
            let id = try await documentID(forPath: input.path)
            let version: UInt64
            if let id {
                guard let record = try await currentDocumentRecord(id: id, operation: "inspect project operation"),
                      record.document.path == input.path, record.document.id == id else {
                    throw MetaBrainStoreError.operationFailed(message: "Invalid document record at \(input.path.rawValue).")
                }
                records[input.path] = record
                version = record.document.currentVersion
            } else {
                let plannedID = operation.creationID(for: input.path)
                guard plannedIDs.insert(plannedID).inserted,
                      try await rawValue(forKey: MetaBrainKeyspace.document(id: plannedID)) == nil else {
                    throw ProjectOperationError.conflict("A planned creation ID already belongs to a document.")
                }
                version = 0
            }
            targets.append(OperationTarget(path: input.path, documentID: id, version: version))
        }
        return (targets, records)
    }

    private func prepareProjectOperation(
        _ operation: ProjectOperation,
        current: [DocumentPath: MetaBrainDocumentRecord]
    ) async throws -> PreparedProjectOperation {
        var prepared: [PreparedDocumentWrite] = []
        var unchanged: [StoredDocument] = []
        var results: [OperationResult] = []
        for input in operation.documents {
            let document: StoredDocument
            let status: DocumentWriteStatus
            if let existing = current[input.path] {
                if existing.matches(input, claimProject: operation.project) {
                    document = existing.document
                    status = .unchanged
                    unchanged.append(document)
                } else {
                    let write = try await prepareDocumentUpdate(
                        id: existing.document.id, existingRecord: existing, input: input, claimProject: operation.project
                    )
                    prepared.append(write)
                    document = write.record.document
                    status = .updated
                }
            } else {
                let id = operation.creationID(for: input.path)
                let write = Self.prepareNewDocument(input, id: id, claimProject: operation.project)
                prepared.append(write)
                document = write.record.document
                status = .created
            }
            results.append(OperationResult(
                path: document.path, documentID: document.id, version: document.currentVersion, status: status
            ))
        }

        return PreparedProjectOperation(writes: prepared, unchanged: unchanged, results: results)
    }

    private static func validateUnreviewedInput(_ input: DocumentInput) throws {
        guard input.claims == nil, input.replaceInheritedFields != true else {
            throw ProjectOperationError.invalid("Write claims through a reviewed project operation.")
        }
        try input.sourceProfile?.validate()
    }

    private func validateOperationClaims(
        _ operation: ProjectOperation,
        prepared: PreparedProjectOperation
    ) async throws {
        guard operation.documents.contains(where: { $0.claims?.isEmpty == false }) else { return }

        let projected = Dictionary(uniqueKeysWithValues: prepared.writes.map { write in
            (write.record.document.id, write.record.document)
        })
        let pruned = Set(prepared.writes.flatMap(\.prunedVersions).map {
            MetaBrainKeyspace.version(id: $0.documentID, sequence: $0.sequence)
        })
        let asOf = Date()
        for input in operation.documents {
            var ids: Set<UUID> = []
            for claim in input.claims ?? [] {
                guard ids.insert(claim.id).inserted else {
                    throw ProjectOperationError.invalid("Duplicate claim ID \(claim.id) in \(input.path).")
                }
                let issues = try await ClaimAssessment.evaluate(claim, asOf: asOf, project: operation.project) { reference in
                    try await self.claimEvidence(
                        reference, projected: projected, pruned: pruned
                    )
                }
                if let issue = issues.first(where: \.isWriteError) {
                    throw ProjectOperationError.invalid("Claim \(claim.id) in \(input.path): \(issue.message)")
                }
            }
        }
    }

    private func claimEvidence(
        _ reference: EvidenceReference,
        projected: [DocumentID: StoredDocument] = [:],
        pruned: Set<String> = []
    ) async throws -> (retained: StoredDocument?, current: StoredDocument?) {
        let id = reference.documentID
        let current: StoredDocument?
        if let staged = projected[id] {
            current = staged
        } else {
            current = try await documentRecord(id: id)?.document
        }

        let retained: StoredDocument?
        if let staged = projected[id], staged.currentVersion == reference.version {
            retained = staged
        } else if pruned.contains(MetaBrainKeyspace.version(id: id, sequence: reference.version)) {
            retained = nil
        } else {
            retained = try await retainedDocument(.documentID(id), version: reference.version)
        }

        return (retained, current)
    }

    private func commitOperation(
        _ preview: OperationPreview,
        prepared: PreparedProjectOperation,
        receiptKey: String
    ) async throws -> OperationReceipt {
        let receipt = OperationReceipt(operationID: preview.operation.operationID, digest: preview.digest, results: prepared.results,
                                       project: preview.operation.project, committedAt: Date(), undoes: preview.operation.undoes)
        var edit = MetaBrainRecordEdit()
        let stagedIDs = Dictionary(uniqueKeysWithValues: prepared.results.map { ($0.path, $0.documentID) })
        for write in prepared.writes {
            edit.merge(try await documentRecordEdit(for: write, stagedIDs: stagedIDs))
        }
        for document in prepared.unchanged {
            edit.merge(try await pathReferenceEdit(for: document, stagedIDs: stagedIDs))
        }

        if !prepared.writes.isEmpty {
            edit.merge(try await operationCitationEdit(for: prepared.writes))
            edit.merge(try await operationTreeEdit(for: prepared.writes.map { $0.record.document }))
            try await ensureSearchFieldIndex()
            let newDocumentCount = prepared.writes.filter { $0.previousRecord == nil }.count
            if newDocumentCount > 0 {
                edit.put(
                    try await updatedSearchDocumentCount(by: newDocumentCount), for: MetaBrainKeyspace.searchDocumentCount
                )
            }
        }

        if let original = receipt.undoes {
            _ = try await scopedReceipt(original, project: preview.operation.project)
            let key = "op/undo/" + original.uuidString.lowercased()
            guard try await rawValue(forKey: key) == nil else {
                throw ProjectOperationError.conflict("This operation already has a committed undo.")
            }
            edit.put(Data(receipt.operationID.uuidString.utf8), for: key)
        }
        edit.put(try compressedData(receipt), for: receiptKey)
        try Task.checkCancellation()
        try await commit(edit, writeOptions: .init(sync: true))
        return receipt
    }

    @discardableResult
    public func updateDocument(
        _ reference: DocumentReference,
        with input: DocumentInput
    ) async throws -> StoredDocument {
        try Self.validateUnreviewedInput(input)
        return try await writes.run {
            guard let id = try await self.documentID(for: reference) else {
                return try await self.writeNewDocument(input)
            }

            return try await self.writeDocumentUpdate(id: id, input: input)
        }
    }

    @discardableResult
    public func moveDocument(
        _ reference: DocumentReference,
        to destinationPath: DocumentPath
    ) async throws -> DocumentMoveResult {
        try await writes.run {
            guard let id = try await self.documentID(for: reference),
                  let existingRecord = try await self.documentRecord(id: id) else {
                throw MetaBrainStoreError.documentNotFound(Self.referenceDescription(reference))
            }

            let existing = existingRecord.document
            guard existing.path != destinationPath else {
                return DocumentMoveResult(
                    document: existing,
                    sourcePath: existing.path,
                    destinationPath: destinationPath,
                    moved: false
                )
            }

            let moved = try await self.writeDocumentUpdate(
                id: id,
                input: DocumentInput(
                    path: destinationPath,
                    title: existing.title,
                    body: existing.body,
                    tags: existing.tags,
                    metadata: existing.metadata,
                    references: existing.references
                )
            )

            return DocumentMoveResult(
                document: moved,
                sourcePath: existing.path,
                destinationPath: destinationPath,
                moved: true
            )
        }
    }

    public func getDocument(
        _ reference: DocumentReference,
        trackingRead: Bool = true
    ) async throws -> StoredDocument? {
        let entry = try await getDocumentEntry(reference, trackingRead: trackingRead)
        return entry?.document
    }

    /// Reads a retained revision without incrementing the document's read count.
    /// A path resolves through the current index. Use the document ID to read revisions after a move.
    /// The result uses the revision path, content, version, and update date. It preserves the original creation date.
    /// An unavailable revision returns nil. A version of zero throws `MetaBrainStoreError.invalidDocumentVersion`.
    public func getDocument(
        _ reference: DocumentReference,
        version: UInt64
    ) async throws -> StoredDocument? {
        try await writes.run {
            try await self.retainedDocument(reference, version: version)
        }
    }

    private func retainedDocument(
        _ reference: DocumentReference,
        version: UInt64
    ) async throws -> StoredDocument? {
        guard version > 0 else { throw MetaBrainStoreError.invalidDocumentVersion(version) }
        guard let id = try await documentID(for: reference),
              let revision = try await compressedRecord(
                  forKey: MetaBrainKeyspace.version(id: id, sequence: version),
                  as: DocumentVersion.self
              ),
              let current = try await documentRecord(id: id) else {
            return nil
        }

        let snapshot = revision.snapshot
        return StoredDocument(
            id: id,
            path: snapshot.path,
            title: snapshot.title,
            body: snapshot.body,
            tags: snapshot.tags,
            metadata: snapshot.metadata,
            references: snapshot.references,
            currentVersion: revision.sequence,
            createdAt: current.document.createdAt,
            updatedAt: revision.createdAt,
            markdown: snapshot.markdown,
            sourceCapture: snapshot.sourceCapture,
            claims: snapshot.claims,
            sourceProfile: snapshot.sourceProfile
        )
    }

    public func getDocumentEntry(
        _ reference: DocumentReference,
        trackingRead: Bool = true
    ) async throws -> StoredDocumentEntry? {
        guard trackingRead else {
            guard let id = try await documentID(for: reference),
                  let record = try await documentRecord(id: id) else {
                return nil
            }

            return StoredDocumentEntry(
                document: record.document,
                entryMetadata: try await entryMetadataRecord(for: record.document)
            )
        }

        return try await writes.run {
            guard let id = try await self.documentID(for: reference),
                  let storedRecord = try await self.documentStoredRecord(id: id) else {
                return nil as StoredDocumentEntry?
            }

            let record = storedRecord.payload
            let metadata: DocumentEntryMetadata
            if storedRecord.schemaVersion.isCurrent {
                metadata = try await self.writeEntryMetadata(
                    for: record.document,
                    readDelta: 1
                )
            } else {
                metadata = try await self.entryMetadataRecord(for: record.document)
            }

            return StoredDocumentEntry(
                document: record.document,
                entryMetadata: metadata
            )
        }
    }

    public func entryMetadata(for reference: DocumentReference) async throws -> DocumentEntryMetadata? {
        guard let id = try await documentID(for: reference),
              let record = try await documentRecord(id: id) else {
            return nil
        }

        return try await entryMetadataRecord(for: record.document)
    }

    public func listVersions(of reference: DocumentReference) async throws -> [DocumentVersion] {
        guard let id = try await documentID(for: reference) else {
            return []
        }

        return try await versionRecords(for: id)
    }

    public func dump(_ query: DocumentDumpQuery) async throws -> [DocumentDumpEntry] {
        let documents = try await dumpDocuments(under: query.path)

        switch query.versionSelection {
        case .current:
            return documents.map(Self.dumpEntry(for:))
        case .allRetained:
            var entries: [DocumentDumpEntry] = []
            for document in documents {
                let versions = try await versionRecords(for: document.id)
                entries += versions.map { version in
                    Self.dumpEntry(
                        documentID: document.id,
                        currentVersion: document.currentVersion,
                        version: version
                    )
                }
            }
            return entries
        }
    }

    public func checkDocumentPatch(_ request: DocumentPatchRequest) async throws {
        _ = try await patchedDocumentInput(for: request)
    }

    @discardableResult
    public func patchDocument(_ request: DocumentPatchRequest) async throws -> StoredDocument {
        try await writes.run {
            let patched = try await self.patchedDocumentInput(for: request)
            return try await self.writeDocumentUpdate(
                id: patched.id,
                input: patched.input,
                accessMutation: .patch
            )
        }
    }

    public func listDirectory(
        path: DocumentPath = try! DocumentPath("/"),
        recursive: Bool = false,
        directoriesOnly: Bool = false
    ) async throws -> [DocumentTreeEntry] {
        try await ensureTreeIndex()
        guard recursive else {
            let children = try await childTreeEntries(of: path)
            var entries: [DocumentTreeEntry] = []
            for child in children {
                if !directoriesOnly {
                    entries.append(child)
                } else if child.hasChildren {
                    entries.append(child)
                }
            }
            return entries
        }

        return try await flattenedTreeEntries(
            under: path,
            directoriesOnly: directoriesOnly,
            maxDepth: nil,
            currentDepth: 0
        )
    }

    public func tree(_ query: TreeQuery = TreeQuery()) async throws -> [DocumentTreeEntry] {
        if let maxDepth = query.maxDepth, maxDepth <= 0 {
            return []
        }

        try await ensureTreeIndex()
        return try await flattenedTreeEntries(
            under: query.path,
            directoriesOnly: query.directoriesOnly,
            maxDepth: query.maxDepth,
            currentDepth: 0
        )
    }

    public func search(_ query: SearchQuery) async throws -> [SearchResult] {
        let queryTerms = Set(Self.tokenize(query.text)).sorted()
        guard !queryTerms.isEmpty, query.limit > 0 else {
            return []
        }

        var topCandidates = MetaBrainSearchTopCandidates(limit: query.limit)
        try await forEachRankedSearchDocument(query, terms: queryTerms) { document, chunks, passages, _ in
            for passage in passages {
                let chunk = passage.chunk
                topCandidates.insert(MetaBrainRankedSearchCandidate(
                    documentID: document.id,
                    path: document.path,
                    title: document.title,
                    chunkOrdinal: chunk.ordinal,
                    snippet: chunk.text.isEmpty ? document.title ?? document.path.rawValue : chunk.text,
                    context: Self.contextChunks(around: chunk.ordinal, in: chunks),
                    score: passage.score
                ))
            }
        }
        return try await searchResults(from: topCandidates.sortedCandidates(), query: query)
    }

    /// Returns current document citations and compact body passages within a JSON UTF-8 byte budget.
    /// The budget includes a trailing newline and the query limit counts distinct documents.
    public func recall(_ query: SearchQuery, maxBytes: Int = RecallResult.defaultMaxBytes) async throws -> [RecallResult] {
        guard maxBytes >= RecallResult.minimumMaxBytes else {
            throw RecallError.invalidByteBudget(maxBytes)
        }
        guard query.limit > 0 else {
            throw RecallError.invalidDocumentLimit(query.limit)
        }
        let terms = Set(Self.tokenize(query.text)).sorted()
        guard !terms.isEmpty, maxBytes > RecallResult.minimumMaxBytes else {
            return []
        }

        let candidates = try await writes.run {
            var candidates: [MetaBrainRecallCandidate] = []
            try await self.forEachRankedSearchDocument(query, terms: terms) { document, _, passages, weights in
                if let candidate = try MetaBrainRecallCandidate(
                    document: document,
                    passages: passages,
                    weights: weights,
                    maxBytes: maxBytes
                ) {
                    candidates.append(candidate)
                }
            }
            return candidates
        }
        return try MetaBrainRecallCandidate.select(candidates, limit: query.limit, maxBytes: maxBytes)
    }

    /// Returns versioned references and optional verbatim excerpts under a serialized output budget.
    /// The budget includes the final line feed. The query limit counts distinct documents.
    /// A refs query with only filters returns one whole-body reference for each matching document.
    public func searchEvidence(
        _ query: SearchQuery,
        view: EvidenceSearchView,
        maxTokens: Int = EvidenceOutput.defaultMaxTokens
    ) async throws -> EvidenceOutput {
        guard maxTokens >= EvidenceOutput.minimumMaxTokens else { throw EvidenceError.invalidTokenBudget(maxTokens) }
        guard query.limit > 0 else { throw EvidenceError.invalidDocumentLimit(query.limit) }

        let terms = Set(Self.tokenize(query.text)).sorted()
        let candidates: [EvidenceSearchCandidate]
        if query.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard query.pathPrefix != nil || !query.tags.isEmpty || !query.metadata.isEmpty else {
                throw EvidenceError.missingTextOrFilters
            }
            guard view == .refs else { throw EvidenceError.filterOnlyRequiresRefs }
            candidates = try await writes.run { try await self.filterOnlyEvidenceCandidates(for: query) }
        } else if terms.isEmpty {
            candidates = []
        } else {
            candidates = try await writes.run {
                var candidates: [EvidenceSearchCandidate] = []
                try await self.forEachRankedSearchDocument(query, terms: terms) { document, _, passages, weights in
                    candidates.append(EvidenceSearchCandidate(document: document, passages: passages, weights: weights, view: view))
                }
                return candidates
            }
        }
        return try EvidenceSearchCandidate.select(candidates, limit: query.limit, maxTokens: maxTokens)
    }

    private func filterOnlyEvidenceCandidates(for query: SearchQuery) async throws -> [EvidenceSearchCandidate] {
        let indexed = try await filteredDocumentIDs(for: query)
        var ids = indexed ?? []
        if indexed == nil, let path = query.pathPrefix {
            let descendants = try await listDirectory(path: path, recursive: true)
            ids = Set(descendants.compactMap(\.documentID))
            if let id = try await documentID(forPath: path) { ids.insert(id) }
        }

        var candidates: [EvidenceSearchCandidate] = []
        for id in ids {
            guard let document = try await documentRecord(id: id)?.document,
                  Self.path(document.path, matchesPrefix: query.pathPrefix) else { continue }
            let ref = EvidenceReference(document: document, location: .range(0..<document.body.count))
            candidates.append(EvidenceSearchCandidate(document: document, reference: ref))
        }
        return candidates
    }

    private func forEachRankedSearchDocument(
        _ query: SearchQuery,
        terms queryTerms: [String],
        visit: (StoredDocument, [UInt32: MetaBrainChunkRecord], [MetaBrainRankedPassage], [String: Double]) throws -> Void
    ) async throws {
        let allowedIDs = try await filteredDocumentIDs(for: query)
        if allowedIDs?.isEmpty == true {
            return
        }

        let corpusSize = try await searchCorpusDocumentCount()
        var weights: [String: Double] = [:]
        var bodyOrdinalsByDocument: [DocumentID: Set<UInt32>] = [:]

        for term in queryTerms {
            var documentIDs = try await searchFieldDocumentIDs(matching: term)
            for id in documentIDs where allowedIDs?.contains(id) != false {
                bodyOrdinalsByDocument[id] = bodyOrdinalsByDocument[id] ?? []
            }

            for posting in try await termPostings(for: term) {
                documentIDs.insert(posting.documentID)
                if allowedIDs?.contains(posting.documentID) != false {
                    bodyOrdinalsByDocument[posting.documentID, default: []].insert(posting.chunkOrdinal)
                }
            }

            weights[term] = MetaBrainSearchRanking.inverseDocumentFrequency(
                corpusSize: corpusSize,
                documentFrequency: documentIDs.count
            )
        }

        let ranking = MetaBrainSearchRanking(weights: weights)
        for (id, bodyOrdinals) in bodyOrdinalsByDocument {
            guard let document = try await documentRecord(id: id)?.document,
                  Self.path(document.path, matchesPrefix: query.pathPrefix) else {
                continue
            }
            let chunks = try await searchChunks(for: document, includeBodyMatches: !bodyOrdinals.isEmpty)
            let fields = ranking.fieldFrequencies(title: document.title, path: document.path)
            var matchingPassages: [(chunk: MetaBrainChunkRecord, frequencies: [String: Int])] = []
            var documentFrequencies: [String: Int] = [:]
            for ordinal in bodyOrdinals {
                guard let chunk = chunks[ordinal] else {
                    continue
                }

                let frequencies = ranking.termFrequencies(in: chunk.text)
                if !frequencies.isEmpty {
                    matchingPassages.append((chunk, frequencies))
                    for (term, count) in frequencies {
                        documentFrequencies[term] = max(documentFrequencies[term, default: 0], count)
                    }
                }
            }

            if matchingPassages.isEmpty, !fields.isEmpty, let firstChunk = chunks[0] {
                matchingPassages.append((firstChunk, [:]))
            }

            guard !matchingPassages.isEmpty else {
                continue
            }
            let documentScore = ranking.score(fields: fields, body: documentFrequencies)
            let passages = matchingPassages.map { chunk, frequencies in
                let passageScore = ranking.score(fields: fields, body: frequencies)
                return MetaBrainRankedPassage(
                    chunk: chunk,
                    hasBodyMatch: !frequencies.isEmpty,
                    score: documentScore + 0.1 * passageScore
                )
            }
            try visit(document, chunks, passages, weights)
        }
    }

    private func searchChunks(
        for document: StoredDocument,
        includeBodyMatches: Bool
    ) async throws -> [UInt32: MetaBrainChunkRecord] {
        let records: [MetaBrainChunkRecord]
        if includeBodyMatches {
            records = try await currentChunkRecords(for: document.id)
        } else {
            var firstChunks: [MetaBrainChunkRecord] = []
            for ordinal: UInt32 in [0, 1] {
                if let chunk = try await compressedRecord(
                    forKey: MetaBrainKeyspace.currentChunk(id: document.id, ordinal: ordinal),
                    as: MetaBrainChunkRecord.self
                ) {
                    firstChunks.append(chunk)
                }
            }
            records = firstChunks
        }
        return Dictionary(uniqueKeysWithValues: records
            .filter { $0.versionSequence == document.currentVersion }
            .map { ($0.ordinal, $0) })
    }

    @discardableResult
    public func prune(_ request: PruneRequest) async throws -> PruneResult {
        try await writes.run {
            guard let id = try await self.documentID(for: request.reference) else {
                return PruneResult(prunedVersionCount: 0, retainedVersionCount: 0)
            }

            if let record = try await self.documentStoredRecord(id: id) {
                try record.requireCurrentSchemaVersion(operation: "prune versions")
            }

            return try await self.pruneVersions(id: id, policy: request.policy)
        }
    }

    @discardableResult
    public func deleteDocument(_ reference: DocumentReference) async throws -> Bool {
        try await writes.run {
            guard let id = try await self.documentID(for: reference),
                  let storedRecord = try await self.documentStoredRecord(id: id) else {
                return false
            }

            try storedRecord.requireCurrentSchemaVersion(operation: "delete document")
            let record = storedRecord.payload
            try await self.deleteDocumentRecord(record)
            return true
        }
    }

    @discardableResult
    public func removeVersion(documentID: DocumentID, sequence: UInt64) async throws -> Bool {
        try await removeVersion(.documentID(documentID), sequence: sequence)
    }

    /// Resolves the reference and removes a retained revision in one serialized operation.
    /// Returns false for a missing document or revision. Removing the current revision throws.
    @discardableResult
    public func removeVersion(_ reference: DocumentReference, sequence: UInt64) async throws -> Bool {
        try await writes.run {
            guard let documentID = try await self.documentID(for: reference),
                  let record = try await self.currentDocumentRecord(id: documentID, operation: "remove version") else {
                return false
            }

            guard record.document.currentVersion != sequence else {
                throw MetaBrainStoreError.currentVersionCannotBeRemoved(documentID, sequence: sequence)
            }

            let versionKey = MetaBrainKeyspace.version(id: documentID, sequence: sequence)
            guard let versionRecord = try await self.compressedStoredRecord(
                forKey: versionKey,
                as: DocumentVersion.self
            ) else {
                return false
            }

            try versionRecord.requireCurrentSchemaVersion(operation: "remove version")
            try await self.deleteRawValue(forKey: versionKey)
            return true
        }
    }

    func putCompressedRecord<Value: Codable & Sendable>(
        _ value: Value,
        forKey key: String
    ) async throws {
        let encoded = try codec(for: Value.self).encode(
            MetaBrainRecordEnvelope(payload: value)
        )
        try await writeRawValue(encoded, forKey: key)
    }

    func compressedRecord<Value: Codable & Sendable>(
        forKey key: String,
        as type: Value.Type = Value.self
    ) async throws -> Value? {
        try await compressedStoredRecord(forKey: key, as: type)?.payload
    }

    private func compressedStoredRecord<Value: Codable & Sendable>(
        forKey key: String,
        as type: Value.Type = Value.self
    ) async throws -> MetaBrainStoredRecord<Value>? {
        guard let data = try await rawValue(forKey: key) else {
            return nil
        }

        return try decodeCompressedRecord(data, as: type)
    }

    func writeRawValue(_ value: Data, forKey key: String) async throws {
        try await Self.mapLevelDBErrors(path: url.path) {
            let records = try await currentRecords()
            try await records.put(value, forKey: key)
        }
        if key.hasPrefix(MetaBrainKeyspace.sourceBlobPrefix) {
            await sourceManifests.invalidate(key: key)
        }
    }

    func deleteRawValue(forKey key: String) async throws {
        try await Self.mapLevelDBErrors(path: url.path) {
            let records = try await currentRecords()
            try await records.write { batch in
                try batch.deleteValue(forKey: key)
            }
        }
        if key.hasPrefix(MetaBrainKeyspace.sourceBlobPrefix) {
            await sourceManifests.invalidate(key: key)
        }
    }

    func rawValue(forKey key: String) async throws -> Data? {
        try await Self.mapLevelDBErrors(path: url.path) {
            let records = try await currentRecords()
            return try await records.value(forKey: key)
        }
    }

    func currentChunks(for id: DocumentID) async throws -> [MetaBrainChunkRecord] {
        try await currentChunkRecords(for: id)
    }

    func documentIDs(matchingTerm term: String) async throws -> [DocumentID] {
        try await documentIDs(forIndexPrefix: MetaBrainKeyspace.termPrefix(Self.normalizedTerm(term)))
    }

    func searchCorpusDocumentCount() async throws -> Int {
        try await ensureSearchFieldIndex()
        return try await indexedSearchDocumentCount()
    }

    func searchFieldDocumentIDs(matching term: String) async throws -> Set<DocumentID> {
        try await ensureSearchFieldIndex()
        let prefix = MetaBrainKeyspace.searchFieldTermPrefix(Self.normalizedTerm(term))
        let keys = try await scanKeys(withPrefix: prefix)
        return try Set(keys.map { key in
            try DocumentID(rawValue: String(key.dropFirst(prefix.count)))
        })
    }

    func documentIDs(tagged tag: String) async throws -> [DocumentID] {
        try await documentIDs(forIndexPrefix: MetaBrainKeyspace.tagPrefix(tag))
    }

    func documentIDs(metadataKey key: String, value: String) async throws -> [DocumentID] {
        try await documentIDs(forIndexPrefix: MetaBrainKeyspace.metadataPrefix(key: key, value: value))
    }

    func outboundReferences(from sourceID: DocumentID) async throws -> [DocumentID] {
        try await ensureCitationIndex()
        let native = try await nativeOutboundReferences(from: sourceID)
        let citations = try await outgoingCitationRecords(from: sourceID)
        return Set(native + citations.compactMap { $0.status == .resolved ? $0.targetID : nil }).sorted()
    }

    private func nativeOutboundReferences(from sourceID: DocumentID) async throws -> [DocumentID] {
        let prefix = MetaBrainKeyspace.outboundReferencePrefix(sourceID: sourceID)
        return try await scanKeys(withPrefix: prefix)
            .compactMap { key in
                try DocumentID(rawValue: String(key.dropFirst(prefix.count)))
            }
            .sorted()
    }

    func inboundReferences(to targetID: DocumentID) async throws -> [DocumentID] {
        try await ensureCitationIndex()
        let prefix = MetaBrainKeyspace.inboundReferencePrefix(targetID: targetID)
        let native = try await scanKeys(withPrefix: prefix).map { key in
            try DocumentID(rawValue: String(key.dropFirst(prefix.count)))
        }
        let citationPrefix = MetaBrainKeyspace.citationInPrefix(targetID)
        let citationSources = try await scanKeys(withPrefix: citationPrefix).map { key in
            try Self.citationOccurrenceKey(key, prefix: citationPrefix).source
        }
        return Set(native + citationSources).sorted()
    }

    private func dumpDocuments(under path: DocumentPath) async throws -> [StoredDocument] {
        var documentIDs: Set<DocumentID> = []
        var documents: [StoredDocument] = []

        if let id = try await documentID(forPath: path),
           let record = try await documentRecord(id: id) {
            documents.append(record.document)
            documentIDs.insert(record.document.id)
        }

        for entry in try await listDirectory(path: path, recursive: true) {
            if let id = entry.documentID,
               !documentIDs.contains(id),
               let record = try await documentRecord(id: id) {
                documents.append(record.document)
                documentIDs.insert(id)
            }
        }

        return documents.sorted { $0.path < $1.path }
    }

    private static func dumpEntry(for document: StoredDocument) -> DocumentDumpEntry {
        DocumentDumpEntry(
            documentID: document.id,
            path: document.path,
            title: document.title,
            body: document.body,
            version: document.currentVersion,
            versionCreatedAt: document.updatedAt,
            isCurrent: true,
            tags: document.tags,
            metadata: document.metadata,
            references: document.references.map(DocumentDumpReference.init),
            markdown: document.markdown
        )
    }

    private static func dumpEntry(
        documentID: DocumentID,
        currentVersion: UInt64,
        version: DocumentVersion
    ) -> DocumentDumpEntry {
        DocumentDumpEntry(
            documentID: documentID,
            path: version.snapshot.path,
            title: version.snapshot.title,
            body: version.snapshot.body,
            version: version.sequence,
            versionCreatedAt: version.createdAt,
            isCurrent: version.sequence == currentVersion,
            tags: version.snapshot.tags,
            metadata: version.snapshot.metadata,
            references: version.snapshot.references.map(DocumentDumpReference.init),
            markdown: version.snapshot.markdown
        )
    }

    @discardableResult
    private func writeNewDocument(
        _ input: DocumentInput,
        writeOptions: Database.WriteOptions = .default
    ) async throws -> StoredDocument {
        try await validateSourceCapture(input.sourceCapture)
        let write = Self.prepareNewDocument(input)
        try await writeDocumentBatch(write, writeOptions: writeOptions)
        return write.record.document
    }

    private static func prepareNewDocument(
        _ input: DocumentInput,
        id: DocumentID = DocumentID.generate(),
        claimProject: DocumentPath? = nil
    ) -> PreparedDocumentWrite {
        let now = Date()
        let document = StoredDocument(
            id: id,
            path: input.path,
            title: input.title,
            body: input.body,
            tags: input.tags,
            metadata: input.metadata,
            references: input.references,
            currentVersion: 1,
            createdAt: now,
            updatedAt: now,
            markdown: input.markdown,
            sourceCapture: input.sourceCapture,
            claims: input.claims,
            sourceProfile: input.sourceProfile
        )
        let record = MetaBrainDocumentRecord(
            document: document,
            retention: input.retention ?? .keepAll,
            claimProject: input.claims?.isEmpty == false ? claimProject : nil
        )
        var version = DocumentVersion(
            documentID: id,
            sequence: document.currentVersion,
            snapshot: input,
            createdAt: now
        )
        version.claimProject = record.claimProject

        return PreparedDocumentWrite(
            record: record,
            version: version,
            entryMetadata: Self.defaultEntryMetadata(
                for: document,
                access: DocumentAccessCounts(fullWriteCount: 1)
            ),
            previousRecord: nil,
            removedPath: nil,
            prunedVersions: []
        )
    }

    private func writeDocumentUpdate(
        id: DocumentID,
        input: DocumentInput,
        accessMutation: EntryAccessMutation = .fullWrite
    ) async throws -> StoredDocument {
        guard let existingRecord = try await currentDocumentRecord(
            id: id,
            operation: "update document"
        ) else {
            return try await writeNewDocument(input)
        }

        return try await writeDocumentUpdate(
            id: id,
            existingRecord: existingRecord,
            input: input,
            accessMutation: accessMutation
        )
    }

    private func writeDocumentUpdate(
        id: DocumentID,
        existingRecord: MetaBrainDocumentRecord,
        input: DocumentInput,
        accessMutation: EntryAccessMutation = .fullWrite
    ) async throws -> StoredDocument {
        try await validateSourceCapture(input.sourceCapture)
        let write = try await prepareDocumentUpdate(
            id: id, existingRecord: existingRecord, input: input, accessMutation: accessMutation
        )
        try await writeDocumentBatch(write)
        return write.record.document
    }

    private func prepareDocumentUpdate(
        id: DocumentID,
        existingRecord: MetaBrainDocumentRecord,
        input: DocumentInput,
        accessMutation: EntryAccessMutation = .fullWrite,
        claimProject: DocumentPath? = nil
    ) async throws -> PreparedDocumentWrite {
        if let existingPathID = try await documentID(forPath: input.path),
           existingPathID != id {
            throw MetaBrainStoreError.pathAlreadyExists(input.path, existingID: existingPathID)
        }

        let existing = existingRecord.document
        let (nextVersion, overflow) = existing.currentVersion.addingReportingOverflow(1)
        guard !overflow else {
            throw MetaBrainStoreError.documentVersionExhausted(existing.path)
        }

        let updatedClaimProject = existingRecord.claimProject(after: input, in: claimProject)
        var input = input
        input = existingRecord.resolvingInheritedFields(input)
        input.replaceInheritedFields = nil
        if existing.path.hasMarkdownExtension, !input.path.hasMarkdownExtension, input.markdown == nil {
            input.markdown = true
        }
        let now = Date()
        let document = StoredDocument(
            id: id,
            path: input.path,
            title: input.title,
            body: input.body,
            tags: input.tags,
            metadata: input.metadata,
            references: input.references,
            currentVersion: nextVersion,
            createdAt: existing.createdAt,
            updatedAt: now,
            markdown: input.markdown,
            sourceCapture: input.sourceCapture,
            claims: input.claims,
            sourceProfile: input.sourceProfile
        )
        let record = MetaBrainDocumentRecord(
            document: document,
            retention: input.retention ?? existingRecord.retention,
            claimProject: updatedClaimProject
        )
        var version = DocumentVersion(
            documentID: id,
            sequence: document.currentVersion,
            snapshot: input,
            createdAt: now
        )
        version.claimProject = record.claimProject
        let removedPath: DocumentPath?
        if existing.path == input.path {
            removedPath = nil
        } else {
            removedPath = existing.path
        }
        let prunedVersions = try await prunedVersionRecords(
            id: id,
            appending: version,
            policy: record.retention
        )
        let entryMetadata = try await updatedEntryMetadata(
            for: document,
            accessMutation: accessMutation
        )

        return PreparedDocumentWrite(
            record: record,
            version: version,
            entryMetadata: entryMetadata,
            previousRecord: existingRecord,
            removedPath: removedPath,
            prunedVersions: prunedVersions
        )
    }

    private func patchedDocumentInput(
        for request: DocumentPatchRequest
    ) async throws -> (id: DocumentID, input: DocumentInput) {
        guard let id = try await documentID(for: request.reference),
              let record = try await documentRecord(id: id) else {
            throw MetaBrainPatchError.documentNotFound
        }

        let document = record.document
        let patchedBody = try UnifiedTextPatch(request.unifiedDiff).applying(to: document.body)
        let input = DocumentInput(
            path: document.path,
            title: document.title,
            body: patchedBody,
            tags: document.tags,
            metadata: document.metadata,
            references: document.references,
            retention: request.retention
        )

        return (id: id, input: input)
    }

    private func writeDocumentBatch(
        _ write: PreparedDocumentWrite,
        writeOptions: Database.WriteOptions = .default
    ) async throws {
        let document = write.record.document
        var edit = try await documentRecordEdit(for: write)
        edit.merge(try await citationEdit(replacing: write.previousRecord?.document, with: document))
        let tree = try await incrementalTreeUpdate(replacing: document, removedPath: write.removedPath)
        for key in tree.removedKeys { edit.remove(key) }
        for row in tree.records { edit.put(row.value, for: row.key) }
        try await ensureSearchFieldIndex()
        if write.previousRecord == nil {
            edit.put(try await updatedSearchDocumentCount(by: 1), for: MetaBrainKeyspace.searchDocumentCount)
        }
        try await commit(edit, writeOptions: writeOptions)
    }

    private func documentRecordEdit(
        for write: PreparedDocumentWrite,
        stagedIDs: [DocumentPath: DocumentID] = [:]
    ) async throws -> MetaBrainRecordEdit {
        let document = write.record.document
        let id = document.id
        let staleChunks = try await currentChunkRecordEntries(for: id)
        try staleChunks.requireCurrentSchemaVersions(operation: "update document chunks")
        let staleTerms = try await staleIndexKeys(
            for: write.previousRecord?.document, staleChunks: staleChunks.map(\.payload)
        )
        let staleReferences = try await staleReferenceKeys(sourceID: id)
        var edit = MetaBrainRecordEdit()
        try updateGraphIndex(from: write.previousRecord?.document, to: document, in: &edit)
        for key in staleChunks.map(\.key) + staleTerms + staleReferences { edit.remove(key) }

        edit.put(try compressedData(write.record), for: MetaBrainKeyspace.document(id: id))
        edit.put(try compressedData(write.version), for: MetaBrainKeyspace.version(id: id, sequence: write.version.sequence))
        edit.put(try compressedData(write.entryMetadata), for: MetaBrainKeyspace.documentMetadata(id: id))
        edit.put(Data(id.rawValue.utf8), for: MetaBrainKeyspace.documentPath(document.path))

        let chunks = Self.chunkRecords(for: document)
        for chunk in chunks {
            let key = MetaBrainKeyspace.currentChunk(id: id, ordinal: chunk.ordinal)
            edit.put(try compressedData(chunk), for: key)
        }
        for key in try await currentIndexKeys(for: document, chunks: chunks, stagedIDs: stagedIDs) {
            edit.put(for: key)
        }

        let previousFields = write.previousRecord.map { Self.searchFieldKeys(for: $0.document) } ?? []
        let fields = Self.searchFieldKeys(for: document)
        for key in previousFields.subtracting(fields) { edit.remove(key) }
        for key in fields.subtracting(previousFields) { edit.put(for: key) }

        if let removedPath = write.removedPath { edit.remove(MetaBrainKeyspace.documentPath(removedPath)) }
        for version in write.prunedVersions {
            edit.remove(MetaBrainKeyspace.version(id: version.documentID, sequence: version.sequence))
        }
        return edit
    }

    private func commit(
        _ edit: MetaBrainRecordEdit,
        writeOptions: Database.WriteOptions = .default
    ) async throws {
        try await Self.mapLevelDBErrors(path: url.path) {
            let records = try await currentRecords()
            try await records.write(writeOptions: writeOptions) { batch in
                for key in edit.removals { try batch.deleteValue(forKey: key) }
                for (key, value) in edit.puts { try batch.put(value, forKey: key) }
            }
        }
    }

    private func deleteDocumentRecord(_ record: MetaBrainDocumentRecord) async throws {
        let document = record.document
        let staleChunkRecords = try await currentChunkRecordEntries(for: document.id)
        try staleChunkRecords.requireCurrentSchemaVersions(operation: "delete document chunks")
        let staleChunkKeys = staleChunkRecords.map(\.key)
        let staleIndexKeys = try await staleIndexKeys(
            for: document,
            staleChunks: staleChunkRecords.map(\.payload)
        )
        let staleReferenceKeys = try await staleReferenceKeys(sourceID: document.id)
        let staleBacklinkKeys = try await staleBacklinkKeys(targetID: document.id)
        var citationEdit = try await citationEdit(replacing: document, with: nil)
        try updateGraphIndex(from: document, to: nil, in: &citationEdit)
        let graphAndCitationEdit = citationEdit
        let versionRecords = try await versionRecordEntries(for: document.id)
        try versionRecords.requireCurrentSchemaVersions(operation: "delete document versions")
        let versionKeys = versionRecords.map(\.key)
        let entryMetadata = try await entryMetadataStoredRecord(for: document)
        try entryMetadata?.requireCurrentSchemaVersion(operation: "delete document metadata")
        let treeUpdate = try await incrementalTreeUpdate(removing: document)
        try await ensureSearchFieldIndex()
        let fieldKeys = Self.searchFieldKeys(for: document)
        let updatedDocumentCount = try await updatedSearchDocumentCount(by: -1)

        try await Self.mapLevelDBErrors(path: url.path) {
            let records = try await currentRecords()
            try await records.write { batch in
                for key in staleChunkKeys
                    + staleIndexKeys
                    + staleReferenceKeys
                    + staleBacklinkKeys
                    + versionKeys {
                    try batch.deleteValue(forKey: key)
                }
                for key in graphAndCitationEdit.removals { try batch.deleteValue(forKey: key) }
                for (key, value) in graphAndCitationEdit.puts { try batch.put(value, forKey: key) }

                try batch.deleteValue(forKey: MetaBrainKeyspace.document(id: document.id))
                try batch.deleteValue(forKey: MetaBrainKeyspace.documentMetadata(id: document.id))
                try batch.deleteValue(forKey: MetaBrainKeyspace.documentPath(document.path))
                for key in fieldKeys {
                    try batch.deleteValue(forKey: key)
                }
                try batch.put(updatedDocumentCount, forKey: MetaBrainKeyspace.searchDocumentCount)

                for key in treeUpdate.removedKeys {
                    try batch.deleteValue(forKey: key)
                }

                for record in treeUpdate.records {
                    try batch.put(record.value, forKey: record.key)
                }
            }
        }
    }

    private func pruneVersions(
        id: DocumentID,
        policy: VersionRetentionPolicy
    ) async throws -> PruneResult {
        let versionRecords = try await versionRecordEntries(for: id)
        try versionRecords.requireCurrentSchemaVersions(operation: "prune versions")
        let versions = versionRecords.map(\.payload)
        guard !versions.isEmpty else {
            return PruneResult(prunedVersionCount: 0, retainedVersionCount: 0)
        }

        let prunedVersions = prunedVersionRecords(from: versions, policy: policy)

        guard !prunedVersions.isEmpty else {
            return PruneResult(
                prunedVersionCount: 0,
                retainedVersionCount: versions.count
            )
        }

        try await Self.mapLevelDBErrors(path: url.path) {
            let records = try await currentRecords()
            try await records.write { batch in
                for version in prunedVersions {
                    try batch.deleteValue(forKey: MetaBrainKeyspace.version(
                        id: version.documentID,
                        sequence: version.sequence
                    ))
                }
            }
        }

        return PruneResult(
            prunedVersionCount: prunedVersions.count,
            retainedVersionCount: versions.count - prunedVersions.count
        )
    }

    private func prunedVersionRecords(
        id: DocumentID,
        appending version: DocumentVersion,
        policy: VersionRetentionPolicy
    ) async throws -> [DocumentVersion] {
        let existingRecords = try await versionRecordEntries(for: id)
        try existingRecords.requireCurrentSchemaVersions(operation: "update document versions")

        return prunedVersionRecords(
            from: existingRecords.map(\.payload) + [version],
            policy: policy
        )
    }

    private func prunedVersionRecords(
        from versions: [DocumentVersion],
        policy: VersionRetentionPolicy
    ) -> [DocumentVersion] {
        let retainedSequences = retainedVersionSequences(
            from: versions,
            policy: policy,
            currentSequence: versions.map(\.sequence).max()!
        )

        return versions.filter { !retainedSequences.contains($0.sequence) }
    }

    private func retainedVersionSequences(
        from versions: [DocumentVersion],
        policy: VersionRetentionPolicy,
        currentSequence: UInt64
    ) -> Set<UInt64> {
        switch policy {
        case .keepAll:
            return Set(versions.map(\.sequence))

        case .keepMostRecent(let count):
            let retainedCount = max(1, count)
            let retained = versions
                .sorted { $0.sequence > $1.sequence }
                .prefix(retainedCount)
                .map(\.sequence)
            return Set(retained).union(pinnedSequences(from: versions)).union([currentSequence])

        case .keepWithin(let interval):
            let cutoff = Date().addingTimeInterval(-interval)
            let retained = versions
                .filter { $0.createdAt >= cutoff || $0.sequence == currentSequence || $0.isPinned }
                .map(\.sequence)
            return Set(retained)
        }
    }

    private func pinnedSequences(from versions: [DocumentVersion]) -> Set<UInt64> {
        Set(versions.filter(\.isPinned).map(\.sequence))
    }

    private func documentID(for reference: DocumentReference) async throws -> DocumentID? {
        switch reference {
        case .documentID(let id):
            return id
        case .path(let path):
            return try await documentID(forPath: path)
        case .externalURL:
            return nil
        }
    }

    private func documentID(forPath path: DocumentPath) async throws -> DocumentID? {
        guard let data = try await rawValue(forKey: MetaBrainKeyspace.documentPath(path)),
              let rawID = String(data: data, encoding: .utf8) else {
            return nil
        }

        return try DocumentID(rawValue: rawID)
    }

    private func documentRecord(id: DocumentID) async throws -> MetaBrainDocumentRecord? {
        try await documentStoredRecord(id: id)?.payload
    }

    private func currentDocumentRecord(
        id: DocumentID,
        operation: String
    ) async throws -> MetaBrainDocumentRecord? {
        guard let record = try await documentStoredRecord(id: id) else {
            return nil
        }

        try record.requireCurrentSchemaVersion(operation: operation)
        return record.payload
    }

    private func documentStoredRecord(id: DocumentID) async throws -> MetaBrainStoredRecord<MetaBrainDocumentRecord>? {
        try await compressedStoredRecord(
            forKey: MetaBrainKeyspace.document(id: id),
            as: MetaBrainDocumentRecord.self
        )
    }

    private func entryMetadataRecord(for document: StoredDocument) async throws -> DocumentEntryMetadata {
        guard let metadata = try await entryMetadataStoredRecord(for: document) else {
            return Self.defaultEntryMetadata(for: document)
        }

        return Self.rederivedEntryMetadata(metadata.payload, for: document)
    }

    private func entryMetadataStoredRecord(
        for document: StoredDocument
    ) async throws -> MetaBrainStoredRecord<DocumentEntryMetadata>? {
        try await compressedStoredRecord(
            forKey: MetaBrainKeyspace.documentMetadata(id: document.id),
            as: DocumentEntryMetadata.self
        )
    }

    private func updatedEntryMetadata(
        for document: StoredDocument,
        accessMutation: EntryAccessMutation
    ) async throws -> DocumentEntryMetadata {
        let storedMetadata = try await entryMetadataStoredRecord(for: document)
        try storedMetadata?.requireCurrentSchemaVersion(operation: "update document metadata")

        var metadata = if let storedMetadata {
            Self.rederivedEntryMetadata(storedMetadata.payload, for: document)
        } else {
            Self.defaultEntryMetadata(for: document)
        }

        switch accessMutation {
        case .fullWrite:
            metadata.access.fullWriteCount = Self.incremented(metadata.access.fullWriteCount)
        case .patch:
            metadata.access.patchCount = Self.incremented(metadata.access.patchCount)
        }

        return Self.rederivedEntryMetadata(metadata, for: document)
    }

    private func writeEntryMetadata(
        for document: StoredDocument,
        readDelta: UInt64
    ) async throws -> DocumentEntryMetadata {
        let storedMetadata = try await entryMetadataStoredRecord(for: document)
        if let storedMetadata, !storedMetadata.schemaVersion.isCurrent {
            return Self.rederivedEntryMetadata(storedMetadata.payload, for: document)
        }

        var metadata = if let storedMetadata {
            Self.rederivedEntryMetadata(storedMetadata.payload, for: document)
        } else {
            Self.defaultEntryMetadata(for: document)
        }
        metadata.access.readCount = Self.incremented(metadata.access.readCount, by: readDelta)
        metadata = Self.rederivedEntryMetadata(metadata, for: document)

        try await writeRawValue(
            try compressedData(metadata),
            forKey: MetaBrainKeyspace.documentMetadata(id: document.id)
        )

        return metadata
    }

    private func versionRecords(for id: DocumentID) async throws -> [DocumentVersion] {
        try await versionRecordEntries(for: id).map(\.payload)
    }

    private func versionRecordEntries(for id: DocumentID) async throws -> [MetaBrainKeyedStoredRecord<DocumentVersion>] {
        let prefix = MetaBrainKeyspace.versionPrefix(id: id)
        return try await Self.mapLevelDBErrors(path: url.path) {
            let records = try await currentRecords()
            return try await records
                .scanEncodedPrefix(Data(prefix.utf8), readOptions: Self.bulkReadOptions)
                .map {
                    try MetaBrainKeyedStoredRecord(
                        key: $0.key,
                        record: decodeCompressedRecord($0.value, as: DocumentVersion.self)
                    )
                }
        }
    }

    private func currentChunkRecords(for id: DocumentID) async throws -> [MetaBrainChunkRecord] {
        try await currentChunkRecordEntries(for: id).map(\.payload)
    }

    private func currentChunkRecordEntries(for id: DocumentID) async throws -> [MetaBrainKeyedStoredRecord<MetaBrainChunkRecord>] {
        return try await Self.mapLevelDBErrors(path: url.path) {
            let records = try await currentRecords()
            return try await records
                .scanEncodedPrefix(
                    Data(MetaBrainKeyspace.currentChunkPrefix(id: id).utf8),
                    readOptions: Self.bulkReadOptions
                )
                .map {
                    try MetaBrainKeyedStoredRecord(
                        key: $0.key,
                        record: decodeCompressedRecord($0.value, as: MetaBrainChunkRecord.self)
                    )
                }
        }
    }

    private func ensureSearchFieldIndex() async throws {
        try await searchFieldIndex.prepare {
            try await self.backfillSearchFieldIndexIfNeeded()
        }
    }

    private func backfillSearchFieldIndexIfNeeded() async throws {
        try await Self.mapLevelDBErrors(path: url.path) {
            let records = try await currentRecords()
            let layout = try await records.value(forKey: MetaBrainKeyspace.searchFieldLayout)
            if layout == Self.currentSearchFieldLayout { return }
            if let layout, layout != Data([1]) {
                throw MetaBrainStoreError.operationFailed(
                    message: "Unrecognized search field index layout. Upgrade metaBrain to use this store's search index."
                )
            }

            if layout == nil {
                let fieldPrefix = Data(MetaBrainKeyspace.prefix(.searchFieldTerm).utf8)
                guard try await records.value(forKey: MetaBrainKeyspace.searchDocumentCount) == nil,
                      try await records.scanEncodedPrefixKeys(fieldPrefix, readOptions: Self.bulkReadOptions).isEmpty else {
                    throw MetaBrainStoreError.operationFailed(message: "Search field index exists without its layout marker.")
                }
            }

            var fieldKeys: [String] = []
            var documentCount = 0
            let keys = try await scanKeys(withPrefix: MetaBrainKeyspace.prefix(.documentID))
            try await forEachCurrentDocument(at: keys) { document in
                if layout == nil {
                    fieldKeys.append(contentsOf: Self.searchFieldKeys(for: document))
                }
                fieldKeys.append(contentsOf: MarkdownProperties.filterKeys(for: document))
                documentCount += 1
            }

            try await records.write { [fieldKeys, documentCount] batch in
                for key in fieldKeys {
                    try batch.put(Self.emptyIndexValue, forKey: key)
                }
                try batch.put(Data(String(documentCount).utf8), forKey: MetaBrainKeyspace.searchDocumentCount)
                try batch.put(Self.currentSearchFieldLayout, forKey: MetaBrainKeyspace.searchFieldLayout)
            }
        }
    }

    private func indexedSearchDocumentCount() async throws -> Int {
        guard let data = try await rawValue(forKey: MetaBrainKeyspace.searchDocumentCount),
              let text = String(data: data, encoding: .utf8),
              let count = Int(text), count >= 0 else {
            throw MetaBrainStoreError.operationFailed(message: "Missing or invalid search corpus document count.")
        }
        return count
    }

    private func updatedSearchDocumentCount(by change: Int) async throws -> Data {
        let (count, overflow) = try await indexedSearchDocumentCount().addingReportingOverflow(change)
        guard !overflow, count >= 0 else {
            throw MetaBrainStoreError.operationFailed(message: "Invalid search corpus document count adjustment.")
        }
        return Data(String(count).utf8)
    }

    private static func searchFieldKeys(for document: StoredDocument) -> Set<String> {
        let terms = Set(tokenize(document.path.rawValue) + tokenize(document.title ?? ""))
        return Set(terms.map { MetaBrainKeyspace.searchFieldTerm($0, id: document.id) })
    }

    private func ensureTreeIndex() async throws {
        try await treeIndex.prepare {
            try await self.migrateTreeIndexIfNeeded()
        }
    }

    private func migrateTreeIndexIfNeeded() async throws {
        try await Self.mapLevelDBErrors(path: url.path) {
            let records = try await currentRecords()
            if let layout = try await records.value(forKey: MetaBrainKeyspace.treeLayout) {
                guard layout == Self.caseSensitiveTreeLayout else {
                    throw MetaBrainStoreError.operationFailed(
                        message: "Unrecognized tree index layout. Upgrade metaBrain to use this store's tree."
                    )
                }
                return
            }

            var rebuilt: [String: MetaBrainTreeRecord] = [:]
            let keys = try await scanKeys(withPrefix: MetaBrainKeyspace.prefix(.documentID))
            try await forEachCurrentDocument(at: keys) { document in
                for path in Self.treeBranchPaths(for: document.path) {
                    let key = MetaBrainKeyspace.tree(parentPath: path.parent!, name: path.name)
                    if path == document.path {
                        rebuilt[key] = MetaBrainTreeRecord(
                            path: path,
                            hasChildren: rebuilt[key]?.entry.hasChildren ?? false,
                            document: document
                        )
                    } else {
                        let directory = MetaBrainTreeRecord(path: path, hasChildren: true)
                        rebuilt[key, default: directory].entry.hasChildren = true
                    }
                }
            }

            var obsoleteKeys: [String] = []
            let treePrefix = Data(MetaBrainKeyspace.prefix(.tree).utf8)
            for row in try await records.scanEncodedPrefix(treePrefix, readOptions: Self.bulkReadOptions) {
                let stored = try decodeCompressedRecord(row.value, as: MetaBrainTreeRecord.self)
                // A byte-for-byte retained row can keep compatible future fields.
                if stored.payload == rebuilt[row.key] {
                    rebuilt.removeValue(forKey: row.key)
                } else {
                    try stored.requireCurrentSchemaVersion(operation: "rebuild document tree")
                    if rebuilt[row.key] == nil {
                        obsoleteKeys.append(row.key)
                    }
                }
            }

            let updatedRecords = try rebuilt.map { (key: $0.key, value: try compressedData($0.value)) }
            try await records.write { [obsoleteKeys] batch in
                for key in obsoleteKeys {
                    try batch.deleteValue(forKey: key)
                }
                for record in updatedRecords {
                    try batch.put(record.value, forKey: record.key)
                }
                try batch.put(Self.caseSensitiveTreeLayout, forKey: MetaBrainKeyspace.treeLayout)
            }
        }
    }

    /// Reads one document at a time from a previously scanned list of current document keys.
    func forEachCurrentDocument(
        at keys: [String],
        visit: (StoredDocument) throws -> Void
    ) async throws {
        let records = try await currentRecords()
        for key in keys {
            guard let data = try await records.value(forKey: key, readOptions: Self.bulkReadOptions) else {
                continue
            }
            let document = try decodeCompressedRecord(data, as: MetaBrainDocumentRecord.self).payload.document
            try visit(document)
        }
    }

    private func childTreeEntries(of path: DocumentPath) async throws -> [DocumentTreeEntry] {
        try await childTreeRecordEntries(of: path)
            .map { $0.payload.entry }
            .sorted { $0.path < $1.path }
    }

    private func childTreeRecordEntries(of path: DocumentPath) async throws -> [MetaBrainKeyedStoredRecord<MetaBrainTreeRecord>] {
        let prefix = MetaBrainKeyspace.treePrefix(parentPath: path)

        return try await Self.mapLevelDBErrors(path: url.path) {
            let records = try await currentRecords()
            return try await records
                .scanEncodedPrefix(Data(prefix.utf8), readOptions: Self.bulkReadOptions)
                .map {
                    try MetaBrainKeyedStoredRecord(
                        key: $0.key,
                        record: decodeCompressedRecord($0.value, as: MetaBrainTreeRecord.self)
                    )
                }
        }
    }

    private func flattenedTreeEntries(
        under path: DocumentPath,
        directoriesOnly: Bool,
        maxDepth: Int?,
        currentDepth: Int
    ) async throws -> [DocumentTreeEntry] {
        if let maxDepth, currentDepth >= maxDepth {
            return []
        }

        let children = try await childTreeEntries(of: path)
        var entries: [DocumentTreeEntry] = []

        for child in children {
            if !directoriesOnly || child.hasChildren {
                entries.append(child)
            }

            if child.hasChildren {
                entries += try await flattenedTreeEntries(
                    under: child.path,
                    directoriesOnly: directoriesOnly,
                    maxDepth: maxDepth,
                    currentDepth: currentDepth + 1
                )
            }
        }

        return entries
    }

    private func operationTreeEdit(for documents: [StoredDocument]) async throws -> MetaBrainRecordEdit {
        try await ensureTreeIndex()
        let staged = Dictionary(uniqueKeysWithValues: documents.map { ($0.path, $0) })
        let branches = Set(documents.flatMap { Self.treeBranchPaths(for: $0.path) })
        let stagedDirectories = Set(branches.compactMap(\.parent))
        try await requireCurrentTreeRecords(for: branches.sorted(), operation: "update document tree")

        var edit = MetaBrainRecordEdit()
        for path in branches {
            let document: StoredDocument?
            if let replacement = staged[path] {
                document = replacement
            } else if let id = try await documentID(forPath: path) {
                document = try await documentRecord(id: id)?.document
            } else {
                document = nil
            }

            let hasChildren: Bool
            if stagedDirectories.contains(path) {
                hasChildren = true
            } else {
                hasChildren = try await pathHasStoredChildren(path, excluding: nil)
            }
            let key = MetaBrainKeyspace.tree(parentPath: path.parent!, name: path.name)
            let row = MetaBrainTreeRecord(path: path, hasChildren: hasChildren, document: document)
            edit.put(try compressedData(row), for: key)
        }
        return edit
    }

    private func incrementalTreeUpdate(
        replacing document: StoredDocument,
        removedPath: DocumentPath?
    ) async throws -> (removedKeys: [String], records: [(key: String, value: Data)]) {
        try await ensureTreeIndex()
        let affectedPaths = Self.treeAffectedPaths(
            newPath: document.path,
            removedPath: removedPath
        )
        try await requireCurrentTreeRecords(for: affectedPaths, operation: "update document tree")

        var removedKeys: [String] = []
        var records: [(key: String, value: Data)] = []

        for path in affectedPaths {
            let key = MetaBrainKeyspace.tree(parentPath: path.parent!, name: path.name)
            guard let record = try await treeRecordAfterWrite(
                for: path,
                replacing: document,
                removedPath: removedPath
            ) else {
                removedKeys.append(key)
                continue
            }

            records.append((key: key, value: try compressedData(record)))
        }

        return (removedKeys, records)
    }

    private func incrementalTreeUpdate(
        removing document: StoredDocument
    ) async throws -> (removedKeys: [String], records: [(key: String, value: Data)]) {
        try await ensureTreeIndex()
        let affectedPaths = Self.treeBranchPaths(for: document.path)
        try await requireCurrentTreeRecords(for: affectedPaths, operation: "delete document tree")

        var removedKeys: [String] = []
        var records: [(key: String, value: Data)] = []

        for path in affectedPaths.sorted(by: { lhs, rhs in
            lhs.rawValue.count > rhs.rawValue.count
        }) {
            let key = MetaBrainKeyspace.tree(parentPath: path.parent!, name: path.name)
            guard let record = try await treeRecordAfterDelete(
                for: path,
                removing: document
            ) else {
                removedKeys.append(key)
                continue
            }

            records.append((key: key, value: try compressedData(record)))
        }

        return (removedKeys, records)
    }

    private func requireCurrentTreeRecords(
        for paths: [DocumentPath],
        operation: String
    ) async throws {
        for path in paths {
            let key = MetaBrainKeyspace.tree(parentPath: path.parent!, name: path.name)
            if let record = try await compressedStoredRecord(forKey: key, as: MetaBrainTreeRecord.self) {
                try record.requireCurrentSchemaVersion(operation: operation)
            }
        }
    }

    private func treeRecordAfterWrite(
        for path: DocumentPath,
        replacing document: StoredDocument,
        removedPath: DocumentPath?
    ) async throws -> MetaBrainTreeRecord? {
        let documentAtPath: StoredDocument?
        if path == document.path {
            documentAtPath = document
        } else if path == removedPath {
            documentAtPath = nil
        } else if let id = try await documentID(forPath: path),
                  let record = try await documentRecord(id: id) {
            documentAtPath = record.document
        } else {
            documentAtPath = nil
        }

        let hasChildren = try await pathHasChildrenAfterWrite(
            path,
            replacing: document,
            removedPath: removedPath
        )

        guard documentAtPath != nil || hasChildren else {
            return nil
        }

        return MetaBrainTreeRecord(path: path, hasChildren: hasChildren, document: documentAtPath)
    }

    private func pathHasChildrenAfterWrite(
        _ path: DocumentPath,
        replacing document: StoredDocument,
        removedPath: DocumentPath?
    ) async throws -> Bool {
        if Self.path(document.path, isDescendantOf: path) {
            return true
        }

        return try await pathHasStoredChildren(path, excluding: removedPath)
    }

    private func treeRecordAfterDelete(
        for path: DocumentPath,
        removing document: StoredDocument
    ) async throws -> MetaBrainTreeRecord? {
        let documentAtPath: StoredDocument?
        if path == document.path {
            documentAtPath = nil
        } else if let id = try await documentID(forPath: path),
                  let record = try await documentRecord(id: id) {
            documentAtPath = record.document
        } else {
            documentAtPath = nil
        }

        let hasChildren = try await pathHasStoredChildren(path, excluding: document.path)
        guard documentAtPath != nil || hasChildren else {
            return nil
        }

        return MetaBrainTreeRecord(path: path, hasChildren: hasChildren, document: documentAtPath)
    }

    private func pathHasStoredChildren(
        _ path: DocumentPath,
        excluding removedPath: DocumentPath?
    ) async throws -> Bool {
        let prefix = MetaBrainKeyspace.documentPathDescendantPrefix(path)
        for key in try await scanKeys(withPrefix: prefix) {
            let rawPath = String(key.dropFirst(MetaBrainKeyspace.prefix(.documentPath).count))
            guard let existingPath = try? DocumentPath(rawPath) else {
                continue
            }

            if existingPath != removedPath {
                return true
            }
        }

        return false
    }

    private func staleIndexKeys(
        for document: StoredDocument?,
        staleChunks: [MetaBrainChunkRecord]
    ) async throws -> [String] {
        guard let document else {
            return []
        }

        var keys = Set<String>()
        for chunk in staleChunks {
            for term in Self.tokenize(chunk.text) {
                keys.insert(MetaBrainKeyspace.term(term, id: document.id, ordinal: chunk.ordinal))
            }
        }
        keys.formUnion(MarkdownProperties.filterKeys(for: document))

        return keys.sorted()
    }

    private func staleReferenceKeys(sourceID: DocumentID) async throws -> [String] {
        let outboundPrefix = MetaBrainKeyspace.outboundReferencePrefix(sourceID: sourceID)
        let outboundKeys = try await scanKeys(withPrefix: outboundPrefix)
        var keys = Set(outboundKeys)

        for key in outboundKeys {
            let rawTargetID = String(key.dropFirst(outboundPrefix.count))
            let targetID = try DocumentID(rawValue: rawTargetID)
            keys.insert(MetaBrainKeyspace.inboundReference(targetID: targetID, sourceID: sourceID))
        }

        return keys.sorted()
    }

    private func refreshPathReferenceIndexes(for document: StoredDocument) async throws {
        let edit = try await pathReferenceEdit(for: document)
        if !edit.isEmpty {
            try await commit(edit)
        }
    }

    private func pathReferenceEdit(
        for document: StoredDocument,
        stagedIDs: [DocumentPath: DocumentID] = [:]
    ) async throws -> MetaBrainRecordEdit {
        var edit = MetaBrainRecordEdit()
        guard document.references.contains(where: { reference in
            if case .path = reference { true } else { false }
        }) else {
            return edit
        }

        let sourceID = document.id
        let resolvedIDs = try await resolvedReferenceIDs(from: document.references, stagedIDs: stagedIDs)
        let indexedIDs = try await Set(nativeOutboundReferences(from: sourceID))

        for targetID in indexedIDs.subtracting(resolvedIDs) {
            edit.remove(MetaBrainKeyspace.outboundReference(sourceID: sourceID, targetID: targetID))
            edit.remove(MetaBrainKeyspace.inboundReference(targetID: targetID, sourceID: sourceID))
        }
        for targetID in resolvedIDs.subtracting(indexedIDs) {
            edit.put(for: MetaBrainKeyspace.outboundReference(sourceID: sourceID, targetID: targetID))
            edit.put(for: MetaBrainKeyspace.inboundReference(targetID: targetID, sourceID: sourceID))
        }
        return edit
    }

    private func staleBacklinkKeys(targetID: DocumentID) async throws -> [String] {
        let inboundPrefix = MetaBrainKeyspace.inboundReferencePrefix(targetID: targetID)
        let inboundKeys = try await scanKeys(withPrefix: inboundPrefix)
        var keys = Set(inboundKeys)

        for key in inboundKeys {
            let rawSourceID = String(key.dropFirst(inboundPrefix.count))
            let sourceID = try DocumentID(rawValue: rawSourceID)
            keys.insert(MetaBrainKeyspace.outboundReference(sourceID: sourceID, targetID: targetID))
        }

        return keys.sorted()
    }

    private func currentIndexKeys(
        for document: StoredDocument,
        chunks: [MetaBrainChunkRecord],
        stagedIDs: [DocumentPath: DocumentID] = [:]
    ) async throws -> [String] {
        var keys = Set<String>()

        for chunk in chunks {
            for term in Self.tokenize(chunk.text) {
                keys.insert(MetaBrainKeyspace.term(term, id: document.id, ordinal: chunk.ordinal))
            }
        }
        keys.formUnion(MarkdownProperties.filterKeys(for: document))
        for targetID in try await resolvedReferenceIDs(from: document.references, stagedIDs: stagedIDs) {
            keys.insert(MetaBrainKeyspace.outboundReference(sourceID: document.id, targetID: targetID))
            keys.insert(MetaBrainKeyspace.inboundReference(targetID: targetID, sourceID: document.id))
        }

        return keys.sorted()
    }

    private func resolvedReferenceIDs(
        from references: [DocumentReference],
        stagedIDs: [DocumentPath: DocumentID] = [:]
    ) async throws -> Set<DocumentID> {
        var ids = Set<DocumentID>()

        for reference in references {
            switch reference {
            case .documentID(let id):
                ids.insert(id)
            case .path(let path):
                if let id = stagedIDs[path] {
                    ids.insert(id)
                } else if let id = try await documentID(forPath: path) {
                    ids.insert(id)
                }
            case .externalURL:
                continue
            }
        }

        return ids
    }

    private func documentIDs(forIndexPrefix prefix: String) async throws -> [DocumentID] {
        let keys = try await scanKeys(withPrefix: prefix)
        let ids = try keys.map { key in
            let suffix = key.dropFirst(prefix.count)
            let parts = suffix.split(separator: "/")
            let rawID: String
            if let first = parts.first {
                rawID = String(first)
            } else {
                rawID = ""
            }
            return try DocumentID(rawValue: rawID)
        }

        return Array(Set(ids)).sorted()
    }

    private func filteredDocumentIDs(for query: SearchQuery) async throws -> Set<DocumentID>? {
        if !query.tags.isEmpty || !query.metadata.isEmpty {
            try await ensureSearchFieldIndex()
        }
        var filteredIDs: Set<DocumentID>?

        for tag in query.tags {
            let ids = Set(try await documentIDs(tagged: tag))
            if let existingIDs = filteredIDs {
                filteredIDs = existingIDs.intersection(ids)
            } else {
                filteredIDs = ids
            }
        }

        for (key, value) in query.metadata {
            let ids = Set(try await documentIDs(metadataKey: key, value: value))
            if let existingIDs = filteredIDs {
                filteredIDs = existingIDs.intersection(ids)
            } else {
                filteredIDs = ids
            }
        }

        return filteredIDs
    }

    private func termPostings(for term: String) async throws -> [MetaBrainSearchCandidate] {
        let normalized = Self.normalizedTerm(term)
        let prefix = MetaBrainKeyspace.termPrefix(normalized)
        return try await scanKeys(withPrefix: prefix).map { key in
            let suffix = key.dropFirst(prefix.count)
            let parts = suffix.split(separator: "/", maxSplits: 1).map(String.init)
            let rawID: String
            if let first = parts.first {
                rawID = first
            } else {
                rawID = ""
            }
            let id = try DocumentID(rawValue: rawID)

            let ordinal: UInt32
            if let rawOrdinal = parts.dropFirst().first,
               let parsedOrdinal = UInt32(rawOrdinal) {
                ordinal = parsedOrdinal
            } else {
                ordinal = 0
            }
            return MetaBrainSearchCandidate(documentID: id, chunkOrdinal: ordinal)
        }
    }

    private func searchResults(
        from candidates: [MetaBrainRankedSearchCandidate],
        query: SearchQuery
    ) async throws -> [SearchResult] {
        var linkedDocumentsByDocument: [DocumentID: [DocumentReference]] = [:]
        var backlinksByDocument: [DocumentID: [DocumentReference]] = [:]
        var results: [SearchResult] = []

        for candidate in candidates {
            let linkedDocuments: [DocumentReference]
            if query.includeLinkedDocuments {
                if let cachedReferences = linkedDocumentsByDocument[candidate.documentID] {
                    linkedDocuments = cachedReferences
                } else {
                    let references = try await outboundReferences(from: candidate.documentID)
                        .map(DocumentReference.documentID)
                    linkedDocumentsByDocument[candidate.documentID] = references
                    linkedDocuments = references
                }
            } else {
                linkedDocuments = []
            }

            let backlinks: [DocumentReference]
            if query.includeBacklinks {
                if let cachedReferences = backlinksByDocument[candidate.documentID] {
                    backlinks = cachedReferences
                } else {
                    let references = try await inboundReferences(to: candidate.documentID)
                        .map(DocumentReference.documentID)
                    backlinksByDocument[candidate.documentID] = references
                    backlinks = references
                }
            } else {
                backlinks = []
            }

            results.append(SearchResult(
                documentID: candidate.documentID,
                path: candidate.path,
                title: candidate.title,
                chunkOrdinal: candidate.chunkOrdinal,
                snippet: candidate.snippet,
                score: candidate.score,
                context: candidate.context,
                linkedDocuments: linkedDocuments,
                backlinks: backlinks
            ))
        }

        return results
    }

    private func scanKeys(withPrefix prefix: String) async throws -> [String] {
        return try await Self.mapLevelDBErrors(path: url.path) {
            let records = try await currentRecords()
            return try await records
                .scanEncodedPrefixKeys(Data(prefix.utf8), readOptions: Self.bulkReadOptions)
        }
    }

    static func tokenize(_ text: String) -> [String] {
        var terms: [String] = []
        var current = ""

        for scalar in text.lowercased().unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                current.unicodeScalars.append(scalar)
            } else {
                if !current.isEmpty {
                    terms.append(current)
                    current = ""
                }
            }
        }

        if !current.isEmpty {
            terms.append(current)
        }

        return terms
    }

    private static func normalizedTerm(_ term: String) -> String {
        let terms = tokenize(term)
        guard let first = terms.first else {
            return ""
        }
        return first
    }

    private static func path(_ path: DocumentPath, matchesPrefix prefix: DocumentPath?) -> Bool {
        guard let prefix else {
            return true
        }

        if prefix.rawValue == "/" || path == prefix {
            return true
        }

        return path.rawValue.utf8.starts(with: (prefix.rawValue + "/").utf8)
    }

    private static func path(_ path: DocumentPath, isDescendantOf ancestor: DocumentPath) -> Bool {
        ancestor.rawValue != "/" && path.rawValue.utf8.starts(with: (ancestor.rawValue + "/").utf8)
    }

    private static func treeAffectedPaths(
        newPath: DocumentPath,
        removedPath: DocumentPath?
    ) -> [DocumentPath] {
        var paths = Set(treeBranchPaths(for: newPath))
        if let removedPath {
            paths.formUnion(treeBranchPaths(for: removedPath))
        }

        return paths.sorted { lhs, rhs in
            lhs.rawValue.count > rhs.rawValue.count
        }
    }

    private static func treeBranchPaths(for path: DocumentPath) -> [DocumentPath] {
        let segments = path.rawValue.split(separator: "/", omittingEmptySubsequences: true)
        return segments.indices.compactMap { index in
            try? DocumentPath("/" + segments.prefix(through: index).joined(separator: "/"))
        }
    }

    private static func contextChunks(
        around ordinal: UInt32,
        in chunks: [UInt32: MetaBrainChunkRecord]
    ) -> [SearchContextChunk] {
        let previous = ordinal > 0 ? chunks[ordinal - 1] : nil
        let next = ordinal < .max ? chunks[ordinal + 1] : nil
        return [previous, next].compactMap { chunk in
            chunk.map { SearchContextChunk(ordinal: $0.ordinal, text: $0.text) }
        }
    }

    private static func defaultEntryMetadata(
        for document: StoredDocument,
        access: DocumentAccessCounts = DocumentAccessCounts()
    ) -> DocumentEntryMetadata {
        DocumentEntryMetadata(
            featureFlags: entryFeatureFlags(for: document),
            access: access
        )
    }

    private static func rederivedEntryMetadata(
        _ metadata: DocumentEntryMetadata,
        for document: StoredDocument
    ) -> DocumentEntryMetadata {
        let preservedFeatureFlags = metadata.featureFlags.filter {
            !knownEntryFeatureFlags.contains($0)
        }

        return DocumentEntryMetadata(
            formatTag: metadata.formatTag,
            featureFlags: entryFeatureFlags(for: document) + preservedFeatureFlags,
            access: metadata.access
        )
    }

    private static func entryFeatureFlags(for document: StoredDocument) -> [String] {
        var flags = ["body"]

        if document.title != nil {
            flags.append("title")
        }
        if !document.tags.isEmpty {
            flags.append("tags")
        }
        if !document.metadata.isEmpty {
            flags.append("user-metadata")
        }
        if !document.references.isEmpty {
            flags.append("references")
        }

        return flags
    }

    private static let knownEntryFeatureFlags: Set<String> = [
        "body",
        "references",
        "tags",
        "title",
        "user-metadata"
    ]

    private static func incremented(_ value: UInt64, by delta: UInt64 = 1) -> UInt64 {
        let result = value.addingReportingOverflow(delta)
        return result.overflow ? .max : result.partialValue
    }

    private static func chunkRecords(for document: StoredDocument) -> [MetaBrainChunkRecord] {
        let text = document.body
        guard !text.isEmpty else {
            return [
                MetaBrainChunkRecord(
                    documentID: document.id,
                    versionSequence: document.currentVersion,
                    ordinal: 0,
                    text: "",
                    startOffset: 0,
                    endOffset: 0
                )
            ]
        }

        let count = text.count
        var chunks: [MetaBrainChunkRecord] = []
        var startOffset = 0
        var startIndex = text.startIndex
        var ordinal: UInt32 = 0

        while startOffset < count {
            let endOffset = min(startOffset + chunkTargetCharacterCount, count)
            let endIndex = text.index(startIndex, offsetBy: endOffset - startOffset)
            chunks.append(MetaBrainChunkRecord(
                documentID: document.id,
                versionSequence: document.currentVersion,
                ordinal: ordinal,
                text: String(text[startIndex..<endIndex]),
                startOffset: startOffset,
                endOffset: endOffset
            ))

            guard endOffset < count else {
                break
            }

            let nextStartOffset = max(startOffset + 1, endOffset - chunkOverlapCharacterCount)
            startIndex = text.index(startIndex, offsetBy: nextStartOffset - startOffset)
            startOffset = nextStartOffset
            ordinal += 1
        }

        return chunks
    }

    private func codec<Value: Codable & Sendable>(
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

    private func compressedData<Value: Codable & Sendable>(_ value: Value) throws -> Data {
        try codec(for: Value.self).encode(MetaBrainRecordEnvelope(payload: value))
    }

    private func decodeCompressedRecord<Value: Codable & Sendable>(
        _ data: Data,
        as type: Value.Type = Value.self
    ) throws -> MetaBrainStoredRecord<Value> {
        let envelope = try codec(for: type).decode(data)
        try envelope.schemaVersion.requireReadable()
        return MetaBrainStoredRecord(
            schemaVersion: envelope.schemaVersion,
            payload: envelope.payload
        )
    }

    static func mapLevelDBErrors<T: Sendable>(
        path: String,
        _ operation: () async throws -> T
    ) async throws -> T {
        do {
            return try await operation()
        } catch let error as LevelDBError {
            throw storeError(from: error, path: path)
        }
    }

    static func storeError(from error: LevelDBError, path: String) -> MetaBrainStoreError {
        switch error {
        case .openFailed(let message):
            .openFailed(path: path, message: message)
        case .operationFailed(let message):
            .operationFailed(message: message)
        }
    }

    private static func referenceDescription(_ reference: DocumentReference) -> String {
        switch reference {
        case .documentID(let id):
            id.rawValue
        case .path(let path):
            path.rawValue
        case .externalURL(let url):
            url.absoluteString
        }
    }
}

private actor MetaBrainStoreDatabase {
    private var records: LevelDBStore<StringCodec, DataCodec>?

    init(_ records: LevelDBStore<StringCodec, DataCodec>) {
        self.records = records
    }

    func store() throws -> LevelDBStore<StringCodec, DataCodec> {
        guard let records else {
            throw MetaBrainStoreError.operationFailed(message: "metaBrain store is closed.")
        }

        return records
    }

    func close() {
        records = nil
    }
}

public enum MetaBrainRecordSchemaVersion: Codable, Equatable, Hashable, Sendable, Comparable, CustomStringConvertible {
    case unsupported(UInt8)
    case v1
    case future(UInt8)

    public static let current = MetaBrainRecordSchemaVersion.v1

    public init(rawValue: UInt8) {
        switch rawValue {
        case 1:
            self = .v1
        case 2...UInt8.max:
            self = .future(rawValue)
        default:
            self = .unsupported(rawValue)
        }
    }

    public var rawValue: UInt8 {
        switch self {
        case .unsupported(let version), .future(let version):
            version
        case .v1:
            1
        }
    }

    public var isCurrent: Bool {
        self == Self.current
    }

    public var isFuture: Bool {
        if case .future = self {
            return true
        }

        return false
    }

    public var description: String {
        "\(rawValue)"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.init(rawValue: try container.decode(UInt8.self))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public static func < (lhs: MetaBrainRecordSchemaVersion, rhs: MetaBrainRecordSchemaVersion) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    func requireReadable() throws {
        if case .unsupported(let version) = self {
            throw MetaBrainStoreError.unsupportedRecordSchemaVersion(version)
        }
    }
}

private struct MetaBrainStoredRecord<Payload: Sendable>: Sendable {
    var schemaVersion: MetaBrainRecordSchemaVersion
    var payload: Payload

    func requireCurrentSchemaVersion(operation: String) throws {
        try schemaVersion.requireReadable()
        guard schemaVersion.isCurrent else {
            throw MetaBrainStoreError.newerRecordSchemaVersion(
                schemaVersion.rawValue,
                operation: operation
            )
        }
    }
}

private struct MetaBrainKeyedStoredRecord<Payload: Sendable>: Sendable {
    var key: String
    var schemaVersion: MetaBrainRecordSchemaVersion
    var payload: Payload

    init(key: String, record: MetaBrainStoredRecord<Payload>) {
        self.key = key
        self.schemaVersion = record.schemaVersion
        self.payload = record.payload
    }

    func requireCurrentSchemaVersion(operation: String) throws {
        try MetaBrainStoredRecord(
            schemaVersion: schemaVersion,
            payload: payload
        ).requireCurrentSchemaVersion(operation: operation)
    }
}

private extension Sequence {
    func requireCurrentSchemaVersions<Payload>(
        operation: String
    ) throws where Element == MetaBrainKeyedStoredRecord<Payload> {
        for record in self {
            try record.requireCurrentSchemaVersion(operation: operation)
        }
    }
}

struct MetaBrainRecordEnvelope<Payload: Codable & Sendable>: Codable, Sendable {
    static var currentSchemaVersion: MetaBrainRecordSchemaVersion { .current }

    var schemaVersion: MetaBrainRecordSchemaVersion
    var payload: Payload

    init(schemaVersion: MetaBrainRecordSchemaVersion = currentSchemaVersion, payload: Payload) {
        self.schemaVersion = schemaVersion
        self.payload = payload
    }

    init(schemaVersion: UInt8, payload: Payload) {
        self.init(schemaVersion: MetaBrainRecordSchemaVersion(rawValue: schemaVersion), payload: payload)
    }
}

private actor MetaBrainWriteCoordinator {
    private var active = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func run<T: Sendable>(_ operation: @Sendable () async throws -> T) async throws -> T {
        if active {
            await withCheckedContinuation { waiters.append($0) }
        } else {
            active = true
        }

        defer {
            if waiters.isEmpty {
                active = false
            } else {
                // Keep writes reserved as ownership passes to the next waiter.
                waiters.removeFirst().resume()
            }
        }
        try Task.checkCancellation()
        return try await operation()
    }
}

private actor MetaBrainIndexPreparation {
    private var preparation: Task<Void, Error>?

    func prepare(_ operation: @Sendable @escaping () async throws -> Void) async throws {
        if let preparation {
            return try await preparation.value
        }

        let task = Task {
            do {
                try await operation()
            } catch {
                preparation = nil
                throw error
            }
        }
        preparation = task
        try await task.value
    }
}

private struct PreparedProjectOperation: Sendable {
    let writes: [PreparedDocumentWrite]
    let unchanged: [StoredDocument]
    let results: [OperationResult]
}

private struct PreparedDocumentWrite: Sendable {
    let record: MetaBrainDocumentRecord
    let version: DocumentVersion
    let entryMetadata: DocumentEntryMetadata
    let previousRecord: MetaBrainDocumentRecord?
    let removedPath: DocumentPath?
    let prunedVersions: [DocumentVersion]
}

private enum EntryAccessMutation: Sendable {
    case fullWrite
    case patch
}

private struct MetaBrainDocumentRecord: Codable, Equatable, Sendable {
    var document: StoredDocument
    var retention: VersionRetentionPolicy
    var claimProject: DocumentPath? = nil

    func claimProject(after input: DocumentInput, in reviewProject: DocumentPath?) -> DocumentPath? {
        guard let claims = input.claims else { return input.replaceInheritedFields == true ? nil : claimProject }
        return claims.isEmpty ? nil : reviewProject
    }

    func bodyReplacement(_ body: String) -> DocumentInput {
        DocumentInput(
            path: document.path,
            title: document.title,
            body: body,
            tags: document.tags,
            metadata: document.metadata,
            references: document.references,
            retention: retention
        )
    }

    func resolvingInheritedFields(_ input: DocumentInput) -> DocumentInput {
        guard input.replaceInheritedFields != true else { return input }
        var result = input
        result.markdown = input.markdown ?? document.markdown
        result.sourceCapture = input.sourceCapture ?? document.sourceCapture
        result.claims = input.claims ?? document.claims
        result.sourceProfile = input.sourceProfile ?? document.sourceProfile
        return result
    }

    func matches(_ input: DocumentInput, claimProject reviewProject: DocumentPath? = nil) -> Bool {
        let resolved = resolvingInheritedFields(input)
        return document.path == input.path && document.title == input.title && document.tags == input.tags
            && document.metadata == input.metadata && document.references == input.references
            && retention == (input.retention ?? retention) && document.body.utf8.elementsEqual(input.body.utf8)
            && document.markdown == resolved.markdown
            && document.sourceCapture == resolved.sourceCapture
            && document.claims == resolved.claims
            && claimProject == claimProject(after: input, in: reviewProject)
            && document.sourceProfile == resolved.sourceProfile
    }
}

private struct MetaBrainTreeRecord: Codable, Equatable, Sendable {
    var parentPath: DocumentPath
    var entry: DocumentTreeEntry

    init(path: DocumentPath, hasChildren: Bool, document: StoredDocument? = nil) {
        parentPath = path.parent!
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

struct MetaBrainChunkRecord: Codable, Equatable, Sendable {
    var documentID: DocumentID
    var versionSequence: UInt64
    var ordinal: UInt32
    var text: String
    var startOffset: Int
    var endOffset: Int
}

private struct MetaBrainSearchCandidate: Hashable, Sendable {
    var documentID: DocumentID
    var chunkOrdinal: UInt32
}

private struct MetaBrainRankedSearchCandidate: Sendable {
    var documentID: DocumentID
    var path: DocumentPath
    var title: String?
    var chunkOrdinal: UInt32
    var snippet: String
    var context: [SearchContextChunk]
    var score: Double
}

private struct MetaBrainSearchTopCandidates: Sendable {
    private let limit: Int
    private var candidates: [MetaBrainRankedSearchCandidate] = []

    init(limit: Int) {
        self.limit = limit
    }

    mutating func insert(_ candidate: MetaBrainRankedSearchCandidate) {
        if let insertionIndex = candidates.firstIndex(where: { Self.ranksBefore(candidate, $0) }) {
            candidates.insert(candidate, at: insertionIndex)
            if candidates.count > limit {
                candidates.removeLast()
            }
        } else if candidates.count < limit {
            candidates.append(candidate)
        }
    }

    func sortedCandidates() -> [MetaBrainRankedSearchCandidate] {
        candidates
    }

    private static func ranksBefore(
        _ lhs: MetaBrainRankedSearchCandidate,
        _ rhs: MetaBrainRankedSearchCandidate
    ) -> Bool {
        if lhs.score != rhs.score {
            return lhs.score > rhs.score
        }
        if lhs.documentID != rhs.documentID {
            return lhs.documentID < rhs.documentID
        }
        return lhs.chunkOrdinal < rhs.chunkOrdinal
    }
}

extension MetaBrainStore {
    /// Reads one passage from the current document or an explicitly retained revision.
    /// The result uses the selected revision's path and half-open Character offsets.
    public func readPassage(
        _ reference: DocumentReference,
        selector: DocumentPassageSelector,
        version: UInt64? = nil
    ) async throws -> DocumentPassage? {
        let document: StoredDocument?
        if let version {
            document = try await getDocument(reference, version: version)
        } else {
            document = try await getDocument(reference, trackingRead: false)
        }
        guard let document else { return nil }
        return try Self.passage(in: document, selector: selector)
    }

    private static func passage(in document: StoredDocument, selector: DocumentPassageSelector) throws -> DocumentPassage? {
        let range: Range<Int>
        switch selector {
        case .range(let start, let end):
            guard start >= 0, end >= start, end <= document.body.count else {
                throw DocumentPassageError.invalidRange(start: start, end: end)
            }
            range = start..<end
        case .heading, .block:
            guard document.isMarkdown,
                  let anchor = try MarkdownDocument(body: document.body, includeLinks: false).anchor(for: selector) else {
                return nil
            }
            range = anchor.range
        }
        let start = document.body.index(document.body.startIndex, offsetBy: range.lowerBound)
        let end = document.body.index(start, offsetBy: range.count)
        return DocumentPassage(
            documentID: document.id,
            path: document.path,
            version: document.currentVersion,
            selector: selector,
            passage: RecallPassage(start: range.lowerBound, end: range.upperBound, text: String(document.body[start..<end]))
        )
    }

    /// Lists current Markdown occurrences in source path and body order.
    /// A block filter matches the source block for outgoing links and the cited block for incoming links.
    public func links(
        for reference: DocumentReference,
        direction: DocumentLinkDirection = .outgoing,
        block: String? = nil
    ) async throws -> [DocumentLinkOccurrence] {
        try await writes.run {
            try await self.ensureCitationIndex()
            guard let id = try await self.documentID(for: reference),
                  try await self.citationPath(id) != nil else {
                return []
            }
            let citations: [MarkdownCitation]
            let requestedBlock = block.map(MarkdownDocument.blockName)
            switch direction {
            case .outgoing:
                citations = try await self.outgoingCitationRecords(from: id).filter {
                    requestedBlock == nil || $0.link.sourceBlock == requestedBlock
                }
            case .incoming:
                citations = try await self.citationRecords(at: MetaBrainKeyspace.citationInPrefix(id)).filter {
                    guard let requestedBlock else { return true }
                    return $0.destination.fragment == "^" + requestedBlock
                }
            }
            return try await self.linkOccurrences(citations)
        }
    }

    /// Audits current Markdown citations within the selected path, resolving against the whole store.
    public func lint(_ query: DocumentLintQuery = DocumentLintQuery()) async throws -> DocumentLintReport {
        try await writes.run {
            let scope = query.path ?? (try! DocumentPath("/"))
            let ids = try await self.lintSourceIDs(under: scope)
            if query.path != nil, ids.isEmpty {
                throw MetaBrainStoreError.lintScopeNotFound(scope)
            }
            try await self.ensureCitationIndex()
            var findings: [DocumentLintFinding] = []
            var references: [ReferenceCheck] = []
            var documentsChecked = 0
            var cache = CitationReadCache()
            let asOf = Date()
            for id in ids {
                guard let record = try await self.documentRecord(id: id) else { continue }
                let source = record.document
                let claims = source.claims ?? []
                let fields = query.includeReferences ? Self.fieldReferences(in: source) : []
                guard source.isMarkdown || !claims.isEmpty || !fields.isEmpty else { continue }
                documentsChecked += 1
                for field in fields {
                    references.append(try await self.checkField(field, in: source))
                }
                if source.isMarkdown {
                    let citations = try await self.outgoingCitationRecords(from: id)
                    for citation in citations.sorted(by: { $0.link.start < $1.link.start }) {
                        let link: DocumentLinkOccurrence?
                        if query.includeReferences {
                            let result = try await self.checkMarkdown(citation, in: source)
                            references.append(result.reference)
                            link = result.legacy?.link
                        } else {
                            guard citation.status != .external || citation.link.destination.hasPrefix(EvidenceReference.markdownLinkPrefix) else {
                                continue
                            }
                            link = try await self.linkOccurrence(citation, cache: &cache)
                        }
                        if let link, let finding = DocumentLintFinding(link) { findings.append(finding) }
                    }
                    if query.includeOrphans, try await self.inboundReferences(to: id).allSatisfy({ $0 == id }) {
                        findings.append(DocumentLintFinding(orphan: source))
                    }
                }
                for claim in claims {
                    let issues = try await ClaimAssessment.evaluate(claim, asOf: asOf, project: record.claimProject) { reference in
                        try await self.claimEvidence(reference)
                    }
                    findings += issues.map { DocumentLintFinding(claim: claim, issue: $0, owner: source) }
                }
            }
            return DocumentLintReport(
                path: scope.rawValue, documentsChecked: documentsChecked, findings: findings,
                referenceChecks: query.includeReferences ? references : nil
            )
        }
    }

    /// Path keys sort in document path order. A non-root scope can also be a document itself.
    private func lintSourceIDs(under scope: DocumentPath) async throws -> [DocumentID] {
        let prefix = scope.rawValue == "/"
            ? MetaBrainKeyspace.documentPath(scope)
            : MetaBrainKeyspace.documentPathDescendantPrefix(scope)
        let exact = scope.rawValue == "/" ? nil : try await documentID(forPath: scope)
        let descendants = try await Self.mapLevelDBErrors(path: url.path) {
            let records = try await currentRecords()
            return try await records.scanEncodedPrefix(Data(prefix.utf8), readOptions: Self.bulkReadOptions).map { row in
                guard let rawID = String(data: row.value, encoding: .utf8) else {
                    throw MetaBrainStoreError.operationFailed(message: "Invalid ID in document path index.")
                }
                return try DocumentID(rawValue: rawID)
            }
        }
        return (exact.map { [$0] } ?? []) + descendants
    }

    private struct CitationReadCache {
        var paths: [DocumentID: DocumentPath?] = [:]
        var parsedTargets: [DocumentID: MarkdownDocument] = [:]
        var checkedTargets: Set<DocumentID> = []
    }

    private func linkOccurrences(_ records: [MarkdownCitation]) async throws -> [DocumentLinkOccurrence] {
        var cache = CitationReadCache()
        var occurrences: [DocumentLinkOccurrence] = []
        for record in records {
            occurrences.append(try await linkOccurrence(record, cache: &cache))
        }
        return occurrences.sorted {
            if $0.sourcePath != $1.sourcePath { return $0.sourcePath < $1.sourcePath }
            return $0.start < $1.start
        }
    }

    private func linkOccurrence(
        _ record: MarkdownCitation,
        cache: inout CitationReadCache
    ) async throws -> DocumentLinkOccurrence {
        if record.link.destination.hasPrefix(EvidenceReference.markdownLinkPrefix) {
            return try await checkEvidenceCitation(record, projected: [:], pruned: []).link
        }
        var targetPath: DocumentPath?
        var status = record.status
        if status == .resolved, let target = record.targetID {
            targetPath = try await citationPath(target, cache: &cache)
            if targetPath == nil {
                status = .unresolved
            } else if let selector = record.destination.selector {
                if cache.checkedTargets.insert(target).inserted,
                   let document = try await documentRecord(id: target)?.document, document.isMarkdown {
                    cache.parsedTargets[target] = MarkdownDocument(body: document.body, includeLinks: false)
                }
                do {
                    if try cache.parsedTargets[target]?.anchor(for: selector) == nil {
                        status = .unresolved
                    }
                } catch DocumentPassageError.ambiguousSelector {
                    status = .ambiguous
                }
            }
        }
        var candidates: [DocumentLinkCandidate] = []
        for id in record.candidates {
            if let path = try await citationPath(id, cache: &cache) {
                candidates.append(DocumentLinkCandidate(documentID: id, path: path))
            }
        }
        return record.occurrence(
            targetPath: targetPath,
            status: status,
            candidates: candidates.sorted { $0.path < $1.path }
        )
    }

    private func citationPath(_ id: DocumentID, cache: inout CitationReadCache) async throws -> DocumentPath? {
        if let cached = cache.paths[id] { return cached }
        let path = try await citationPath(id)
        cache.paths.updateValue(path, forKey: id)
        return path
    }

    private func citationPath(_ id: DocumentID) async throws -> DocumentPath? {
        guard let data = try await rawValue(forKey: MetaBrainKeyspace.citationPath(id)),
              let path = String(data: data, encoding: .utf8) else { return nil }
        return try DocumentPath(path)
    }

    private func ensureCitationIndex() async throws {
        try await citationIndex.prepare { try await self.prepareCitationIndex() }
    }

    private func prepareCitationIndex() async throws {
        let layout = Self.currentCitationLayout
        let current = try await rawValue(forKey: MetaBrainKeyspace.citationLayout)
        if current == layout { return }
        guard current == nil || current == Data([1]) || current == Data([2]) else {
            throw MetaBrainStoreError.operationFailed(message: "Unrecognized Markdown citation index layout.")
        }

        let prefix = MetaBrainKeyspace.prefix(.documentID)
        var catalog: [MarkdownCitationHeader] = []
        var citations: [MarkdownCitation] = []
        var edit = MetaBrainRecordEdit()
        for key in try await scanKeys(withPrefix: prefix) {
            let id = try DocumentID(rawValue: String(key.dropFirst(prefix.count)))
            guard let document = try await documentRecord(id: id)?.document else { continue }
            try updateGraphIndex(from: nil, to: document, in: &edit)
            if current == Data([2]) {
                for citation in try await outgoingCitationRecords(from: id, operation: "upgrade graph index") {
                    if EvidenceReference(markdownDestination: citation.link.destination) != nil {
                        for secondaryKey in citation.secondaryKeys { edit.put(for: secondaryKey) }
                    }
                }
                continue
            }
            let header = MarkdownCitationHeader(id: id, path: document.path)
            catalog.append(header)
            Self.insertCitationHeader(header, in: &edit)
            var parsed = Self.markdownCitations(from: document)
            if current != nil && document.isMarkdown {
                // The body has not changed. Its offsets identify the surviving occurrences,
                // even when the old target moved or was deleted and its path was reused.
                let previous = try await outgoingCitationRecords(from: id, operation: "upgrade Markdown citations")
                var bound: [Int: MarkdownCitation] = [:]
                for citation in previous {
                    edit.remove(citation)
                    if citation.targetID != nil { bound[citation.link.start] = citation }
                }
                for index in parsed.indices {
                    let link = parsed[index].link
                    guard let prior = bound[link.start], prior.sourceVersion == document.currentVersion,
                          prior.link.syntax == link.syntax, prior.link.destination.utf8.elementsEqual(link.destination.utf8),
                          parsed[index].destination.bindableTarget != nil else { continue }
                    parsed[index].targetID = prior.targetID
                    parsed[index].status = prior.status
                }
            }
            citations += parsed
        }

        let resolver = MarkdownCitationCatalog(catalog)
        for citation in citations {
            let resolved = if citation.targetID == nil {
                try await resolveCitation(citation, catalog: resolver)
            } else {
                citation
            }
            try addCitation(resolved, to: &edit)
        }
        edit.put(layout, for: MetaBrainKeyspace.citationLayout)
        try await commit(edit)
    }

    private func operationCitationEdit(for writes: [PreparedDocumentWrite]) async throws -> MetaBrainRecordEdit {
        try await ensureCitationIndex()
        let documents = writes.map { $0.record.document }
        let changedIDs = Set(documents.map(\.id))
        let created = writes.filter { $0.previousRecord == nil }.map { $0.record.document }
        let additions = MarkdownCitationCatalog(created.map { MarkdownCitationHeader(id: $0.id, path: $0.path) })
        var edit = MetaBrainRecordEdit()
        var pendingPrefixes: Set<String> = []
        for document in created {
            Self.insertCitationHeader(MarkdownCitationHeader(id: document.id, path: document.path), in: &edit)
            pendingPrefixes.formUnion(MarkdownDestination.pendingPrefixes(changedBy: document.path))
        }
        var visited: Set<String> = []
        for prefix in pendingPrefixes {
            for citation in try await citationRecords(at: prefix, operation: "resolve Markdown citations")
                where !changedIDs.contains(citation.sourceID) && visited.insert(citation.key).inserted {
                edit.remove(citation)
                try addCitation(try await resolveCitation(citation, additions: additions), to: &edit)
            }
        }

        for write in writes {
            let document = write.record.document
            let old = try await previousCitations(for: write.previousRecord?.document)
            for citation in old { edit.remove(citation) }
            var citations = Self.markdownCitations(from: document)
            MarkdownCitationBindings.preserve(from: old, in: &citations)
            for citation in citations {
                let resolved = if citation.targetID == nil {
                    try await resolveCitation(citation, additions: additions)
                } else {
                    citation
                }
                try addCitation(resolved, to: &edit)
            }
        }
        return edit
    }

    private struct CitationSignature: Hashable {
        let syntax: String
        let destination: Data
        let label: Data?
        let embed: Bool?

        init(_ link: MarkdownLink) {
            syntax = link.syntax.rawValue
            destination = Data(link.destination.utf8)
            label = link.label.map { Data($0.utf8) }
            embed = link.embed
        }
    }

    private struct ReferenceProjection {
        var documents: [DocumentID: StoredDocument] = [:]
        var paths: [DocumentPath: DocumentID] = [:]
        var pruned: Set<String> = []

        func affects(_ reference: EvidenceReference) -> Bool {
            documents[reference.documentID]?.currentVersion == reference.version ||
                pruned.contains(MetaBrainKeyspace.version(id: reference.documentID, sequence: reference.version))
        }

        func affects(_ citation: MarkdownCitation) -> Bool {
            if let ref = EvidenceReference(markdownDestination: citation.link.destination) { return affects(ref) }
            guard let id = citation.targetID, citation.destination.selector != nil else { return false }
            return documents[id] != nil
        }
    }

    private struct OperationReferenceChecks {
        var citations: [OperationCitationCheck] = []
        var references: [ReferenceCheck] = []

        mutating func append(_ reference: ReferenceCheck, legacy: OperationCitationCheck? = nil, previously: ReferenceCheck? = nil) {
            var reference = reference
            if reference.status.isDefect && (previously == nil || previously?.status.isDefect == false) {
                reference.blocksApply = true
            }
            references.append(reference)
            if let legacy { citations.append(legacy) }
        }

        func fingerprint() throws -> String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            return try SHA256.hash(data: encoder.encode(references)).hexString
        }
    }

    private func checkOperationReferences(
        _ prepared: PreparedProjectOperation, project: DocumentPath
    ) async throws -> OperationReferenceChecks {
        let projected = ReferenceProjection(
            documents: Dictionary(uniqueKeysWithValues: prepared.writes.map { ($0.record.document.id, $0.record.document) }),
            paths: Dictionary(uniqueKeysWithValues: prepared.writes.map { ($0.record.document.path, $0.record.document.id) }),
            pruned: Set(prepared.writes.flatMap(\.prunedVersions).map {
                MetaBrainKeyspace.version(id: $0.documentID, sequence: $0.sequence)
            })
        )
        let created = prepared.writes.filter { $0.previousRecord == nil }.map { $0.record.document }
        let additions = MarkdownCitationCatalog(created.map { MarkdownCitationHeader(id: $0.id, path: $0.path) })
        // Legacy stores can be inspected before their first citation-index rebuild.
        var fallbackPaths: [DocumentID: DocumentPath] = [:]
        let catalog: MarkdownCitationCatalog?
        let layout = try await rawValue(forKey: MetaBrainKeyspace.citationLayout)
        if layout == Self.currentCitationLayout || layout == Data([2]) {
            catalog = nil
        } else {
            let prefix = MetaBrainKeyspace.prefix(.documentID)
            for key in try await scanKeys(withPrefix: prefix) {
                let id = try DocumentID(rawValue: String(key.dropFirst(prefix.count)))
                fallbackPaths[id] = try await documentRecord(id: id)?.document.path
            }
            for document in created { fallbackPaths[document.id] = document.path }
            catalog = MarkdownCitationCatalog(fallbackPaths.map { MarkdownCitationHeader(id: $0.key, path: $0.value) })
        }

        var checks = OperationReferenceChecks()
        for write in prepared.writes {
            let source = write.record.document
            let previous = write.previousRecord?.document
            let old = try await previousCitations(for: previous)
            var existing = Dictionary(grouping: previous.map(Self.markdownCitations) ?? [], by: { CitationSignature($0.link) })
                .mapValues(\.count)
            var citations = Self.markdownCitations(from: source)
            MarkdownCitationBindings.preserve(from: old, in: &citations)
            for citation in citations {
                let signature = CitationSignature(citation.link)
                let count = existing[signature, default: 0]
                if count > 0 { existing[signature] = count - 1 }
                let resolved = if citation.targetID == nil {
                    try await resolveCitation(citation, catalog: catalog, additions: additions)
                } else { citation }
                guard count == 0 || projected.affects(resolved) else { continue }
                let result = try await checkMarkdown(resolved, in: source, projected: projected, fallbackPaths: fallbackPaths)
                let baseline = if count > 0 {
                    try await checkMarkdown(resolved, in: source, fallbackPaths: fallbackPaths).reference
                } else { nil as ReferenceCheck? }
                checks.append(result.reference, legacy: result.legacy, previously: baseline)
            }
            let previousFields = Set(previous.map(Self.fieldReferences) ?? [])
            for field in Self.fieldReferences(in: source) {
                let existing = previousFields.contains(field)
                guard !existing || field.evidence.map(projected.affects) == true else { continue }
                let reference = try await checkField(field, in: source, projected: projected)
                let baseline = existing ? try await checkField(field, in: source) : nil
                checks.append(reference, previously: baseline)
            }
        }

        if prepared.writes.contains(where: {
            guard let previous = $0.previousRecord?.document else { return false }
            let current = $0.record.document
            return !previous.body.utf8.elementsEqual(current.body.utf8) ||
                previous.isMarkdown != current.isMarkdown || !$0.prunedVersions.isEmpty
        }) {
            for id in try await lintSourceIDs(under: project) where projected.documents[id] == nil {
                guard let owner = try await documentRecord(id: id)?.document else { continue }
                for record in try await previousCitations(for: owner) where projected.affects(record) {
                    let before = try await checkMarkdown(record, in: owner)
                    let after = try await checkMarkdown(record, in: owner, projected: projected)
                    checks.append(after.reference, legacy: after.legacy, previously: before.reference)
                }
                for field in Self.fieldReferences(in: owner) where field.evidence.map(projected.affects) == true {
                    let before = try await checkField(field, in: owner)
                    checks.append(try await checkField(field, in: owner, projected: projected), previously: before)
                }
            }
        }
        return checks
    }

    private struct FieldReference: Hashable {
        enum Value: Hashable {
            case document(DocumentReference)
            case origin(String)
            case evidence(EvidenceReference)
        }

        let value: Value
        var index: Int? = nil
        var claimID: UUID? = nil

        var evidence: EvidenceReference? {
            if case .evidence(let ref) = value { return ref }
            return nil
        }
    }

    private static func fieldReferences(in source: StoredDocument) -> [FieldReference] {
        var fields = source.references.enumerated().map { FieldReference(value: .document($0.element), index: $0.offset) }
        if let origin = source.sourceCapture?.origin, let separator = origin.firstIndex(of: ":"),
           ["http", "https"].contains(origin[..<separator].lowercased()) {
            fields.append(FieldReference(value: .origin(origin)))
        }
        for claim in source.claims ?? [] {
            fields += claim.evidence.enumerated().map {
                FieldReference(value: .evidence($0.element.ref), index: $0.offset, claimID: claim.id)
            }
        }
        return fields
    }

    private func checkField(
        _ field: FieldReference, in source: StoredDocument, projected: ReferenceProjection = ReferenceProjection()
    ) async throws -> ReferenceCheck {
        let id: DocumentID?
        let destination: String
        switch field.value {
        case .origin(let url):
            return Self.externalCheck(url, in: source, location: .captureOrigin)
        case .evidence(let ref):
            return try await evidenceCheck(ref, in: source, location: .claimEvidence, index: field.index,
                                           claimID: field.claimID, projected: projected)
        case .document(.externalURL(let url)):
            return Self.externalCheck(url.absoluteString, in: source, location: .documentReference, index: field.index)
        case .document(.documentID(let value)):
            id = value
            destination = value.rawValue
        case .document(.path(let path)):
            id = if let staged = projected.paths[path] { staged } else { try await documentID(forPath: path) }
            destination = path.rawValue
        }
        let target = try await referenceTarget(id, projected: projected)
        return ReferenceCheck(source: source, location: .documentReference, index: field.index, kind: .storeDocument,
                              destination: destination, status: target == nil ? .missingDocument : .resolved,
                              target: target, targetID: id)
    }

    private static func externalCheck(
        _ url: String, in source: StoredDocument, location: ReferenceLocation, range: Range<Int>? = nil, index: Int? = nil
    ) -> ReferenceCheck {
        let (destination, status) = ExternalReference.classify(url)
        return ReferenceCheck(source: source, location: location, range: range, index: index,
                              kind: .externalURL, destination: destination, status: status)
    }

    private func referenceTarget(_ id: DocumentID?, projected: ReferenceProjection) async throws -> StoredDocument? {
        guard let id else { return nil }
        if let staged = projected.documents[id] { return staged }
        return try await documentRecord(id: id)?.document
    }

    private func checkMarkdown(
        _ citation: MarkdownCitation, in source: StoredDocument, projected: ReferenceProjection = ReferenceProjection(),
        fallbackPaths: [DocumentID: DocumentPath] = [:]
    ) async throws -> (reference: ReferenceCheck, legacy: OperationCitationCheck?) {
        let destination = citation.link.destination
        let range = citation.link.start..<citation.link.end
        if destination.hasPrefix(EvidenceReference.markdownLinkPrefix) {
            guard let ref = EvidenceReference(markdownDestination: destination) else {
                let invalid = ReferenceCheck(source: source, location: .markdown, range: range, kind: .retainedEvidence,
                                             destination: destination, status: .invalidReference)
                return (invalid, Self.legacyCheck(citation, reference: invalid))
            }
            let check = try await evidenceCheck(ref, in: source, location: .markdown, range: range, projected: projected)
            return (check, Self.legacyCheck(citation, reference: check))
        }
        if citation.destination.isExternal {
            return (Self.externalCheck(destination, in: source, location: .markdown, range: range), nil)
        }
        let target = try await referenceTarget(citation.targetID, projected: projected)
        var candidates: [DocumentLinkCandidate] = []
        for id in citation.candidates {
            let path = if let staged = projected.documents[id]?.path ?? fallbackPaths[id] { staged } else { try await citationPath(id) }
            if let path { candidates.append(DocumentLinkCandidate(documentID: id, path: path)) }
        }
        candidates.sort { $0.path < $1.path }
        let selector = citation.destination.selector
        let (status, passage) = if let target {
            Self.passageStatus(target, selector: selector)
        } else {
            (candidates.isEmpty ? ReferenceStatus.missingDocument : .ambiguousDocument, nil as DocumentPassage?)
        }
        let reference = ReferenceCheck(source: source, location: .markdown, range: range,
                                       kind: selector == nil ? .storeDocument : .storePassage,
                                       destination: destination, status: status, target: target, targetID: citation.targetID,
                                       candidates: candidates, passage: passage)
        return (reference, Self.legacyCheck(citation, reference: reference))
    }

    private func evidenceCheck(
        _ ref: EvidenceReference, in source: StoredDocument, location: ReferenceLocation, range: Range<Int>? = nil,
        index: Int? = nil, claimID: UUID? = nil, projected: ReferenceProjection
    ) async throws -> ReferenceCheck {
        let target = try await claimEvidence(ref, projected: projected.documents, pruned: projected.pruned).retained
        let (status, passage) = if let target {
            Self.passageStatus(target, selector: ref.passageSelector)
        } else {
            (ReferenceStatus.unavailableRevision, nil as DocumentPassage?)
        }
        return ReferenceCheck(source: source, location: location, range: range, index: index, claimID: claimID,
                              kind: .retainedEvidence, destination: ref.rawValue, status: status, target: target,
                              targetID: ref.documentID, targetVersion: ref.version, passage: passage)
    }

    private static func passageStatus(
        _ target: StoredDocument, selector: DocumentPassageSelector?
    ) -> (ReferenceStatus, DocumentPassage?) {
        guard let selector else { return (.resolved, nil) }
        do {
            guard let passage = try passage(in: target, selector: selector) else { return (.missingAnchor, nil) }
            return (.resolved, passage)
        } catch DocumentPassageError.ambiguousSelector {
            return (.ambiguousAnchor, nil)
        } catch {
            return (.invalidRange, nil)
        }
    }

    private static func legacyCheck(_ citation: MarkdownCitation, reference: ReferenceCheck) -> OperationCitationCheck {
        var citation = citation
        citation.targetID = reference.targetID
        let status: DocumentLinkStatus = switch reference.status {
        case .resolved: .resolved
        case .ambiguousAnchor, .ambiguousDocument: .ambiguous
        default: .unresolved
        }
        return OperationCitationCheck(
            link: citation.occurrence(targetPath: reference.targetPath, status: status, candidates: reference.candidates),
            passage: reference.passage
        )
    }

    private func checkEvidenceCitation(
        _ citation: MarkdownCitation, projected: [DocumentID: StoredDocument], pruned: Set<String>
    ) async throws -> OperationCitationCheck {
        guard let reference = EvidenceReference(markdownDestination: citation.link.destination) else {
            return Self.checkCitation(citation, target: nil, selector: nil)
        }
        let target = try await claimEvidence(reference, projected: projected, pruned: pruned).retained
        let selector = reference.passageSelector
        var bound = citation
        bound.targetID = reference.documentID
        return Self.checkCitation(bound, target: target, selector: selector)
    }

    private static func checkCitation(
        _ citation: MarkdownCitation, target: StoredDocument?, selector: DocumentPassageSelector?,
        candidates: [DocumentLinkCandidate] = []
    ) -> OperationCitationCheck {
        let status: DocumentLinkStatus
        let passage: DocumentPassage?
        if let target {
            let result = passageStatus(target, selector: selector)
            passage = result.1
            status = result.0 == .resolved ? .resolved : (result.0 == .ambiguousAnchor ? .ambiguous : .unresolved)
        } else {
            passage = nil
            status = candidates.isEmpty ? .unresolved : .ambiguous
        }
        return OperationCitationCheck(
            link: citation.occurrence(targetPath: target?.path, status: status, candidates: candidates), passage: passage
        )
    }

    private func previousCitations(for document: StoredDocument?) async throws -> [MarkdownCitation] {
        guard let document, document.isMarkdown else { return [] }
        return try await outgoingCitationRecords(from: document.id, operation: "update Markdown citations")
    }

    private func citationEdit(
        replacing previous: StoredDocument?,
        with next: StoredDocument?
    ) async throws -> MetaBrainRecordEdit {
        try await ensureCitationIndex()
        guard let id = next?.id ?? previous?.id else { return MetaBrainRecordEdit() }
        let old = try await previousCitations(for: previous)
        var edit = MetaBrainRecordEdit()
        for citation in old {
            edit.remove(citation)
        }
        if previous?.path != next?.path {
            if let previous {
                edit.remove(MetaBrainKeyspace.citationPath(id))
                edit.remove(Self.citationNameKey(previous.path, id: id))
            }
            if let next {
                Self.insertCitationHeader(MarkdownCitationHeader(id: id, path: next.path), in: &edit)
            }
            var prefixes: Set<String> = []
            if let previous { prefixes.formUnion(MarkdownDestination.pendingPrefixes(changedBy: previous.path)) }
            if let next { prefixes.formUnion(MarkdownDestination.pendingPrefixes(changedBy: next.path)) }
            var visited = Set<String>()
            for prefix in prefixes {
                for citation in try await citationRecords(at: prefix, operation: "resolve Markdown citations")
                    where citation.sourceID != id && visited.insert(citation.key).inserted {
                    let resolved = try await resolveCitation(citation, replacing: previous?.path, with: next?.path, id: id)
                    edit.remove(citation)
                    try addCitation(resolved, to: &edit)
                }
            }
        }

        if let next {
            var citations = Self.markdownCitations(from: next)
            MarkdownCitationBindings.preserve(from: old, in: &citations)
            for citation in citations {
                let resolved = if citation.targetID == nil {
                    try await resolveCitation(citation, replacing: previous?.path, with: next.path, id: id)
                } else {
                    citation
                }
                try addCitation(resolved, to: &edit)
            }
        } else {
            let prefix = MetaBrainKeyspace.citationInPrefix(id)
            for var citation in try await citationRecords(at: prefix, operation: "delete Markdown citations")
                where citation.sourceID != id {
                edit.remove(citation)
                citation.status = .unresolved
                try addCitation(citation, to: &edit)
            }
        }
        return edit
    }

    private static func markdownCitations(from document: StoredDocument) -> [MarkdownCitation] {
        guard document.isMarkdown else { return [] }
        return MarkdownDocument(body: document.body).links.map {
            MarkdownCitation(
                sourceID: document.id,
                sourcePath: document.path,
                sourceVersion: document.currentVersion,
                link: $0,
                status: .unresolved
            )
        }
    }

    private static func insertCitationHeader(_ header: MarkdownCitationHeader, in edit: inout MetaBrainRecordEdit) {
        edit.put(Data(header.path.rawValue.utf8), for: MetaBrainKeyspace.citationPath(header.id))
        edit.put(for: citationNameKey(header.path, id: header.id))
    }

    private static func citationNameKey(_ path: DocumentPath, id: DocumentID) -> String {
        MetaBrainKeyspace.citationNamePrefix(MarkdownDestination.wikiName(path.name)) + id.rawValue
    }

    private func addCitation(_ citation: MarkdownCitation, to edit: inout MetaBrainRecordEdit) throws {
        edit.put(try compressedData(citation), for: citation.key)
        for key in citation.secondaryKeys { edit.put(for: key) }
    }

    private func resolveCitation(
        _ citation: MarkdownCitation,
        replacing oldPath: DocumentPath? = nil,
        with newPath: DocumentPath? = nil,
        id: DocumentID? = nil,
        catalog: MarkdownCitationCatalog? = nil,
        additions: MarkdownCitationCatalog? = nil
    ) async throws -> MarkdownCitation {
        var citation = citation
        citation.candidates = []
        let destination = citation.destination
        if destination.isExternal {
            citation.status = .external
            return citation
        }
        if destination.isSelfLink {
            citation.targetID = citation.sourceID
        }
        for path in destination.paths where citation.targetID == nil {
            if let catalog {
                citation.targetID = catalog.id(for: path)
            } else if let addedID = additions?.id(for: path) {
                citation.targetID = addedID
            } else if path == newPath {
                citation.targetID = id
            } else if path != oldPath {
                citation.targetID = try await documentID(forPath: path)
            }
        }
        if citation.targetID == nil, let name = destination.name {
            var matches: Set<DocumentID>
            if let catalog {
                matches = catalog.ids(named: name)
            } else {
                let prefix = MetaBrainKeyspace.citationNamePrefix(name)
                matches = try await Set(scanKeys(withPrefix: prefix).map { key in
                    try DocumentID(rawValue: String(key.dropFirst(prefix.count)))
                })
                if let additions { matches.formUnion(additions.ids(named: name)) }
                if let id, let oldPath, MarkdownDestination.wikiName(oldPath.name).utf8.elementsEqual(name.utf8) {
                    matches.remove(id)
                }
                if let id, let newPath, MarkdownDestination.wikiName(newPath.name).utf8.elementsEqual(name.utf8) {
                    matches.insert(id)
                }
            }
            if matches.count == 1 {
                citation.targetID = matches.first
            } else if matches.count > 1 {
                citation.candidates = matches.sorted()
            }
        }
        if citation.targetID != nil {
            citation.status = .resolved
        } else {
            citation.status = citation.candidates.isEmpty ? .unresolved : .ambiguous
        }
        return citation
    }

    private func outgoingCitationRecords(
        from id: DocumentID,
        operation: String? = nil
    ) async throws -> [MarkdownCitation] {
        let prefix = MetaBrainKeyspace.citationOutPrefix(id)
        return try await Self.mapLevelDBErrors(path: url.path) {
            let records = try await currentRecords()
            return try await records.scanEncodedPrefix(Data(prefix.utf8), readOptions: Self.bulkReadOptions).map { row in
                let decoded = try decodeCompressedRecord(row.value, as: MarkdownCitation.self)
                if let operation { try decoded.requireCurrentSchemaVersion(operation: operation) }
                return decoded.payload
            }
        }
    }

    private func citationRecords(at prefix: String, operation: String? = nil) async throws -> [MarkdownCitation] {
        var citations: [MarkdownCitation] = []
        for key in try await scanKeys(withPrefix: prefix) {
            let occurrence = try Self.citationOccurrenceKey(key, prefix: prefix)
            let outbound = MetaBrainKeyspace.citationOutPrefix(occurrence.source) + occurrence.start
            if let decoded = try await compressedStoredRecord(forKey: outbound, as: MarkdownCitation.self) {
                if let operation { try decoded.requireCurrentSchemaVersion(operation: operation) }
                citations.append(decoded.payload)
            }
        }
        return citations
    }

    private static func citationOccurrenceKey(_ key: String, prefix: String) throws -> (source: DocumentID, start: String) {
        let parts = key.dropFirst(prefix.count).split(separator: "/", maxSplits: 1)
        guard parts.count == 2, let start = Int(parts[1]), start >= 0 else {
            throw MetaBrainStoreError.operationFailed(message: "Invalid Markdown citation occurrence key.")
        }
        return (try DocumentID(rawValue: String(parts[0])), String(parts[1]))
    }
}

private struct SourceBlobManifest: Codable, Equatable, Sendable {
    let blob: SourceBlob
    let chunks: [String]
}

private actor LastSourceManifest {
    private var manifest: SourceBlobManifest?

    func matching(_ blob: SourceBlob) -> SourceBlobManifest? {
        guard let manifest, manifest.blob == blob else { return nil }
        return manifest
    }

    func remember(_ manifest: SourceBlobManifest) {
        self.manifest = manifest
    }

    func invalidate(key: String) {
        if let manifest, key == MetaBrainKeyspace.sourceBlob(manifest.blob.sha256) {
            self.manifest = nil
        }
    }
}

extension MetaBrainStore {
    /// Stores one immutable upload chunk and returns its SHA-256 identifier.
    public func stageSourceChunk(_ bytes: Data) async throws -> String {
        guard (1...SourceBlob.chunkSize).contains(bytes.count) else {
            throw ProjectOperationError.invalid("A source chunk must contain 1 through \(SourceBlob.chunkSize) bytes.")
        }
        let digest = SHA256.hash(data: bytes).hexString
        return try await writes.run {
            let key = MetaBrainKeyspace.sourceChunk(digest)
            if let existing = try await self.rawValue(forKey: key) {
                guard existing == bytes else {
                    throw MetaBrainStoreError.operationFailed(message: "Stored source chunk differs from its digest.")
                }
            } else {
                var edit = MetaBrainRecordEdit()
                edit.put(bytes, for: key)
                try await self.commit(edit, writeOptions: .init(sync: true))
            }
            return digest
        }
    }

    /// Verifies the original bytes in order and stores their immutable manifest.
    public func finishSourceBlob(chunks: [String]) async throws -> SourceBlob {
        var hasher = SHA256()
        var finalChunkSize = 0
        for (index, digest) in chunks.enumerated() {
            try Task.checkCancellation()
            let bytes = try await verifiedSourceChunk(digest)
            guard (1...SourceBlob.chunkSize).contains(bytes.count),
                  index == chunks.count - 1 || bytes.count == SourceBlob.chunkSize else {
                throw ProjectOperationError.invalid("Only the last source chunk can be shorter than \(SourceBlob.chunkSize) bytes.")
            }
            finalChunkSize = bytes.count
            hasher.update(data: bytes)
        }

        let byteCount = try SourceBlob.verifiedByteCount(chunkCount: chunks.count, finalChunkSize: finalChunkSize)
        let blob = SourceBlob(sha256: hasher.finalize().hexString, byteCount: byteCount)
        let manifest = SourceBlobManifest(blob: blob, chunks: chunks)
        return try await writes.run {
            let key = MetaBrainKeyspace.sourceBlob(blob.sha256)
            if let existing = try await self.compressedStoredRecord(forKey: key, as: SourceBlobManifest.self) {
                try existing.requireCurrentSchemaVersion(operation: "reuse verified source manifest")
                guard existing.payload == manifest else {
                    throw MetaBrainStoreError.operationFailed(message: "Stored source manifest differs from the verified original.")
                }
            } else {
                var edit = MetaBrainRecordEdit()
                edit.put(try self.compressedData(manifest), for: key)
                try await self.commit(edit, writeOptions: .init(sync: true))
            }
            return blob
        }
    }

    /// Resolves original source metadata through a current or retained document revision.
    public func sourceDescriptor(
        _ reference: DocumentReference,
        version: UInt64? = nil
    ) async throws -> SourceDescriptor {
        try await writes.run {
            try await self.resolveSourceDescriptor(reference, version: version)
        }
    }

    /// Reads one verified original source chunk through an explicit document revision.
    public func sourceChunk(_ reference: DocumentReference, version: UInt64, index: Int) async throws -> Data {
        try await writes.run {
            let descriptor = try await self.resolveSourceDescriptor(reference, version: version)
            let blob = descriptor.capture.blob
            let manifest: SourceBlobManifest
            if let cached = await self.sourceManifests.matching(blob) {
                manifest = cached
            } else {
                manifest = try await self.sourceManifest(for: blob)
                await self.sourceManifests.remember(manifest)
            }
            guard manifest.chunks.indices.contains(index) else {
                throw ProjectOperationError.invalid("Source chunk index \(index) is out of range.")
            }
            let data = try await self.verifiedSourceChunk(manifest.chunks[index])
            let expected = min(SourceBlob.chunkSize, manifest.blob.byteCount - index * SourceBlob.chunkSize)
            guard data.count == expected else {
                throw MetaBrainStoreError.operationFailed(message: "Stored source chunk length disagrees with the manifest.")
            }
            return data
        }
    }

    private func resolveSourceDescriptor(
        _ reference: DocumentReference,
        version: UInt64?
    ) async throws -> SourceDescriptor {
        let document: StoredDocument
        if let version {
            guard let revision = try await retainedDocument(reference, version: version) else {
                throw MetaBrainStoreError.documentVersionNotFound(reference: Self.referenceDescription(reference), version: version)
            }
            document = revision
        } else {
            guard let id = try await documentID(for: reference),
                  let current = try await documentRecord(id: id)?.document else {
                throw MetaBrainStoreError.documentNotFound(Self.referenceDescription(reference))
            }
            document = current
        }

        guard let capture = document.sourceCapture else {
            throw ProjectOperationError.invalid("Document \(document.path) at version \(document.currentVersion) has no original source.")
        }
        return SourceDescriptor(documentID: document.id, version: document.currentVersion, capture: capture)
    }

    private func validateSourceCapture(_ capture: SourceCapture?) async throws {
        guard let capture else { return }
        try capture.validate()
        _ = try await sourceManifest(for: capture.blob)
    }

    private func sourceManifest(for blob: SourceBlob) async throws -> SourceBlobManifest {
        try blob.validate()
        guard let manifest = try await compressedStoredRecord(
                  forKey: MetaBrainKeyspace.sourceBlob(blob.sha256), as: SourceBlobManifest.self
              ), manifest.payload.blob == blob else {
            throw ProjectOperationError.invalid("The original source is missing or its byte count does not match the verified manifest.")
        }
        try manifest.requireCurrentSchemaVersion(operation: "read verified source manifest")
        guard manifest.payload.chunks.count == blob.chunkCount else {
            throw MetaBrainStoreError.operationFailed(message: "Source manifest has an invalid chunk count.")
        }
        return manifest.payload
    }

    private func verifiedSourceChunk(_ digest: String) async throws -> Data {
        guard SourceBlob.isDigest(digest),
              let bytes = try await rawValue(forKey: MetaBrainKeyspace.sourceChunk(digest)) else {
            throw ProjectOperationError.invalid("A requested source chunk is invalid or missing.")
        }
        guard SHA256.hash(data: bytes).hexString == digest else {
            throw MetaBrainStoreError.operationFailed(message: "Stored source chunk differs from its digest.")
        }
        return bytes
    }
}

extension MetaBrainStore {
    /// Reads a bounded view of current document relationships without counting document reads.
    /// Older stores prepare the derived graph index on their first citation operation.
    public func graph(_ query: DocumentGraphQuery) async throws -> DocumentGraph {
        try await writes.run {
            try await self.ensureCitationIndex()
            return try await self.buildGraph(query)
        }
    }

    private func updateGraphIndex(
        from previous: StoredDocument?, to document: StoredDocument?, in edit: inout MetaBrainRecordEdit
    ) throws {
        if let previous {
            for target in DocumentGraphRecord(previous).evidenceSources {
                edit.remove(MetaBrainKeyspace.graphClaimInPrefix(target) + previous.id.rawValue)
            }
            edit.remove(MetaBrainKeyspace.graphDocument(previous.id))
        }
        if let document {
            let record = DocumentGraphRecord(document)
            edit.put(try compressedData(record), for: MetaBrainKeyspace.graphDocument(document.id))
            for target in record.evidenceSources {
                edit.put(for: MetaBrainKeyspace.graphClaimInPrefix(target) + document.id.rawValue)
            }
        }
    }

    private func graphRecord(_ id: DocumentID) async throws -> DocumentGraphRecord? {
        try await compressedStoredRecord(forKey: MetaBrainKeyspace.graphDocument(id), as: DocumentGraphRecord.self)?.payload
    }

    private func graphNode(_ id: DocumentID) async throws -> DocumentGraphNode? {
        guard let path = try await citationPath(id) else { return nil }
        return DocumentGraphNode(id: id, path: path, title: try await graphRecord(id)?.title)
    }

    private func graphIDs(at prefix: String) async throws -> [DocumentID] {
        try await scanKeys(withPrefix: prefix).map {
            try DocumentID(rawValue: String($0.dropFirst(prefix.count)))
        }
    }

    private func graphCitation(
        _ record: MarkdownCitation, cache: inout CitationReadCache
    ) async throws -> (DocumentLinkOccurrence, DocumentID?) {
        if record.link.destination.hasPrefix(EvidenceReference.markdownLinkPrefix) {
            // The relationship survives pruning. Inspect the retained passage only on demand.
            let target = EvidenceReference(markdownDestination: record.link.destination)?.documentID
            let path: DocumentPath?
            if let target {
                path = try await citationPath(target, cache: &cache)
            } else {
                path = nil
            }
            var occurrence = record
            occurrence.targetID = target
            let link = occurrence.occurrence(targetPath: path, status: path == nil ? .unresolved : .resolved, candidates: [])
            return (link, path == nil ? nil : target)
        }
        let link = try await linkOccurrence(record, cache: &cache)
        return (link, link.status == .resolved ? link.targetID : nil)
    }

    private func graphNeighbors(
        _ id: DocumentID, includeEvidence: Bool, cache: inout CitationReadCache
    ) async throws -> Set<DocumentID> {
        var ids = Set(try await nativeOutboundReferences(from: id))
        ids.formUnion(try await graphIDs(at: MetaBrainKeyspace.inboundReferencePrefix(targetID: id)))
        for citation in try await outgoingCitationRecords(from: id) {
            if let target = try await graphCitation(citation, cache: &cache).1 { ids.insert(target) }
        }
        let incoming = try await citationRecords(at: MetaBrainKeyspace.citationInPrefix(id))
        for citation in incoming {
            if try await graphCitation(citation, cache: &cache).1 != nil { ids.insert(citation.sourceID) }
        }
        let retained = MetaBrainKeyspace.retainedCitationInPrefix(id)
        for key in try await scanKeys(withPrefix: retained) {
            ids.insert(try Self.citationOccurrenceKey(key, prefix: retained).source)
        }
        if includeEvidence {
            ids.formUnion(try await graphRecord(id)?.evidenceSources ?? [])
            ids.formUnion(try await graphIDs(at: MetaBrainKeyspace.graphClaimInPrefix(id)))
        }
        ids.remove(id)
        return ids
    }

    private func buildGraph(_ query: DocumentGraphQuery) async throws -> DocumentGraph {
        var graph = DocumentGraphBuilder()
        var cache = CitationReadCache()
        switch query.scope {
        case .note(let id, let depth):
            guard (1...2).contains(depth) else {
                throw ProjectOperationError.invalid("Graph depth must be 1 or 2.")
            }
            guard let center = try await graphNode(id) else {
                throw MetaBrainStoreError.documentNotFound(id.rawValue)
            }
            _ = graph.add(center)
            var level = [id]
            for _ in 0..<depth {
                var next: [DocumentID] = []
                for id in level {
                    try Task.checkCancellation()
                    let neighbors = try await graphNeighbors(id, includeEvidence: query.includeEvidence, cache: &cache)
                    for neighbor in neighbors.sorted() where !graph.nodeIDs.contains(neighbor) {
                        guard let node = try await graphNode(neighbor) else { continue }
                        guard graph.add(node) else { break }
                        next.append(neighbor)
                    }
                    if graph.truncated { break }
                }
                if graph.truncated || next.isEmpty { break }
                level = next
            }
        case .folder(let path):
            let ids = try await lintSourceIDs(under: path)
            let filter = query.filter.trimmingCharacters(in: .whitespacesAndNewlines)
            var matches = Set(ids)
            if !filter.isEmpty {
                for id in ids {
                    try Task.checkCancellation()
                    guard let node = try await graphNode(id),
                          node.path.rawValue.localizedCaseInsensitiveContains(filter)
                          || node.title?.localizedCaseInsensitiveContains(filter) == true else {
                        matches.remove(id)
                        continue
                    }
                }
            }
            for id in ids where matches.contains(id) {
                try Task.checkCancellation()
                if !query.includeUnlinked {
                    let neighbors = try await graphNeighbors(id, includeEvidence: query.includeEvidence, cache: &cache)
                    if neighbors.isDisjoint(with: matches) { continue }
                }
                if let node = try await graphNode(id), !graph.add(node) { break }
            }
        }

        for node in graph.nodes {
            try Task.checkCancellation()
            for target in try await nativeOutboundReferences(from: node.id) where graph.nodeIDs.contains(target) {
                graph.connect(.init(source: node.id, target: target, relationship: .reference))
            }
            for citation in try await outgoingCitationRecords(from: node.id) {
                guard citation.status != .external
                        || citation.link.destination.hasPrefix(EvidenceReference.markdownLinkPrefix) else { continue }
                let (link, target) = try await graphCitation(citation, cache: &cache)
                if let target {
                    if graph.nodeIDs.contains(target) {
                        graph.connect(.init(source: node.id, target: target, relationship: .markdown), occurrence: .markdown(link))
                    }
                } else {
                    graph.diagnose(link)
                }
            }
            if query.includeEvidence {
                for claim in try await graphRecord(node.id)?.claims ?? [] {
                    for evidence in claim.evidence where graph.nodeIDs.contains(evidence.sourceID) {
                        let kind: DocumentGraphRelationship = evidence.relation == .supports ? .supports : .contradicts
                        let occurrence = DocumentGraphEvidence(claimID: claim.id, claim: claim.text, state: claim.state, ref: evidence.ref)
                        graph.connect(.init(source: node.id, target: evidence.sourceID, relationship: kind), occurrence: .evidence(occurrence))
                    }
                }
            }
        }
        return graph.result
    }
}

extension MetaBrainStore {
    private func scopedReceipt(_ id: UUID, project: DocumentPath) async throws -> OperationReceipt {
        guard project.rawValue != "/", try DocumentPath(project.rawValue) == project,
              let record = try await compressedStoredRecord(forKey: MetaBrainKeyspace.operationReceipt(id), as: OperationReceipt.self)
        else { throw ProjectOperationError.invalid("No such operation in the selected project.") }
        try record.requireCurrentSchemaVersion(operation: "review project operation")
        let receipt = record.payload
        // Legacy receipts lack a project. A wiki's own UUID log identifies its original root.
        guard receipt.belongs(to: project) else {
            throw ProjectOperationError.invalid("Cannot establish the operation's project identity.")
        }
        return receipt
    }

    /// Lists receipts with established project scope in commit order. Legacy wiki records sort first.
    public func operationHistory(project: DocumentPath) async throws -> [OperationReceipt] {
        try await writes.run {
            var receipts: [OperationReceipt] = []
            for key in try await self.scanKeys(withPrefix: "op/receipt/") {
                if let receipt = try await self.compressedRecord(forKey: key, as: OperationReceipt.self),
                   receipt.belongs(to: project) {
                    receipts.append(receipt)
                }
            }
            return receipts.sorted {
                ($0.committedAt ?? .distantPast, $0.operationID.uuidString) < ($1.committedAt ?? .distantPast, $1.operationID.uuidString)
            }
        }
    }

    /// Loads retained before/after snapshots by stable ID and compares their bodies.
    public func reviewOperation(_ selection: OperationSelection) async throws -> OperationReview {
        try await writes.run {
            let receipt = try await self.scopedReceipt(selection.operationID, project: selection.project)
            var changes: [OperationRevisionChange] = []
            for r in receipt.results {
                let beforeVersion = r.status == .unchanged ? r.version : r.version - 1
                let ref = DocumentReference.documentID(r.documentID)
                let before = beforeVersion == 0 ? nil : try await self.retainedDocument(ref, version: beforeVersion)
                let after = try await self.retainedDocument(ref, version: r.version)
                let current = try await self.documentRecord(id: r.documentID)?.document
                let scoped = current.flatMap { $0.path.rawValue.utf8.starts(with: (selection.project.rawValue + "/").utf8) ? $0 : nil }
                let edits = (before != nil || beforeVersion == 0) && after != nil
                    ? RevisionTextEdit.diff(before?.body ?? "", after!.body) : []
                changes.append(OperationRevisionChange(result: r, beforeVersion: beforeVersion, before: before,
                                                       after: after, current: scoped, edits: edits))
            }
            let key = "op/undo/" + selection.operationID.uuidString.lowercased()
            let corrected = try await self.rawValue(forKey: key).flatMap { UUID(uuidString: String(decoding: $0, as: UTF8.self)) }
            return OperationReview(receipt: receipt, correctedBy: corrected, changes: changes)
        }
    }

    /// Prepares a compensating operation. Applying it uses the usual version and citation guards.
    public func previewUndo(_ selection: OperationSelection) async throws -> OperationPreview {
        let review = try await reviewOperation(selection)
        if let prior = review.correctedBy {
            throw ProjectOperationError.conflict("Already corrected by operation \(prior.uuidString).")
        }
        let root = selection.project.rawValue
        let logPrefix = root + "/_wiki/operations/"
        let recentPath = try DocumentPath(root + "/_wiki/recent.md")
        let wiki = review.changes.contains { $0.result.path.rawValue.hasPrefix(logPrefix) }
        var docs: [DocumentInput] = []
        var expected: [OperationTarget] = []
        let id = UUID()
        let recordPath = try DocumentPath(logPrefix + id.uuidString.lowercased() + ".md")
        for change in review.changes where change.result.status != .unchanged {
            let path = change.result.path
            if path.rawValue.hasPrefix(logPrefix) || (wiki && path == recentPath) { continue }
            let input = try change.inverse()
            docs.append(input)
            expected.append(OperationTarget(path: input.path, documentID: change.result.documentID, version: change.current!.currentVersion))
        }
        if wiki {
            let original = selection.operationID.uuidString.lowercased()
            let body = "# Undo wiki operation\n\nCorrected operation \(original).\n"
            docs.append(DocumentInput(path: recordPath, body: body, metadata: ["wiki-operation": "undo", "undoes": original]))
            expected.append(OperationTarget(path: recordPath, documentID: nil, version: 0))
            if let recent = try await getDocument(.path(recentPath), trackingRead: false) {
                docs.append(DocumentInput(path: recentPath, title: recent.title, body: recent.body + "\n- [[\(recordPath)|Undo \(original)]]\n",
                                          tags: recent.tags, metadata: recent.metadata, references: recent.references))
                expected.append(OperationTarget(path: recentPath, documentID: recent.id, version: recent.currentVersion))
            }
        }
        let undo = ProjectOperation(operationID: id, project: selection.project, documents: docs, undoes: selection.operationID)
        let preview = try await inspectOperation(undo, checkCitations: true)
        guard expected == preview.targets else { throw ProjectOperationError.conflict("Documents changed while preparing undo.") }
        return preview
    }
}

extension MetaBrainStore {
    /// Compares the project's current path and revision inventory with a previous consistent read.
    public func wikiChanges(_ query: WikiChangeQuery) async throws -> WikiChangeReport {
        try await writes.run {
            let identity = try self.operationStoreIdentity.get()
            let project = query.project
            guard project.rawValue != "/", try DocumentPath(project.rawValue) == project else {
                throw ProjectOperationError.invalid("Select a normalized project below /.")
            }
            var prior: [DocumentID: WikiPageRevision] = [:]
            if let checkpoint = query.since {
                guard checkpoint.project == project, checkpoint.storeIdentity == identity else {
                    throw ProjectOperationError.invalid("Checkpoint belongs to another store or project.")
                }
                for page in checkpoint.pages {
                    guard page.path.rawValue.utf8.starts(with: (project.rawValue + "/").utf8),
                          prior.updateValue(page, forKey: page.documentID) == nil else {
                        throw ProjectOperationError.invalid("Invalid checkpoint page.")
                    }
                }
            }
            let admin = project.rawValue + "/_wiki/"
            let index = try DocumentPath(project.rawValue + "/index.md")
            let guide = try DocumentPath(project.rawValue + "/AGENTS.md")
            func managed(_ path: DocumentPath) -> Bool {
                path != project && path != index && path != guide && !path.rawValue.utf8.starts(with: admin.utf8)
            }
            if let id = query.completed {
                for r in try await self.scopedReceipt(id, project: project).results where managed(r.path) {
                    prior[r.documentID] = WikiPageRevision(documentID: r.documentID, path: r.path, version: r.version)
                }
            }
            try await self.ensureCitationIndex()
            let catalogID = try await self.documentID(forPath: index)
            var catalog: Set<DocumentID> = []
            if let catalogID {
                catalog = Set(try await self.outboundReferences(from: catalogID))
            }
            var documents: [StoredDocument] = []
            var retention: [String: VersionRetentionPolicy] = [:]
            for entry in try await self.listDirectory(path: project, recursive: true) where managed(entry.path) {
                if let id = entry.documentID, let record = try await self.documentRecord(id: id) {
                    documents.append(record.document)
                    retention[record.document.path.rawValue] = record.retention
                }
            }
            documents.sort { $0.path < $1.path }
            let pages = documents.map { WikiPageRevision(documentID: $0.id, path: $0.path, version: $0.currentVersion) }
            let paths = Dictionary(uniqueKeysWithValues: pages.map { ($0.documentID, $0.path) })
            var changes: [WikiPageChange] = []
            for page in pages {
                let previous = prior.removeValue(forKey: page.documentID)
                if previous == page { continue }
                var affected = Set(try await self.inboundReferences(to: page.documentID))
                affected.formUnion(try await self.graphIDs(at: MetaBrainKeyspace.graphClaimInPrefix(page.documentID)))
                changes.append(WikiPageChange(before: previous, after: page, citingPages: affected.compactMap { paths[$0] }.sorted()))
            }
            for removed in prior.values.sorted(by: { $0.path < $1.path }) {
                changes.append(WikiPageChange(before: removed, after: nil, citingPages: []))
            }
            let missing = documents.filter { $0.isMarkdown && $0.metadata["wiki-status"] != "retired" && !catalog.contains($0.id) }
            let checkpoint = WikiCheckpoint(storeIdentity: identity, project: project, pages: pages)
            return WikiChangeReport(checkpoint: checkpoint, changes: changes, missingFromCatalog: missing.map(\.path), retention: retention)
        }
    }
}
