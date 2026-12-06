import Foundation
import Testing
@testable import MetaBrainServerSupport

@Test func storeRegistryOpensAndReleasesIdleStores() async throws {
    let root = try temporaryServerDirectory(prefix: "mbd-store-registry-idle")
    defer { try? FileManager.default.removeItem(at: root) }
    let registry = MetaBrainStoreRegistry(idleTimeoutSeconds: 0.01)
    defer { registry.closeAllBlocking() }
    let storePath = root.appendingPathComponent("store.leveldb").path

    #expect(await registry.openStoreCount == 0)

    let initialized = try await registry.withStore(at: storePath) { storeServer in
        await storeServer.initialize()
    }

    #expect(initialized.storePath == storePath)
    #expect(await registry.openStoreCount == 1)

    #expect(await eventually(timeoutSeconds: 2) {
        await registry.openStoreCount == 0
    })

    let reopened = try MetaBrainStoreServer(storePath: storePath)
    await reopened.close()
}

private func eventually(
    timeoutSeconds: Double,
    intervalNanoseconds: UInt64 = 25_000_000,
    _ condition: () async -> Bool
) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(timeoutSeconds)
    while ContinuousClock.now < deadline {
        if await condition() {
            return true
        }
        try? await Task.sleep(nanoseconds: intervalNanoseconds)
    }
    return await condition()
}

@Test func storeRegistryKeepsDistinctStoreActorsByCanonicalPath() async throws {
    let root = try temporaryServerDirectory(prefix: "mbd-store-registry-multi")
    defer { try? FileManager.default.removeItem(at: root) }
    let registry = MetaBrainStoreRegistry(idleTimeoutSeconds: 10)
    defer { registry.closeAllBlocking() }
    let firstStore = root.appendingPathComponent("first.leveldb").path
    let secondStore = root.appendingPathComponent("second.leveldb").path

    _ = try await registry.withStore(at: firstStore) { storeServer in
        try await storeServer.put(ServerPutRequest(path: "/shared/path", body: "first body"))
    }
    _ = try await registry.withStore(at: secondStore) { storeServer in
        try await storeServer.put(ServerPutRequest(path: "/shared/path", body: "second body"))
    }

    let first = try await registry.withStore(at: firstStore) { storeServer in
        try await storeServer.get(ServerGetRequest(
            reference: DocumentReferenceDTO(kind: .path, value: "/shared/path"),
            trackingRead: false
        ))
    }
    let second = try await registry.withStore(at: secondStore) { storeServer in
        try await storeServer.get(ServerGetRequest(
            reference: DocumentReferenceDTO(kind: .path, value: "/shared/path"),
            trackingRead: false
        ))
    }

    #expect(first.body == "first body")
    #expect(second.body == "second body")
    #expect(await registry.openStoreCount == 2)
}

@Test func storeRegistryHeaderValueRoundTripsCanonicalPath() throws {
    let rawPath = "~/metabrain store.leveldb"
    let header = MetaBrainStoreRegistry.storePathHeaderValue(for: rawPath)
    let decoded = try #require(MetaBrainStoreRegistry.storePath(fromHeaderValue: header))

    #expect(decoded.hasSuffix("/metabrain store.leveldb"))
    #expect(MetaBrainStoreRegistry.storePath(fromHeaderValue: "not base64") == nil)
}

@Test func storeRegistryWaitsForNativeCloseBeforeReopening() async throws {
    let root = try temporaryServerDirectory(prefix: "mbd-registry-handoff")
    defer { try? FileManager.default.removeItem(at: root) }
    let path = root.appendingPathComponent("store").path
    let (closing, didStartClose) = AsyncStream<Void>.makeStream()
    let (permission, mayClose) = AsyncStream<Void>.makeStream()
    let registry = MetaBrainStoreRegistry(idleTimeoutSeconds: 0.01) { server in
        didStartClose.yield()
        for await _ in permission {}
        await server.close()
    }
    let first = try await registry.withStore(at: path) { $0 }
    var closeEvents = closing.makeAsyncIterator()
    _ = await closeEvents.next()
    #expect(await registry.openStoreCount == 1)

    let (arrivals, arrived) = AsyncStream<Void>.makeStream()
    func reopen(_ owner: isolated MetaBrainStoreRegistry) async throws -> MetaBrainStoreServer {
        arrived.yield()
        return try await owner.withStore(at: path, createIfMissing: false) { $0 }
    }
    async let next = reopen(registry)
    var requests = arrivals.makeAsyncIterator()
    _ = await requests.next()
    #expect(await registry.openStoreCount == 1)
    mayClose.finish()
    let reopened = try await next
    #expect(first !== reopened)
    await registry.closeAll()
}

@Test func storeRegistryDrainsActiveAndNestedBorrowersBeforeClose() async throws {
    let root = try temporaryServerDirectory(prefix: "mbd-registry-drain")
    defer { try? FileManager.default.removeItem(at: root) }
    let path = root.appendingPathComponent("store").path
    let registry = MetaBrainStoreRegistry()

    try await registry.withStore(at: path) { first in
        await registry.closeAll()
        try await registry.withStore(at: path) { nested in
            #expect(first === nested)
            registry.closeAllBlocking()
            _ = try await nested.put(ServerPutRequest(path: "/note", body: "before closing"))
        }
        #expect(await registry.openStoreCount == 1)
    }
    #expect(await registry.openStoreCount == 0)
    let document = try await registry.withStore(at: path, createIfMissing: false) {
        try await $0.get(ServerGetRequest(reference: .init(kind: .path, value: "/note")))
    }
    #expect(document.body == "before closing")
    await registry.closeAll()
}

#if !os(Windows)
@Test func storeRegistrySharesOneOwnerThroughDirectoryAliases() async throws {
    let root = try temporaryServerDirectory(prefix: "mbd-registry-alias")
    defer { try? FileManager.default.removeItem(at: root) }
    let alias = root.appendingPathComponent("alias")
    let real = root.appendingPathComponent("real")
    try FileManager.default.createDirectory(at: real, withIntermediateDirectories: false)
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: real)
    let path = real.appendingPathComponent("store").path
    let aliasPath = alias.appendingPathComponent("store").path
    #expect(throws: (any Error).self) { try StoreDirectoryID(path: path) }
    let registry = MetaBrainStoreRegistry()
    defer { registry.closeAllBlocking() }
    async let a = registry.withStore(at: path, createIfMissing: true, initializingEmpty: false) { $0 }
    async let b = registry.withStore(at: aliasPath, createIfMissing: true, initializingEmpty: false) { $0 }
    let (first, second) = try await (a, b)
    #expect(first === second)
    #expect(await registry.openStoreCount == 1)
    let guide = try await first.get(ServerGetRequest(reference: .init(kind: .path, value: "/AGENTS.md")))
    #expect(guide.version == 1)
}
#endif

@Test func storeRegistryUsesFilesystemRulesForAlternateSpellings() async throws {
    let root = try temporaryServerDirectory(prefix: "mbd-registry-spelling")
    defer { try? FileManager.default.removeItem(at: root) }
    let registry = MetaBrainStoreRegistry()
    defer { registry.closeAllBlocking() }
    for (name, other) in [("MixedCase", "mixedcase"), ("caf\u{00e9}", "cafe\u{0301}")] {
        let path = root.appendingPathComponent(name).path
        let alternate = root.appendingPathComponent(other).path
        let first = try await registry.withStore(at: path) { $0 }
        let sameDirectory = FileManager.default.fileExists(atPath: alternate)
        let second = try await registry.withStore(at: alternate) { $0 }
        #expect((first === second) == sameDirectory)
    }
}
