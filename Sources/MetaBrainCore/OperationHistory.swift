import Foundation

/// A store receipt selects the revisions. The caller supplies the project boundary.
public struct OperationSelection: Codable, Sendable {
    public let project: DocumentPath
    public let operationID: UUID

    public init(project: DocumentPath, operationID: UUID) {
        self.project = project
        self.operationID = operationID
    }
}

public struct OperationRevisionChange: Codable, Sendable {
    public let result: OperationResult
    /// Zero identifies a creation. Missing snapshots mean that revision is unavailable.
    public let beforeVersion: UInt64
    public let before: StoredDocument?
    public let after: StoredDocument?
    public let current: StoredDocument?
    public let edits: [RevisionTextEdit]
}

public struct OperationReview: Codable, Sendable {
    public let receipt: OperationReceipt
    public let correctedBy: UUID?
    public let changes: [OperationRevisionChange]
}

/// A hunk replaces lines starting at a zero-based offset. Text retains its original line endings.
public struct RevisionTextEdit: Codable, Equatable, Sendable {
    public let start: Int
    public let removed: [String]
    public let inserted: [String]

    private var end: Int { start + removed.count }

    // Retaining LF in each token distinguishes an empty document and a final newline.
    private static func lines(_ body: String) -> [Data] {
        let bytes = Data(body.utf8)
        return bytes.regionsOfLines()
    }

    static func diff(_ from: String, _ to: String) -> [Self] {
        let old = lines(from), new = lines(to)
        let difference = new.difference(from: old)
        let removed = Set(difference.removals.map { $0.offsetInCollection })
        let inserted = Set(difference.insertions.map { $0.offsetInCollection })
        var i = 0, j = 0
        var result: [Self] = []
        while i < old.count || j < new.count {
            let start = i, newStart = j
            while removed.contains(i) { i += 1 }
            while inserted.contains(j) { j += 1 }
            if start != i || newStart != j {
                result.append(Self(start: start, removed: old[start..<i].map { String(decoding: $0, as: UTF8.self) },
                                   inserted: new[newStart..<j].map { String(decoding: $0, as: UTF8.self) }))
            } else {
                i += 1
                j += 1
            }
        }
        return result
    }

    /// Merge the inverse edit and later edits against their common base.
    static func undo(before: String, after: String, current: String, path: DocumentPath) throws -> String {
        if current.utf8.elementsEqual(after.utf8) { return before }
        if before.utf8.elementsEqual(after.utf8) || current.utf8.elementsEqual(before.utf8) { return current }
        let inverse = diff(after, before), later = diff(after, current)
        var edits = later
        for change in inverse {
            if later.contains(where: { $0.sameBytes(as: change) }) { continue }
            for other in later {
                let intersect = change.start < other.end && other.start < change.end
                let sameInsertion = change.removed.isEmpty && other.removed.isEmpty && change.start == other.start
                if intersect || sameInsertion {
                    throw ProjectOperationError.conflict("Overlapping edit in \(path) at line \(max(change.start, other.start) + 1).")
                }
            }
            edits.append(change)
        }
        var body = lines(after)
        for edit in edits.sorted(by: { ($0.start, $0.end) > ($1.start, $1.end) }) {
            body.replaceSubrange(edit.start..<edit.end, with: edit.inserted.map { Data($0.utf8) })
        }
        return String(decoding: body.joined(), as: UTF8.self)
    }

    private func sameBytes(as other: Self) -> Bool {
        start == other.start && removed.map { Data($0.utf8) } == other.removed.map { Data($0.utf8) }
            && inserted.map { Data($0.utf8) } == other.inserted.map { Data($0.utf8) }
    }
}

private extension Data {
    func regionsOfLines() -> [Data] {
        var result: [Data] = [], start = startIndex
        for i in indices where self[i] == 10 {
            result.append(self[start...i])
            start = i + 1
        }
        if start < endIndex { result.append(self[start...]) }
        return result
    }
}

private extension CollectionDifference.Change {
    var offsetInCollection: Int {
        switch self {
        case .insert(let offset, _, _), .remove(let offset, _, _): offset
        }
    }
}

