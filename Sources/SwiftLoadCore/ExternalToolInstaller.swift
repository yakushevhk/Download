import Foundation

public enum ExternalToolInstaller {
    public enum Tool: String, CaseIterable, Sendable {
        case aria2
        case node
        case ytDlp = "yt-dlp"

        public var executable: String {
            switch self {
            case .aria2: return "aria2c"
            case .node: return "node"
            case .ytDlp: return "yt-dlp"
            }
        }

        public var displayName: String { rawValue }
    }

    public static func isInstalled(_ tool: Tool) -> Bool {
        ExternalToolLocator.locate(tool.executable) != nil
    }

    public static func install(_ tool: Tool) async throws -> String {
        guard let brew = ExternalToolLocator.locate("brew") else {
            throw ExternalToolError.missingTool(name: "Homebrew", installHint: "https://brew.sh")
        }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: brew)
        process.arguments = ["install", tool.rawValue]
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(data: data, encoding: .utf8) ?? ""
        guard process.terminationStatus == 0 else {
            throw ExternalToolError.launchFailed(output.isEmpty ? "brew install \(tool.rawValue) failed" : output)
        }
        return output
    }
}
