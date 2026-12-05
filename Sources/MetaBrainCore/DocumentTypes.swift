import Foundation

public struct DocumentID: Codable, Hashable, Sendable, Comparable, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) throws {
        let normalized = rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard Self.isValid(normalized) else {
            throw MetaBrainDomainError.invalidDocumentID(rawValue)
        }

        self.rawValue = normalized
    }

    public static func generate() -> DocumentID {
        try! DocumentID(rawValue: UUID().uuidString.lowercased())
    }

    public var description: String {
        rawValue
    }

    public static func < (lhs: DocumentID, rhs: DocumentID) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    private static func isValid(_ value: String) -> Bool {
        guard !value.isEmpty else {
            return false
        }

        return value.unicodeScalars.allSatisfy { scalar in
            scalar == "-" || scalar == "_" ||
                (scalar.value >= 48 && scalar.value <= 57) ||
                (scalar.value >= 97 && scalar.value <= 122)
        }
    }
}

/// A normalized virtual path whose spelling is compared as UTF-8, matching the durable store keys.
public struct DocumentPath: Codable, Hashable, Sendable, Comparable, CustomStringConvertible {
    public let rawValue: String

    public init(_ value: String) throws {
        rawValue = try Self.normalized(value)
    }

    public var parent: DocumentPath? {
        guard rawValue != "/" else {
            return nil
        }

        let segments = rawValue.split(separator: "/").map(String.init)
        guard segments.count > 1 else {
            return try? DocumentPath("/")
        }

        return try? DocumentPath("/" + segments.dropLast().joined(separator: "/"))
    }

    public var name: String {
        rawValue.split(separator: "/").last.map(String.init) ?? "/"
    }

    public var description: String {
        rawValue
    }

    public static func == (lhs: DocumentPath, rhs: DocumentPath) -> Bool {
        lhs.rawValue.utf8.elementsEqual(rhs.rawValue.utf8)
    }

    public func hash(into hasher: inout Hasher) {
        for byte in rawValue.utf8 { hasher.combine(byte) }
    }

    public static func < (lhs: DocumentPath, rhs: DocumentPath) -> Bool {
        lhs.rawValue.utf8.lexicographicallyPrecedes(rhs.rawValue.utf8)
    }

    public static func normalized(_ value: String) throws -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw MetaBrainDomainError.invalidDocumentPath(value)
        }

        let slashSeparated = trimmed.replacingOccurrences(of: "\\", with: "/")
        var segments: [String] = []

        for rawSegment in slashSeparated.split(separator: "/", omittingEmptySubsequences: true) {
            let segment = String(rawSegment)

            if segment == "." {
                continue
            }

            if segment == ".." {
                guard !segments.isEmpty else {
                    throw MetaBrainDomainError.invalidDocumentPath(value)
                }

                segments.removeLast()
                continue
            }

            guard segment.rangeOfCharacter(from: .controlCharacters) == nil else {
                throw MetaBrainDomainError.invalidDocumentPath(value)
            }

            segments.append(segment)
        }

        return "/" + segments.joined(separator: "/")
    }
}

public struct DocumentInput: Codable, Equatable, Sendable {
    public var path: DocumentPath
    public var title: String?
    public var body: String
    public var tags: [String]
    public var metadata: [String: String]
    public var references: [DocumentReference]
    /// A reviewed full snapshot may explicitly restore absent optional fields.
    public var replaceInheritedFields: Bool? = nil
    public var retention: VersionRetentionPolicy?
    /// Explicit Markdown opt-in for a document whose path has no `.md` extension.
    /// A replacement with `nil` preserves the prior setting.
    public var markdown: Bool?
    public var sourceCapture: SourceCapture?
    public var claims: [ProjectClaim]?
    public var sourceProfile: ClaimSourceProfile?

    public var isMarkdown: Bool { markdown == true || path.hasMarkdownExtension }

    public init(
        path: DocumentPath,
        title: String? = nil,
        body: String,
        tags: [String] = [],
        metadata: [String: String] = [:],
        references: [DocumentReference] = [],
        retention: VersionRetentionPolicy? = nil,
        markdown: Bool? = nil,
        sourceCapture: SourceCapture? = nil,
        claims: [ProjectClaim]? = nil,
        sourceProfile: ClaimSourceProfile? = nil
    ) {
        self.path = path
        self.title = title
        self.body = body
        self.tags = tags
        self.metadata = metadata
        self.references = references
        self.retention = retention
        self.markdown = markdown
        self.sourceCapture = sourceCapture
        self.claims = claims
        self.sourceProfile = sourceProfile
    }
}

public struct StoredDocument: Codable, Equatable, Sendable, Identifiable {
    public var id: DocumentID
    public var path: DocumentPath
    public var title: String?
    public var body: String
    public var tags: [String]
    public var metadata: [String: String]
    public var references: [DocumentReference]
    public var currentVersion: UInt64
    public var createdAt: Date
    public var updatedAt: Date
    public var markdown: Bool?
    public var sourceCapture: SourceCapture?
    public var claims: [ProjectClaim]?
    public var sourceProfile: ClaimSourceProfile?