extension OperationRevisionChange {
    func inverse() throws -> DocumentInput {
        let path = result.path
        guard let current, let after else {
            throw ProjectOperationError.conflict("Current page or revision \(result.version) unavailable for \(path).")
        }
        var input = DocumentInput(path: current.path, title: current.title, body: current.body, tags: current.tags,
                                  metadata: current.metadata, references: current.references, markdown: current.markdown,
                                  sourceCapture: current.sourceCapture, claims: current.claims, sourceProfile: current.sourceProfile)
        if beforeVersion == 0 {
            // Retiring a newly created page removes it from the managed catalog, preserving evidence and later edits.
            guard current.currentVersion == after.currentVersion else {
                throw ProjectOperationError.conflict("Created page \(path) has later edits. Review before retiring it.")
            }
            input.metadata["wiki-status"] = "retired"
            return input
        }
        guard let before else {
            throw ProjectOperationError.conflict("Revision \(beforeVersion) unavailable for \(path).")
        }
        func restore<T: Equatable>(_ old: T, _ edited: T, _ live: T, _ field: String) throws -> T {
            if old == edited || old == live { return live }
            guard live == edited else { throw ProjectOperationError.conflict("Overlapping edit to \(field) on \(path).") }
            return old
        }
        input.body = try RevisionTextEdit.undo(before: before.body, after: after.body, current: current.body, path: path)
        input.title = try restore(before.title, after.title, current.title, "title")
        for key in Set(before.metadata.keys).union(after.metadata.keys) {
            input.metadata[key] = try restore(before.metadata[key], after.metadata[key], current.metadata[key], "metadata." + key)
        }
        func restoreList<T: Equatable, K: Hashable>(_ old: [T], _ edited: [T], _ live: [T], key: KeyPath<T, K>, field: String) throws -> [T] {
            if old == edited || old == live { return live }
            if live == edited { return old }
            let oldKeys = old.map { $0[keyPath: key] }
            let editedKeys = edited.map { $0[keyPath: key] }
            let liveKeys = live.map { $0[keyPath: key] }
            let common = Set(oldKeys).intersection(editedKeys).intersection(liveKeys)
            guard [oldKeys, editedKeys, liveKeys].allSatisfy({ Set($0).count == $0.count }),
                  oldKeys.filter(common.contains) == editedKeys.filter(common.contains) else {
                throw ProjectOperationError.conflict("Review overlapping order changes to \(field) on \(path).")
            }
            let originals = Dictionary(uniqueKeysWithValues: zip(oldKeys, old))
            let edits = Dictionary(uniqueKeysWithValues: zip(editedKeys, edited))
            var merged = Dictionary(uniqueKeysWithValues: zip(liveKeys, live))
            for id in Set(oldKeys).union(editedKeys) {
                merged[id] = try restore(originals[id], edits[id], merged[id], field)
            }
            var order = liveKeys.filter { merged[$0] != nil }
            for (i, id) in oldKeys.enumerated() where merged[id] != nil && !order.contains(id) {
                let next = oldKeys.dropFirst(i + 1).first(where: order.contains)
                order.insert(id, at: next.flatMap { order.firstIndex(of: $0) } ?? order.endIndex)
            }
            return order.compactMap { merged[$0] }
        }
        input.tags = try restoreList(before.tags, after.tags, current.tags, key: \.self, field: "tags")
        input.references = try restoreList(before.references, after.references, current.references, key: \.self, field: "references")
        if before.claims != after.claims {
            let claims = try restoreList(before.claims ?? [], after.claims ?? [], current.claims ?? [], key: \.id, field: "claims")
            input.claims = claims.isEmpty && before.claims == nil ? nil : claims
        }
        input.markdown = try restore(before.markdown, after.markdown, current.markdown, "markdown")
        input.sourceCapture = try restore(before.sourceCapture, after.sourceCapture, current.sourceCapture, "source capture")
        input.sourceProfile = try restore(before.sourceProfile, after.sourceProfile, current.sourceProfile, "source profile")
        input.replaceInheritedFields = true
        return input
    }
}

public struct WikiPageRevision: Codable, Equatable, Sendable {
    public let documentID: DocumentID
    public let path: DocumentPath
    public let version: UInt64
}

public struct WikiCheckpoint: Codable, Sendable {
    public let storeIdentity: UUID
    public let project: DocumentPath
    public let pages: [WikiPageRevision]
}

public struct WikiChangeQuery: Codable, Sendable {
    public let project: DocumentPath
    public let since: WikiCheckpoint?
    public let completed: UUID?

    public init(project: DocumentPath, since: WikiCheckpoint? = nil, completed: UUID? = nil) {
        self.project = project
        self.since = since
        self.completed = completed
    }
}

public struct WikiPageChange: Codable, Sendable {
    public let before: WikiPageRevision?
    public let after: WikiPageRevision?
    public let citingPages: [DocumentPath]
}

public struct WikiChangeReport: Codable, Sendable {
    public let checkpoint: WikiCheckpoint
    public let changes: [WikiPageChange]
    /// Current Markdown pages outside navigation and administration. Apply project eligibility rules to these candidates.
    public let missingFromCatalog: [DocumentPath]
    /// Effective retention on the current managed documents, keyed by their exact virtual paths.
    public let retention: [String: VersionRetentionPolicy]
}

extension OperationReceipt {
    func belongs(to root: DocumentPath) -> Bool {
        if let project { return root == project }
        let prefix = (root.rawValue + "/").utf8
        let logPrefix = (root.rawValue + "/_wiki/operations/").utf8
        let uuid = operationID.uuidString.lowercased()
        return results.allSatisfy { $0.path.rawValue.utf8.starts(with: prefix) }
            && results.contains { result in
                let path = result.path.rawValue
                guard path.utf8.starts(with: logPrefix), path.hasSuffix(".md") else { return false }
                let stem = path.utf8.dropFirst(logPrefix.count).dropLast(3)
                return String(decoding: stem, as: UTF8.self).lowercased() == uuid
            }
    }
}
