import Foundation

public final class BandwidthLimiter: @unchecked Sendable {
    private let lock = NSLock()
    private var nextSlotStart = Date()
    private var limitBytesPerSecond: Int64
    private let parent: BandwidthLimiter?

    public init(limitBytesPerSecond: Int64 = 0, parent: BandwidthLimiter? = nil) {
        self.limitBytesPerSecond = max(0, limitBytesPerSecond)
        self.parent = parent
    }

    public var limit: Int64 {
        lock.lock()
        defer { lock.unlock() }
        return limitBytesPerSecond
    }

    public var hasLimit: Bool {
        limit > 0 || parent?.hasLimit == true
    }

    public func setLimit(_ bytesPerSecond: Int64) {
        lock.lock()
        limitBytesPerSecond = max(0, bytesPerSecond)
        nextSlotStart = Date()
        lock.unlock()
    }

    /// Returns how long the caller must hold this chunk before processing it.
    /// Chunks are assigned consecutive virtual time slots, so concurrent segments
    /// share one global rate instead of each receiving the full limit.
    public func reserve(bytes: Int64) -> TimeInterval {
        guard bytes > 0 else { return 0 }
        let parentWait = parent?.reserve(bytes: bytes) ?? 0
        lock.lock()
        defer { lock.unlock() }
        guard limitBytesPerSecond > 0 else { return parentWait }

        let now = Date()
        if nextSlotStart < now {
            nextSlotStart = now
        }
        let duration = Double(bytes) / Double(limitBytesPerSecond)
        let wait = nextSlotStart.timeIntervalSince(now) + duration
        nextSlotStart = nextSlotStart.addingTimeInterval(duration)
        return max(wait, parentWait)
    }
}
