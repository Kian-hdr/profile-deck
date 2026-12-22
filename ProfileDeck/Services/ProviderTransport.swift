import Foundation
import Darwin

/// All stream access is serialized by ProviderRPC. No response or stderr is logged.
final class ProviderTransport: @unchecked Sendable {
    let process: OwnedHelperProcess
    let input: Pipe
    let output: Pipe
    let errors: Pipe
    private var buffer = Data()
    private var mcpCompletions: [JSONValue] = []
    private let stopLock = NSLock()
    private var stopped = false

    init(profile: Profile) throws {
        input = Pipe(); output = Pipe(); errors = Pipe()
        do {
            let runtime = try ProfileRuntimePaths.prepare(profile)
            guard let executable = ProviderCLI.executableURL(in: profile.appPath) else { throw ProviderRPCError.unavailable }
            process = try OwnedHelperProcess(executable: executable.path,
                arguments: ["app-server", "--stdio"], environment: ProcessRunner.profileEnvironment(home: runtime.home),
                input: input, output: output, errors: errors)
        } catch { throw ProviderRPCError.unavailable }
        for fd in [input.fileHandleForWriting.fileDescriptor, output.fileHandleForReading.fileDescriptor, errors.fileHandleForReading.fileDescriptor] {
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        }
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
    }

    func write(_ message: JSONValue) throws {
        var data = try JSONEncoder().encode(message); data.append(10)
        guard data.count <= 1_048_576 else { throw ProviderRPCError.malformed }
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        var offset = 0
        while offset < data.count {
            guard process.isRunning else { throw ProviderRPCError.unavailable }
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw ProviderRPCError.timeout }
            let written = data.withUnsafeBytes { raw in
                Darwin.write(input.fileHandleForWriting.fileDescriptor, raw.baseAddress!.advanced(by: offset), data.count - offset)
            }
            if written > 0 { offset += written }
            else if errno != EAGAIN && errno != EINTR { throw ProviderRPCError.unavailable }
            else { Thread.sleep(forTimeInterval: 0.01) }
        }
    }

    func request(id: Int, method: String, params: JSONValue) throws -> JSONValue {
        try write(.object(["id": .number(Double(id)), "method": .string(method), "params": params]))
        let deadline = ProcessInfo.processInfo.systemUptime + 20
        var bytes = [UInt8](repeating: 0, count: 16384)
        while ProcessInfo.processInfo.systemUptime < deadline {
            try Task.checkCancellation()
            // Discard diagnostics rather than retaining provider output that can contain private state.
            for _ in 0..<64 {
                if Darwin.read(errors.fileHandleForReading.fileDescriptor, &bytes, bytes.count) <= 0 { break }
            }
            while let end = buffer.firstIndex(of: 10) {
                let line = Data(buffer[..<end]); buffer.removeSubrange(...end)
                guard let response = try? JSONDecoder().decode(JSONValue.self, from: line) else { throw ProviderRPCError.malformed }
                // Server requests are not responses, even when their numeric IDs
                // coincide. This helper never handles login/token/tool requests.
                if response.object?["method"] != nil {
                    if response.object?["id"] != nil { throw ProviderRPCError.unavailable }
                    if response["method"].string == "mcpServer/oauthLogin/completed" { mcpCompletions.append(response) }
                    continue
                }
                if response["id"].int == id {
                    if response.object?["error"] != nil { throw ProviderRPCError.rejected(response["error"]["code"].int) }
                    guard let result = response.object?["result"] else { throw ProviderRPCError.malformed }
                    return result
                }
            }
            let count = Darwin.read(output.fileHandleForReading.fileDescriptor, &bytes, bytes.count)
            if count > 0 {
                buffer.append(contentsOf: bytes.prefix(count))
                guard buffer.count <= 8_388_608 else { throw ProviderRPCError.malformed }
            } else if count == 0 || !process.isRunning { throw ProviderRPCError.unavailable }
            else if errno != EAGAIN && errno != EINTR { throw ProviderRPCError.unavailable }
            else { Thread.sleep(forTimeInterval: 0.01) }
        }
        throw ProviderRPCError.timeout
    }

    func clearMCPCompletions(name: String) {
        mcpCompletions.removeAll { $0["params"]["name"].string == name }
    }

    func waitForMCPCompletion(name: String, timeout: TimeInterval) throws -> JSONValue {
        guard timeout > 0 else { throw ProviderRPCError.timeout }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var bytes = [UInt8](repeating: 0, count: 16384)
        while ProcessInfo.processInfo.systemUptime < deadline {
            if let index = mcpCompletions.firstIndex(where: { $0["params"]["name"].string == name }) {
                return mcpCompletions.remove(at: index)["params"]
            }
            for _ in 0..<64 {
                if Darwin.read(errors.fileHandleForReading.fileDescriptor, &bytes, bytes.count) <= 0 { break }
            }
            while let end = buffer.firstIndex(of: 10) {
                let line = Data(buffer[..<end]); buffer.removeSubrange(...end)
                guard let message = try? JSONDecoder().decode(JSONValue.self, from: line) else { throw ProviderRPCError.malformed }
                if message["method"].string == "mcpServer/oauthLogin/completed" {
                    mcpCompletions.append(message)
                } else if message.object?["id"] != nil, message.object?["method"] != nil {
                    throw ProviderRPCError.unavailable
                }
            }
            let count = Darwin.read(output.fileHandleForReading.fileDescriptor, &bytes, bytes.count)
            if count > 0 {
                buffer.append(contentsOf: bytes.prefix(count))
                guard buffer.count <= 8_388_608 else { throw ProviderRPCError.malformed }
            } else if count == 0 || !process.isRunning { throw ProviderRPCError.unavailable }
            else if errno != EAGAIN && errno != EINTR { throw ProviderRPCError.unavailable }
            else { Thread.sleep(forTimeInterval: 0.01) }
        }
        throw ProviderRPCError.timeout
    }

    func stop() {
        stopLock.lock()
        guard !stopped else { stopLock.unlock(); return }
        stopped = true
        stopLock.unlock()
        try? input.fileHandleForWriting.close()
        let deadline = ProcessInfo.processInfo.systemUptime + 0.5
        while process.isRunning && ProcessInfo.processInfo.systemUptime < deadline { Thread.sleep(forTimeInterval: 0.01) }
        if process.isRunning { process.terminate() }
        let forcedDeadline = ProcessInfo.processInfo.systemUptime + 0.5
        while process.isRunning && ProcessInfo.processInfo.systemUptime < forcedDeadline { Thread.sleep(forTimeInterval: 0.01) }
        if process.isRunning { process.signalGroup(SIGKILL) }
        process.finish()
        try? output.fileHandleForReading.close()
        try? errors.fileHandleForReading.close()
    }
    deinit { stop() }
}
