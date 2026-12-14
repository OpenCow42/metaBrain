import Foundation
import Testing
@testable import MetaBrainServerSupport

@Test func tokenFileAndBearerCheck() throws {
    let fm = FileManager.default
    let dir = try temporaryServerDirectory(prefix: "mb-token")
    defer { try? fm.removeItem(at: dir) }
    let file = dir.appendingPathComponent("token")
    let value = String(repeating: "0123456789abcdef", count: 4)
    func write(_ text: String) throws {
        try Data(text.utf8).write(to: file)
        #if !os(Windows)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        #endif
    }
    #expect(throws: ServerAccessToken.TokenError.invalidFile) { try ServerAccessToken(file: file.path) }
    #if !os(Windows)
    #expect(throws: ServerAccessToken.TokenError.invalidFile) { try ServerAccessToken(file: dir.path) }
    try write(value)
    try fm.setAttributes([.posixPermissions: 0o640], ofItemAtPath: file.path)
    #expect(throws: ServerAccessToken.TokenError.invalidFile) { try ServerAccessToken(file: file.path) }
    let alias = dir.appendingPathComponent("alias")
    try fm.createSymbolicLink(at: alias, withDestinationURL: file)
    #expect(throws: ServerAccessToken.TokenError.invalidFile) { try ServerAccessToken(file: alias.path) }
    #endif
    for ending in ["", "\n", "\r\n"] {
        try write(value + ending)
        let token = try ServerAccessToken(file: file.path)
        #expect(token.authorizationHeader == "Bearer " + value)
        #expect(token.accepts(authorization: token.authorizationHeader))
        #expect(!token.accepts(authorization: nil))
        #expect(!token.accepts(authorization: value))
        #expect(!token.accepts(authorization: "Digest " + value))
        #expect(!token.accepts(authorization: "Bearer " + value.dropLast() + "0"))
        #expect(!token.accepts(authorization: "Bearer " + value + " "))
    }
    for bad in ["", String(value.dropLast()), value.uppercased(), value + "\r", value + " ", value + "\n\n", value + "\r\nx"] {
        try write(bad)
        #expect(throws: ServerAccessToken.TokenError.invalidToken) { try ServerAccessToken(file: file.path) }
    }
    #expect(ServerAccessToken.TokenError.invalidFile.description.contains("private"))
    #expect(ServerAccessToken.TokenError.invalidToken.description.contains("hexadecimal"))
}
