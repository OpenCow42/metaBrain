import Foundation
#if os(Windows)
import WinSDK
#elseif canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// File-system identity of the followed directory. Aliases share a LevelDB owner.
struct StoreDirectoryID: Hashable {
    private let volume: UInt64
    #if os(Windows)
    private let file: Data
    #else
    private let file: UInt64
    #endif

    init(path: String) throws {
        #if os(Windows)
        let handle = path.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(FILE_READ_ATTRIBUTES), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE),
                        nil, DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS), nil)
        }
        func fileError(_ code: DWORD) -> NSError {
            NSError(domain: "Win32", code: Int(code), userInfo: [NSFilePathErrorKey: path])
        }
        guard handle != INVALID_HANDLE_VALUE else { throw fileError(GetLastError()) }
        defer { CloseHandle(handle) }
        var info = FILE_ID_INFO()
        if GetFileInformationByHandleEx(handle, FileIdInfo, &info, DWORD(MemoryLayout<FILE_ID_INFO>.size)) {
            volume = info.VolumeSerialNumber
            file = withUnsafeBytes(of: info.FileId) { Data($0) }
        } else {
            let error = GetLastError()
            guard error == ERROR_NOT_SUPPORTED || error == ERROR_INVALID_PARAMETER else { throw fileError(error) }
            var legacy = BY_HANDLE_FILE_INFORMATION()
            guard GetFileInformationByHandle(handle, &legacy) else { throw fileError(GetLastError()) }
            volume = UInt64(legacy.dwVolumeSerialNumber)
            let index = UInt64(legacy.nFileIndexHigh) << 32 | UInt64(legacy.nFileIndexLow)
            var identifier = withUnsafeBytes(of: index.littleEndian) { Data($0) }
            identifier.append(Data(repeating: 0, count: 8))
            file = identifier
        }
        #else
        var info = stat()
        guard stat(path, &info) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: path])
        }
        volume = UInt64(truncatingIfNeeded: info.st_dev)
        file = UInt64(info.st_ino)
        #endif
    }
}
