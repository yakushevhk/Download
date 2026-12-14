import Foundation

public final class DownloadStore: @unchecked Sendable {
    public let stateURL: URL
    private let lock = NSLock()

    public init(stateURL: URL? = nil) {
        if let stateURL {
            self.stateURL = stateURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            self.stateURL = appSupport
                .appendingPathComponent("SwiftLoad", isDirectory: true)
                .appendingPathComponent("state.json")
        }
    }

    public func load() -> PersistedState {
        lock.lock()
        defer { lock.unlock() }
        guard FileManager.default.fileExists(atPath: stateURL.path) else {
            return PersistedState(downloads: [], settings: AppSettings())
        }
        do {
            let state = try AtomicJSONStore.read(PersistedState.self, from: stateURL)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stateURL.path)
            return state
        } catch {
            let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
            let backupURL = stateURL.deletingPathExtension()
                .appendingPathExtension("corrupted-\(stamp).json")
            try? FileManager.default.copyItem(at: stateURL, to: backupURL)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backupURL.path)
            return PersistedState(downloads: [], settings: AppSettings())
        }
    }

    public func save(_ state: PersistedState) {
        lock.lock()
        defer { lock.unlock() }
        try? AtomicJSONStore.write(state, to: stateURL)
    }

    public func clear() {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.removeItem(at: stateURL)
    }
}
