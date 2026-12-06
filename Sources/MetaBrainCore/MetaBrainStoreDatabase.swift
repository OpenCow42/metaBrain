import Foundation
import LevelDBTyped
import swift_leveldb

/// Owns the sole LevelDB handle. Iterators and write batches stay on this actor.
actor MetaBrainStoreDatabase {
    private var database: Database?
    private let afterReadSnapshot: (@Sendable () async -> Void)?

    // Keep native snapshots on their owning actor so close() can release the file
    // lock even when a read is suspended. Only the request ID follows nested reads.
    private var snapshots: [UUID: Database.Snapshot] = [:]
    @TaskLocal private static var readID: UUID?

    init(path: String, options: Database.OpenOptions, afterReadSnapshot: (@Sendable () async -> Void)?) throws {
        self.afterReadSnapshot = afterReadSnapshot
        database = try Database(path: path, options: options)
    }

    private func openDatabase() throws -> Database {
        guard let database else {
            throw MetaBrainStoreError.operationFailed(message: "metaBrain store is closed.")
        }
        return database
    }

    func close() {
        snapshots.removeAll()
        database = nil
    }

    func withReadSnapshot<T: Sendable>(_ read: @Sendable () async throws -> T) async throws -> T {
        let id = UUID()
        snapshots[id] = try openDatabase().snapshot()
        defer { snapshots[id] = nil }
        await afterReadSnapshot?()
        return try await Self.$readID.withValue(id, operation: read)
    }

    private func readOptions(fillCache: Bool) -> Database.ReadOptions {
        let snapshot = Self.readID.flatMap { snapshots[$0] }
        return Database.ReadOptions(fillCache: fillCache, snapshot: snapshot)
    }

    func value(forKey key: String, fillCache: Bool = true) throws -> Data? {
        try openDatabase().get(Data(key.utf8), readOptions: readOptions(fillCache: fillCache))
    }

    func put(_ value: Data, forKey key: String) throws {
        try openDatabase().put(value, forKey: Data(key.utf8))
    }

    func write(writeOptions: Database.WriteOptions = .default, _ build: @Sendable (WriteBatch) -> Void) throws {
        try openDatabase().write(writeOptions: writeOptions, build)
    }

    func scanEncodedPrefix(_ prefix: Data) throws -> [(key: String, value: Data)] {
        try scan(prefix) { (key: $0, value: $1.value!) }
    }

    func scanEncodedPrefixKeys(_ prefix: Data) throws -> [String] {
        try scan(prefix) { key, _ in key }
    }

    private func scan<T>(_ prefix: Data, row: (String, Database.Iterator) -> T) throws -> [T] {
        let iterator = try openDatabase().makeIterator(readOptions: readOptions(fillCache: false))
        iterator.seek(prefix)
        var rows: [T] = []
        while let key = iterator.key, key.starts(with: prefix) {
            rows.append(row(try StringCodec().decode(key), iterator))
            iterator.next()
        }
        try iterator.checkError()
        return rows
    }
}

extension WriteBatch {
    func put(_ value: Data, forKey key: String) {
        put(value, forKey: Data(key.utf8))
    }
}
