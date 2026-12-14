import Dispatch
import Foundation
import Synchronization
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(WinSDK)
import WinSDK
#endif

/// Remote errors exclude request headers, response bodies and underlying URLSession diagnostics.
enum ServerHTTPSError: Error, Equatable, CustomStringConvertible {
    case invalidOrigin, invalidRoute, invalidResponse, unavailable
    case http(Int)

    var description: String {
        switch self {
        case .invalidOrigin:
            return "Expected an HTTPS origin such as https://brain.example.com with an optional port and no path."
        case .invalidRoute:
            return "Expected an mbd API route."
        case .invalidResponse:
            return "Invalid response from the HTTPS server."
        case .unavailable:
            return "HTTPS request failed. Check the connection and certificate. Verify changes before retrying."
        case .http(let code):
            let message: String
            switch code {
            case 300...399: message = "Redirect refused. Use the final HTTPS origin."
            case 401: message = "Authentication failed. Check the token file."
            case 403: message = "Access denied."
            case 404: message = "Document, version or route not found."
            case 409: message = "Conflict. Check the latest version before retrying."
            case 413: message = "Request too large."
            default: message = "Request failed. Verify changes before retrying."
            }
            return "server returned HTTP \(code): \(message)"
        }
    }
}

final class ServerRedirectRefusal: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

final class ServerHTTPSClient: Sendable {
    private let origin: URL
    private let token: ServerAccessToken
    private let session: URLSession

    init(origin: String, token: ServerAccessToken, protocolClasses: [AnyClass]? = nil) throws {
        self.origin = try Self.parseOrigin(origin)
        self.token = token
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 30
        if let protocolClasses { config.protocolClasses = protocolClasses }
        session = URLSession(configuration: config, delegate: ServerRedirectRefusal(), delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    // Require a round trip without URL parser repairs, credentials, escapes or ambiguous ports.
    static func parseOrigin(_ input: String) throws -> URL {
        guard input.utf8.allSatisfy({ (33...126).contains($0) }), !input.contains("%"),
              let components = URLComponents(string: input, encodingInvalidCharacters: false),
              let host = components.host?.lowercased(), validHost(host),
              components.path.isEmpty || components.path == "/",
              (1...65535).contains(components.port ?? 443) else {
            throw ServerHTTPSError.invalidOrigin
        }
        let port = components.port.map { ":\($0)" } ?? ""
        let origin = "https://\(host)\(port)"
        guard input.lowercased() == origin + components.path, let url = URL(string: origin) else {
            throw ServerHTTPSError.invalidOrigin
        }
        return url
    }

    private static func validHost(_ host: String) -> Bool {
        if host.hasPrefix("["), host.hasSuffix("]") {
            var bytes = [UInt8](repeating: 0, count: 16)
            return inet_pton(Int32(AF_INET6), String(host.dropFirst().dropLast()), &bytes) == 1
        }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard host.count <= 253, let last = labels.last, labels.allSatisfy({ label in
            (1...63).contains(label.count) && label.first != "-" && label.last != "-"
                && label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
        }) else { return false }
        if last.allSatisfy(\.isNumber) || (last.hasPrefix("0x") && last.dropFirst(2).allSatisfy(\.isHexDigit)) {
            return labels.count == 4 && labels.allSatisfy { UInt8($0).map(String.init) == String($0) }
        }
        return true
    }

    func request(method: ServerHTTPMethod, path: String, body: Data) throws -> Data {
        guard path == "/health" || (path.hasPrefix("/v1/") && path.count > 4 && path.dropFirst(4).utf8.allSatisfy({
            (97...122).contains($0) || (48...57).contains($0) || $0 == 45
        })) else { throw ServerHTTPSError.invalidRoute }
        guard body.count <= ServerServeConfiguration.defaultMaxRequestBodyBytes else {
            throw ServerHTTPSError.http(413)
        }

        // Build from the fixed origin, never by resolving an arbitrary relative URL.
        var request = URLRequest(url: origin.appendingPathComponent(path), timeoutInterval: 30)
        request.httpMethod = method.rawValue
        request.setValue(token.authorizationHeader, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if method == .post {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        // The socket client API is synchronous. URLSession calls back on its own delegate queue.
        let done = DispatchSemaphore(value: 0)
        let result = Mutex<Result<Data, ServerHTTPSError>>(.failure(.unavailable))
        session.dataTask(with: request) { data, response, error in
            defer { done.signal() }
            guard error == nil, let http = response as? HTTPURLResponse else { return }
            result.withLock {
                if http.statusCode != 200 {
                    $0 = .failure(.http(http.statusCode))
                } else if let data, !data.isEmpty {
                    $0 = .success(data)
                } else {
                    $0 = .failure(.invalidResponse)
                }
            }
        }.resume()
        done.wait()
        return try result.withLock { try $0.get() }
    }
}
