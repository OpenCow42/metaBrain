import Crypto
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// One in-memory bearer credential shared by the client and the single-store listener.
public struct ServerAccessToken: Sendable {
    private let key: SymmetricKey

    public enum TokenError: Error, CustomStringConvertible {
        case invalidFile
        case invalidToken

        public var description: String {
            switch self {
            case .invalidFile:
                return "Use a readable private token file (mode 0600 on macOS and Linux)."
            case .invalidToken:
                return "Expected 64 lowercase hexadecimal characters in the token file."
            }
        }
    }

    /// Read one token with an optional final LF or CRLF. Never include its contents in an error.
    public init(file: String) throws {
        #if os(Windows)
        guard let handle = FileHandle(forReadingAtPath: file) else { throw TokenError.invalidFile }
        #else
        let fd = open(file, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw TokenError.invalidFile }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_mode & 0o077 == 0 else { throw TokenError.invalidFile }
        #endif
        defer { try? handle.close() }
        // Bound the read even for an accidentally selected large file.
        var bytes = (try? handle.read(upToCount: 67)) ?? Data()
        if bytes.last == 10 {
            bytes.removeLast()
            if bytes.last == 13 { bytes.removeLast() }
        }
        guard bytes.count == 64, bytes.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { throw TokenError.invalidToken }
        key = SymmetricKey(data: bytes)
    }

    var authorizationHeader: String {
        key.withUnsafeBytes { "Bearer " + String(decoding: $0, as: UTF8.self) }
    }

    /// Compare the fixed-width bearer value using Swift Crypto's timing-safe key equality.
    public func accepts(authorization: String?) -> Bool {
        guard let authorization, authorization.utf8.count == 71,
              authorization.utf8.starts(with: "Bearer ".utf8) else { return false }
        return key == SymmetricKey(data: Data(authorization.utf8.dropFirst(7)))
    }
}
