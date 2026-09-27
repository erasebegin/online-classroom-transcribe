import Foundation

enum ToolPaths {
    static let ffmpeg = "/opt/homebrew/bin/ffmpeg"
    static let whisperCli = "/opt/homebrew/bin/whisper-cli"
    static let ollama = "/opt/homebrew/bin/ollama"
}

enum ProcessError: LocalizedError {
    case nonZeroExit(code: Int32, message: String)

    var errorDescription: String? {
        switch self {
        case .nonZeroExit(let code, let message):
            return "Command failed (\(code)): \(message)"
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
            throw ProcessError.nonZeroExit(code: process.terminationStatus, message: stderr.isEmpty ? stdout : stderr)
        }
        return (stdout, stderr)
    }
}
