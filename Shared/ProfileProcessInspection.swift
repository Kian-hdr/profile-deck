import Foundation
import Darwin

struct NativeProcessIdentity: Sendable, Equatable {
    let pid: Int32
    let start: String
    let executable: String
    let home: String
    let data: String
}

enum ProfileProcessInspection {
    nonisolated static func readIdentity(pid: Int32) -> NativeProcessIdentity? {
        var before = proc_bsdinfo()
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &before, Int32(MemoryLayout<proc_bsdinfo>.size)) == Int32(MemoryLayout<proc_bsdinfo>.size),
              before.pbi_uid == getuid() else { return nil }
        guard let executable = readExecutablePath(pid: pid) else { return nil }
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid], size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4, size <= 4_194_304 else { return nil }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &bytes, &size, nil, 0) == 0 else { return nil }
        guard size <= bytes.count,
              let paths = bytes.withUnsafeBytes({ parseProfilePaths(UnsafeRawBufferPointer(rebasing: $0[..<size])) }) else {
            return nil
        }
        var after = proc_bsdinfo()
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &after, Int32(MemoryLayout<proc_bsdinfo>.size)) == Int32(MemoryLayout<proc_bsdinfo>.size),
              before.pbi_start_tvsec == after.pbi_start_tvsec, before.pbi_start_tvusec == after.pbi_start_tvusec else { return nil }
        return NativeProcessIdentity(pid: pid, start: "\(before.pbi_start_tvsec).\(before.pbi_start_tvusec)",
            executable: executable, home: paths.home, data: paths.data)
    }

    nonisolated static func readExecutablePath(pid: Int32) -> String? {
        // PROC_PIDPATHINFO_MAXSIZE is (4 * MAXPATHLEN), a C macro Swift cannot import.
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return nil }
        return canonical(String(decoding: path.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
    }

    /// Parse only the two isolation settings; credentials and other environment values are discarded.
    nonisolated static func profilePaths(argumentBuffer: Data) -> (home: String, data: String)? {
        argumentBuffer.withUnsafeBytes { parseProfilePaths($0) }
    }

    private static let dataArgument = Array("--user-data-dir".utf8)
    private static let inlineDataArgument = Array("--user-data-dir=".utf8)
    private static let homeVariable = Array("CODEX_HOME=".utf8)
    private static let dataVariable = Array("CODEX_ELECTRON_USER_DATA_PATH=".utf8)

    nonisolated private static func parseProfilePaths(_ bytes: UnsafeRawBufferPointer) -> (home: String, data: String)? {
        let headerSize = MemoryLayout<Int32>.size
        guard bytes.count >= headerSize else { return nil }
        let argc = bytes.loadUnaligned(as: Int32.self)
        guard argc > 0, argc < 65536 else { return nil }
        var cursor = headerSize
        while cursor < bytes.count && bytes[cursor] != 0 { cursor += 1 }
        while cursor < bytes.count && bytes[cursor] == 0 { cursor += 1 }

        var argumentData: String?
        var nextArgumentIsData = false
        for _ in 0..<argc {
            guard cursor < bytes.count else { return nil }
            let argument = readField(bytes, cursor: &cursor)
            if nextArgumentIsData {
                argumentData = String(decoding: argument, as: UTF8.self)
            }
            if argument.starts(with: inlineDataArgument) {
                argumentData = String(decoding: argument.dropFirst(inlineDataArgument.count), as: UTF8.self)
            }
            nextArgumentIsData = argument.elementsEqual(dataArgument)
        }

        var explicitHome: String?
        var explicitData: String?
        while cursor < bytes.count {
            let value = readField(bytes, cursor: &cursor)
            if value.starts(with: homeVariable) {
                explicitHome = String(decoding: value.dropFirst(homeVariable.count), as: UTF8.self)
            } else if argumentData == nil && value.starts(with: dataVariable) {
                explicitData = String(decoding: value.dropFirst(dataVariable.count), as: UTF8.self)
            }
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let homePath = explicitHome ?? home.appendingPathComponent(".codex").path
        let dataPath = argumentData ?? explicitData ?? home.appendingPathComponent("Library/Application Support/Codex").path
        guard homePath.hasPrefix("/"), dataPath.hasPrefix("/") else { return nil }
        return (canonical(homePath), canonical(dataPath))
    }

    nonisolated private static func readField(
        _ bytes: UnsafeRawBufferPointer, cursor: inout Int
    ) -> UnsafeRawBufferPointer.SubSequence {
        let start = cursor
        while cursor < bytes.count && bytes[cursor] != 0 { cursor += 1 }
        let field = bytes[start..<cursor]
        cursor = min(cursor + 1, bytes.count)
        return field
    }

    nonisolated static func canonical(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }
}