    public var isMarkdown: Bool { markdown == true || path.hasMarkdownExtension }

    public init(
        id: DocumentID,
        path: DocumentPath,
        title: String? = nil,
        body: String,
        tags: [String] = [],
        metadata: [String: String] = [:],
        references: [DocumentReference] = [],
        currentVersion: UInt64,
        createdAt: Date,
        updatedAt: Date,
        markdown: Bool? = nil,
        sourceCapture: SourceCapture? = nil,
        claims: [ProjectClaim]? = nil,
        sourceProfile: ClaimSourceProfile? = nil
    ) {
        self.id = id
        self.path = path
        self.title = title
        self.body = body
        self.tags = tags
        self.metadata = metadata
        self.references = references
        self.currentVersion = currentVersion
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.markdown = markdown
        self.sourceCapture = sourceCapture
        self.claims = claims
        self.sourceProfile = sourceProfile
    }
}

extension DocumentPath {
    var hasMarkdownExtension: Bool { name.lowercased().hasSuffix(".md") }
}

public enum DocumentWriteStatus: String, Codable, Sendable {
    case created
    case updated
    case unchanged
}

public struct DocumentWriteResult: Equatable, Sendable {
    public let document: StoredDocument
    public let status: DocumentWriteStatus
}

public struct DocumentMoveResult: Codable, Equatable, Sendable {
    public var document: StoredDocument
    public var sourcePath: DocumentPath
    public var destinationPath: DocumentPath
    public var moved: Bool

    public init(
        document: StoredDocument,
        sourcePath: DocumentPath,
        destinationPath: DocumentPath,
        moved: Bool
    ) {
        self.document = document
        self.sourcePath = sourcePath
        self.destinationPath = destinationPath
        self.moved = moved
    }
}

public struct DocumentAccessCounts: Codable, Equatable, Sendable {
    public var readCount: UInt64
    public var patchCount: UInt64
    public var fullWriteCount: UInt64

    public init(
        readCount: UInt64 = 0,
        patchCount: UInt64 = 0,
        fullWriteCount: UInt64 = 0
    ) {
        self.readCount = readCount
        self.patchCount = patchCount
        self.fullWriteCount = fullWriteCount
    }
}

public struct DocumentEntryMetadata: Codable, Equatable, Sendable {
    public static let defaultFormatTag = "metabrain.document.v1"

    public var formatTag: String
    public var featureFlags: [String]
    public var access: DocumentAccessCounts

    public init(
        formatTag: String = Self.defaultFormatTag,
        featureFlags: [String] = [],
        access: DocumentAccessCounts = DocumentAccessCounts()
    ) {
        self.formatTag = formatTag
        self.featureFlags = Array(Set(featureFlags)).sorted()
        self.access = access
    }
}

public struct StoredDocumentEntry: Codable, Equatable, Sendable, Identifiable {
    public var id: DocumentID {
        document.id
    }

    public var document: StoredDocument
    public var entryMetadata: DocumentEntryMetadata

    public init(
        document: StoredDocument,
        entryMetadata: DocumentEntryMetadata
    ) {
        self.document = document
        self.entryMetadata = entryMetadata
    }
}

public enum DocumentReference: Codable, Equatable, Hashable, Sendable {
    case documentID(DocumentID)
    case path(DocumentPath)
    case externalURL(URL)
}

public struct DocumentVersion: Codable, Equatable, Sendable, Identifiable {
    public var id: String {
        "\(documentID.rawValue):\(sequence)"
    }

    /// Store-assigned review scope for the claims in this snapshot.
    var claimProject: DocumentPath? = nil

    public var documentID: DocumentID
    public var sequence: UInt64
    public var snapshot: DocumentInput
    public var createdAt: Date
    public var isPinned: Bool

    public init(
        documentID: DocumentID,
        sequence: UInt64,
        snapshot: DocumentInput,
        createdAt: Date,
        isPinned: Bool = false
    ) {
        self.documentID = documentID
        self.sequence = sequence
        self.snapshot = snapshot
        self.createdAt = createdAt
        self.isPinned = isPinned
    }
}

public enum VersionRetentionPolicy: Codable, Equatable, Sendable {
    case keepAll
    case keepMostRecent(Int)
    case keepWithin(TimeInterval)
}

public struct PruneRequest: Codable, Equatable, Sendable {
    public var reference: DocumentReference
    public var policy: VersionRetentionPolicy

    public init(reference: DocumentReference, policy: VersionRetentionPolicy) {
        self.reference = reference
        self.policy = policy
    }
}

public struct PruneResult: Codable, Equatable, Sendable {
    public var prunedVersionCount: Int
    public var retainedVersionCount: Int

    public init(prunedVersionCount: Int, retainedVersionCount: Int) {
        self.prunedVersionCount = prunedVersionCount
        self.retainedVersionCount = retainedVersionCount
    }
}

public enum MetaBrainDomainError: Error, Equatable, Sendable {
    case invalidDocumentID(String)
    case invalidDocumentPath(String)
}
