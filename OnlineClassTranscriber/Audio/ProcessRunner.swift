import Foundation

enum ToolPaths {
    static let ffmpeg = "/opt/homebrew/bin/ffmpeg"
    static let ffprobe = "/opt/homebrew/bin/ffprobe"
    static let whisperCli = "/opt/homebrew/bin/whisper-cli"
    static let ollama = "/opt/homebrew/bin/ollama"
}

enum ProcessError: LocalizedError {
    case nonZeroExit(executable: String, code: Int32, reason: String, message: String)

    var errorDescription: String? {
        switch self {
        case .nonZeroExit(let executable, let code, let reason, let message):
            return "\(executable) failed (\(code), \(reason)): \(message)"
        }
    }
}

enum ProcessRunner {
    @discardableResult
    static func run(_ executable: String, _ args: [String]) throws -> (stdout: String, stderr: String) {
        try runStreaming(executable, args, onStderr: { _ in })
    }

    /// Runs a process, streaming stderr lines to `onStderr` as they arrive.
    ///
    /// Drains both pipes on dedicated background queues. This is critical: if a
    /// pipe fills up (whisper prints segments to stderr during decode), the child
    /// blocks forever on `write` and the whole transcription deadlocks at 0% CPU.
    @discardableResult
    static func runStreaming(_ executable: String, _ args: [String], onStderr: @escaping (String) -> Void) throws -> (stdout: String, stderr: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let stdoutHandle = stdoutPipe.fileHandleForReading
        let stderrHandle = stderrPipe.fileHandleForReading

        let lock = NSLock()
        var stdoutData = Data()
        var stderrData = Data()
        var stderrLineBuffer = ""
        let group = DispatchGroup()

        // Drain stderr continuously, splitting into lines for the caller.
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer { group.leave() }
            while true {
                let data = stderrHandle.availableData
                if data.isEmpty { break }
                lock.lock()
                stderrData.append(data)
                lock.unlock()
                guard let chunk = String(data: data, encoding: .utf8) else { continue }
                lock.lock()
                stderrLineBuffer += chunk
                var lines: [String] = []
                while let nl = stderrLineBuffer.firstIndex(of: "\n") {
                    lines.append(String(stderrLineBuffer[..<nl]))
                    stderrLineBuffer.removeSubrange(stderrLineBuffer.startIndex...nl)
                }
                lock.unlock()
                for line in lines {
                    onStderr(line)
                }
            }
        }

        // Drain stdout.
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer { group.leave() }
            while true {
                let data = stdoutHandle.availableData
                if data.isEmpty { break }
                lock.lock()
                stdoutData.append(data)
                lock.unlock()
            }
        }

        try process.run()
        process.waitUntilExit()
        group.wait()

        lock.lock()
        let stderr = String(data: stderrData, encoding: .utf8) ?? ""
        let stdout = String(data: stdoutData, encoding: .utf8) ?? ""
        lock.unlock()

        guard process.terminationStatus == 0 else {
            let reason = process.terminationReason == .exit ? "exit" : "signal"
            let message = stderr.isEmpty ? stdout : stderr
            throw ProcessError.nonZeroExit(
                executable: (executable as NSString).lastPathComponent,
                code: process.terminationStatus,
                reason: reason,
                message: message
            )
        }
        return (stdout, stderr)
    }
}
