import Foundation
import Testing
@testable import MetaBrainServerSupport

@Test func sharedStoreAuthenticatesBeforeRoutingAndRejectsStoreSelection() async throws {
    let root = try temporaryServerDirectory(prefix: "mbd-share")
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("token")
    let secret = String(repeating: "ab", count: 32)
    try Data(secret.utf8).write(to: file)
    #if !os(Windows)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    #endif
    let token = try ServerAccessToken(file: file.path)
    let store = try MetaBrainStoreServer(storePath: root.appendingPathComponent("store.leveldb").path)
    defer { store.closeBlocking() }
    let router = ServerRouter(sharing: store, accessToken: token)
    let valid = ["aUThOrIZation": "Bearer " + secret]
    let wrong = ["Authorization": "Bearer " + String(repeating: "c", count: 64)]
    let duplicate = valid.merging(wrong) { first, _ in first }
    let selector = MetaBrainStoreRegistry.storePathHeader.lowercased()
    for path in ["/health", "/v1/version", "/v1/put", "/v1/init", "/unknown"] {
        for headers in [[:], wrong, duplicate, [selector: ""]] {
            let response = await router.route(ServerHTTPRequest(method: .get, path: path, headers: headers))
            #expect(response.statusCode == 401)
            #expect(response.headers["WWW-Authenticate"] == "Bearer")
            #expect(!response.bodyText.contains(secret))
        }
    }

    for path in ["/health", "/v1/version"] {
        let response = await router.route(ServerHTTPRequest(method: .get, path: path, headers: valid))
        #expect(response.statusCode == 200)
    }
    let initialize = await router.route(ServerHTTPRequest(method: .post, path: "/v1/init?empty=true", headers: valid))
    #expect(initialize.statusCode == 403)
    var put = ServerHTTPRequest(
        method: .post, path: "/v1/put-conditional", headers: valid,
        body: Data(#"{"document":{"path":"/note","body":"hello"},"ifVersion":0}"#.utf8)
    )
    put.headers[selector] = ""
    #expect(await router.route(put).statusCode == 403)
    put.headers[selector] = nil
    #expect(await router.route(put).statusCode == 200)
    put.body = Data(#"{"document":{"path":"/note","body":"different"},"ifVersion":0}"#.utf8)
    #expect(await router.route(put).statusCode == 409)
}
