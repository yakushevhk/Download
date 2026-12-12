import Foundation

public final class BandwidthLimiter: @unchecked Sendable {
    private let lock = NSLock()
    private var nextSlotStart = Date()
    private var limitBytesPerSecond: Int64

    public init(limitBytesPerSecond: Int64 = 0) {
        self.limitBytesPerSecond = max(0, limitBytesPerSecond)
    }

    public var limit: Int64 {
        lock.lock()
        defer { lock.unlock() }
        return limitBytesPerSecond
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
        lock.lock()
        defer { lock.unlock() }
        guard limitBytesPerSecond > 0 else { return 0 }

        let now = Date()
        if nextSlotStart < now {
            nextSlotStart = now
        }
        let duration = Double(bytes) / Double(limitBytesPerSecond)
        let wait = nextSlotStart.timeIntervalSince(now) + duration
        nextSlotStart = nextSlotStart.addingTimeInterval(duration)
        return wait
    }
}
