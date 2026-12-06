import Foundation
import MetaBrainCore

public actor MetaBrainStoreRegistry {
    public static let storePathHeader = "X-MetaBrain-Store-Path"
    public static let defaultIdleTimeoutSeconds = 30.0

    public nonisolated static func storePathHeaderValue(for storePath: String) -> String {
        Data(canonicalStorePath(storePath).utf8).base64EncodedString()
    }

    public nonisolated static func storePath(fromHeaderValue value: String) -> String? {
        guard let data = Data(base64Encoded: value),
              let path = String(data: data, encoding: .utf8),
              !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            return nil
        }
        return canonicalStorePath(path)
    }

    // All entry state belongs to this registry actor, including native handle teardown.
    private final class Entry {
        let opening: Task<MetaBrainStoreServer, Error>
        var activeRequestCount = 1
        var idleTimer: Task<Void, Error>?
        var closing: Task<Void, Never>?
        var drained: CheckedContinuation<Void, Never>?

        init(opening: Task<MetaBrainStoreServer, Error>) {
            self.opening = opening
        }
    }

    @TaskLocal private static var borrowedRegistries: Set<ObjectIdentifier> = []
    private nonisolated var isBorrowing: Bool { Self.borrowedRegistries.contains(ObjectIdentifier(self)) }

    private let idleTimeoutNanoseconds: UInt64
    private let closeStore: @Sendable (MetaBrainStoreServer) async -> Void
    private var entries: [StoreDirectoryID: Entry] = [:]

    public init(idleTimeoutSeconds: Double = MetaBrainStoreRegistry.defaultIdleTimeoutSeconds) {
        self.init(idleTimeoutSeconds: idleTimeoutSeconds, closeStore: { await $0.close() })
    }

    init(idleTimeoutSeconds: Double, closeStore: @escaping @Sendable (MetaBrainStoreServer) async -> Void) {
        let clampedSeconds = max(0.001, idleTimeoutSeconds)
        self.idleTimeoutNanoseconds = UInt64((clampedSeconds * 1_000_000_000).rounded(.up))
        self.closeStore = closeStore
    }

    public var openStoreCount: Int {
        entries.count
    }

    public func withStore<Result: Sendable>(
        at storePath: String,
        createIfMissing: Bool = true,
        operation: @Sendable (MetaBrainStoreServer) async throws -> Result
    ) async throws -> Result {
        try await withStore(
            at: storePath,
            createIfMissing: createIfMissing,
            initializingEmpty: nil,
            operation: operation
        )
    }

    func withStore<Result: Sendable>(
        at storePath: String,
        createIfMissing: Bool,
        initializingEmpty: Bool?,
        operation: @Sendable (MetaBrainStoreServer) async throws -> Result
    ) async throws -> Result {
        let (key, entry) = try await acquire(
            path: Self.canonicalStorePath(storePath), createIfMissing: createIfMissing, initializingEmpty: initializingEmpty
        )
        let server: MetaBrainStoreServer
        do {
            server = try await entry.opening.value
        } catch {
            await release(entry, key: key, openFailed: true)
            throw error
        }

        do {
            let result = try await Self.$borrowedRegistries.withValue(Self.borrowedRegistries.union([ObjectIdentifier(self)])) {
                try await operation(server)
            }
            await release(entry, key: key)
            return result
        } catch {
            await release(entry, key: key)
            throw error
        }
    }

    /// Drains the currently registered stores. A borrower requesting closure
    /// leaves active requests to finish and the last borrower awaits teardown.
    public func closeAll() async {
        await closeAll(fromBorrower: isBorrowing)
    }

    private func closeAll(fromBorrower: Bool) async {
        var pending: [Task<Void, Never>] = []
        for (key, entry) in entries {
            let closing = beginClose(entry, key: key)
            if !fromBorrower || entry.activeRequestCount == 0 { pending.append(closing) }
        }
        for task in pending { await task.value }
    }

    public nonisolated func closeAllBlocking() {
        let fromBorrower = isBorrowing
        try! ServerAsyncBridge.run {
            await self.closeAll(fromBorrower: fromBorrower)
        }
    }

    private func acquire(
        path: String, createIfMissing: Bool, initializingEmpty: Bool?
    ) async throws -> (StoreDirectoryID, Entry) {
        var directory = try storeDirectory(at: path, createIfMissing: createIfMissing)
        while let prior = entries[directory.id], let closing = prior.closing,
              !(isBorrowing && prior.activeRequestCount > 0) {
            await closing.value
            directory = try storeDirectory(at: path, createIfMissing: createIfMissing)
        }

        if let entry = entries[directory.id] {
            entry.idleTimer?.cancel()
            entry.activeRequestCount += 1
            return (directory.id, entry)
        }

        // Capture the followed path before suspending so initialization cannot
        // open a newly retargeted symlink under the previous directory's identity.
        let physicalPath = directory.path
        let opening: Task<MetaBrainStoreServer, Error>
        if let initializingEmpty {
            opening = Task { try await MetaBrainStoreServer.openInitialized(storePath: physicalPath, empty: initializingEmpty) }
        } else {
            let server = try MetaBrainStoreServer(storePath: physicalPath, createIfMissing: createIfMissing)
            opening = Task { server }
        }
        let entry = Entry(opening: opening)
        entries[directory.id] = entry
        return (directory.id, entry)
    }

    private func storeDirectory(at path: String, createIfMissing: Bool) throws -> (path: String, id: StoreDirectoryID) {
        if !FileManager.default.fileExists(atPath: path) {
            guard createIfMissing else { throw MetaBrainStoreError.storeNotFound(path: path) }
            // LevelDB still decides whether the empty directory needs initialization.
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        }
        let physicalPath = URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath().path
        return (physicalPath, try StoreDirectoryID(path: physicalPath))
    }

    private func release(_ entry: Entry, key: StoreDirectoryID, openFailed: Bool = false) async {
        entry.activeRequestCount -= 1
        guard entry.activeRequestCount == 0 else { return }
        if let closing = entry.closing {
            entry.drained?.resume()
            await closing.value
        } else if openFailed {
            entries.removeValue(forKey: key)
        } else {
            entry.idleTimer = Task {
                try await Task.sleep(nanoseconds: idleTimeoutNanoseconds)
                try Task.checkCancellation()
                _ = beginClose(entry, key: key)
            }
        }
    }

    private func beginClose(_ entry: Entry, key: StoreDirectoryID) -> Task<Void, Never> {
        if let closing = entry.closing { return closing }
        entry.idleTimer?.cancel()
        let closing = Task {
            if entry.activeRequestCount > 0 {
                await withCheckedContinuation { entry.drained = $0 }
            }
            if let server = try? await entry.opening.value {
                await closeStore(server)
            }
            entries.removeValue(forKey: key)
        }
        entry.closing = closing
        return closing
    }

    private nonisolated static func canonicalStorePath(_ storePath: String) -> String {
        URL(fileURLWithPath: NSString(string: storePath).expandingTildeInPath, isDirectory: true)
            .standardizedFileURL
            .path
    }
}
