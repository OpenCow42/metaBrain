import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Synchronization
import Testing
@testable import MetaBrainServerSupport

@Test func httpsClientValidatesAnExactOriginBeforeAttachingCredentials() throws {
    for value in [
        "https://brain", "https://brain-lab.example.com", "HTTPS://brain.example.com/", "https://brain.home.arpa:8443",
        "https://127.0.0.1:443", "https://[::1]:6375", "https://[fe80::a]"
    ] {
        #expect(try ServerHTTPSClient.parseOrigin(value).scheme == "https")
    }
    for value in [
        "", " http://brain", "http://brain", "https://", "https://brain?", "https://brain#",
        "https://user:pw@brain", "https://user@brain", "https://brain/path", "https://brain//",
        "https://brain:0", "https://brain:65536", "https://brain:8443:", "https://brain:043",
        "https://%62rain", "https://bad-.name", "https://bad..name", "https://host:abc",
        "https://[::g]", "https://[1::2::3]", "https://0x7f000001", "https://127.0.0.01",
        "https://127.1", "https://127.0.0.256", "https://host\\@bad", "https://brain#token"
    ] {
        #expect(throws: ServerHTTPSError.invalidOrigin) { try ServerHTTPSClient.parseOrigin(value) }
    }
}

private final class HTTPSFixture: URLProtocol, @unchecked Sendable {
    static let credential = String(repeating: "a1", count: 32)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let path = url.path
        let post = path != "/health" && path != "/v1/version"
        #expect(url.host == "brain.example.com")
        #expect(url.scheme == "https")
        #expect(url.port == 8443)
        #expect(request.httpMethod == (post ? "POST" : "GET"))
        #expect(request.timeoutInterval == 30)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(Self.credential)")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == (post ? "application/json" : nil))
        #expect(request.value(forHTTPHeaderField: "X-MetaBrain-Store-Path") == nil)
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)

        var code = 200
        let body: String
        switch path {
        case "/health": body = #"{"service":"mbd","status":"ok","version":"2.0"}"#
        case "/v1/version": body = #"{"currentTag":"2.0"}"#
        case "/v1/empty": body = ""
        case "/v1/put-conditional": body = #"{"documentID":"abc","path":"/note","version":2,"operation":"put","status":"updated"}"#
        case "/v1/fail":
            client?.urlProtocol(self, didFailWithError: URLError(.serverCertificateUntrusted))
            return
        default:
            code = Int(url.lastPathComponent)!
            body = #"{"error":"untrusted","message":"\#(Self.credential)"}"#
        }
        let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: nil,
                                       headerFields: ["Set-Cookie": "auth=test"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Test func httpsClientUsesOnlyAuthenticatedRequestsToTheSelectedOrigin() throws {
    let directory = try temporaryServerDirectory(prefix: "https-client")
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("token").path
    #expect(FileManager.default.createFile(atPath: file, contents: Data(HTTPSFixture.credential.utf8),
                                          attributes: [.posixPermissions: 0o600]))
    let token = try ServerAccessToken(file: file)
    let origin = "https://brain.example.com:8443/"
    #expect(try MetaBrainServerClient(httpsOrigin: origin, token: token).isRemote)
    #expect(!MetaBrainServerClient(socketPath: "/tmp/mbd").isRemote)
    let remote = try ServerHTTPSClient(origin: origin, token: token, protocolClasses: [HTTPSFixture.self])
    let client = MetaBrainServerClient(remote: remote)
    #expect(try client.health().service == "mbd")
    #expect(try client.version().currentTag == "2.0")
    let put = ServerConditionalPutRequest(document: ServerPutRequest(path: "/note", body: "edited"),
                                          ifVersion: 1, bodyOnly: true)
    #expect(try client.putConditional(put).version == 2)
    for route in ["//other.example/", "/v1/../secret", "/v1/get?query", "/v1/get#x", "/v1/", "/v1/\r\n"] {
        #expect(throws: ServerHTTPSError.invalidRoute) { try client.post(route, response: PutOutput.self) }
    }
    #expect(throws: ServerHTTPSError.http(413)) {
        try remote.request(method: .post, path: "/v1/put",
                           body: Data(count: ServerServeConfiguration.defaultMaxRequestBodyBytes + 1))
    }
    #expect(throws: ServerHTTPSError.unavailable) { try client.post("/v1/fail", response: PutOutput.self) }
    #expect(throws: ServerHTTPSError.invalidResponse) { try client.post("/v1/200", response: PutOutput.self) }
    #expect(throws: ServerHTTPSError.invalidResponse) { try client.post("/v1/empty", response: PutOutput.self) }
    for error in [ServerHTTPSError.invalidOrigin, .invalidResponse, .invalidRoute, .unavailable] {
        #expect(!error.description.isEmpty)
    }
    for status in [302, 307, 401, 403, 404, 409, 413, 503] {
        let error = ServerHTTPSError.http(status)
        #expect(throws: error) { try client.post("/v1/\(status)", response: PutOutput.self) }
        #expect(error.description.contains("HTTP \(status)"))
        #expect(!error.description.contains(HTTPSFixture.credential))
    }
}

@Test func httpsClientRejectsRedirectsEvenToTheSameOrigin() throws {
    let original = URL(string: "https://brain.example.com/health")!
    let session = URLSession(configuration: .ephemeral)
    defer { session.invalidateAndCancel() }
    let delegate = ServerRedirectRefusal()
    let response = HTTPURLResponse(url: original, statusCode: 307, httpVersion: nil, headerFields: nil)!
    for destination in ["https://brain.example.com/other", "https://other.example.com/"] {
        let declined = Mutex(false)
        delegate.urlSession(session, task: session.dataTask(with: original),
                            willPerformHTTPRedirection: response,
                            newRequest: URLRequest(url: URL(string: destination)!)) { redirected in
            declined.withLock { $0 = redirected == nil }
        }
        #expect(declined.withLock { $0 })
    }
}
