import Foundation

public protocol RetryableRateLimitError: Error, Sendable {
    var isRateLimitedOrTransient: Bool { get }
    var retryAfterSeconds: TimeInterval? { get }
}

public struct HTTPRateLimitError: RetryableRateLimitError, LocalizedError, Sendable {
    public let statusCode: Int
    public let retryAfterSeconds: TimeInterval?
    public let message: String

    public var isRateLimitedOrTransient: Bool {
        statusCode == 429 || (500...504).contains(statusCode)
    }

    public var errorDescription: String? {
        message
    }

    public init(statusCode: Int, retryAfterSeconds: TimeInterval? = nil, message: String) {
        self.statusCode = statusCode
        self.retryAfterSeconds = retryAfterSeconds
        self.message = message
    }
}

/// Per-platform actor enforcing bounded concurrency, minimum inter-request launch interval,
/// and exponential backoff retries on HTTP 429 or transient 5xx responses.
public actor RateLimitedExecutor {
    private let maxConcurrency: Int
    private let minIntervalNanoseconds: UInt64
    private let maxRetries: Int
    private let baseBackoffSeconds: Double

    private var activeCount: Int = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var nextAllowedLaunchUptimeNs: UInt64 = 0

    public init(
        maxConcurrency: Int = 3,
        minIntervalNanoseconds: UInt64 = 200_000_000,
        maxRetries: Int = 3,
        baseBackoffSeconds: Double = 1.0
    ) {
        self.maxConcurrency = max(1, maxConcurrency)
        self.minIntervalNanoseconds = minIntervalNanoseconds
        self.maxRetries = max(0, maxRetries)
        self.baseBackoffSeconds = max(0.05, baseBackoffSeconds)
    }

    public func execute<T: Sendable>(
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        var attempt = 0
        while true {
            try Task.checkCancellation()

            await acquireSlotAndWaitInterval()
            do {
                let value = try await operation()
                releaseSlot()
                return value
            } catch {
                releaseSlot()

                if attempt < maxRetries,
                   let retryable = error as? any RetryableRateLimitError,
                   retryable.isRateLimitedOrTransient {
                    let delaySeconds = computeBackoff(attempt: attempt, retryAfter: retryable.retryAfterSeconds)
                    attempt += 1
                    try await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
                    continue
                }
                throw error
            }
        }
    }

    private func acquireSlotAndWaitInterval() async {
        if activeCount >= maxConcurrency {
            await withCheckedContinuation { continuation in
                waiters.append(continuation)
            }
        }
        activeCount += 1

        let now = DispatchTime.now().uptimeNanoseconds
        let scheduled = max(now, nextAllowedLaunchUptimeNs)
        nextAllowedLaunchUptimeNs = scheduled + minIntervalNanoseconds

        if scheduled > now {
            let waitNs = scheduled - now
            try? await Task.sleep(nanoseconds: waitNs)
        }
    }

    private func releaseSlot() {
        activeCount = max(0, activeCount - 1)
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.resume()
        }
    }

    private func computeBackoff(attempt: Int, retryAfter: TimeInterval?) -> Double {
        if let retryAfter, retryAfter > 0 {
            return min(retryAfter, 30.0)
        }
        let exp = baseBackoffSeconds * pow(2.0, Double(attempt))
        let jitter = Double.random(in: 0...(baseBackoffSeconds * 0.25))
        return exp + jitter
    }
}
