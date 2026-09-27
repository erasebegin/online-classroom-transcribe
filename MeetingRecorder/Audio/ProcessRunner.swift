import Foundation

enum ToolPaths {
    static let ffmpeg = "/opt/homebrew/bin/ffmpeg"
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
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        try process.run()
        process.waitUntilExit()

        let stdout = String(data: stdoutPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let stderr = String(data: stderrPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""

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
