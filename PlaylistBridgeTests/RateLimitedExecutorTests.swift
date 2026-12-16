import XCTest
@testable import PlaylistBridge

final class RateLimitedExecutorTests: XCTestCase {
    func testBoundedConcurrencyRespectsMaxLimitOfThree() async throws {
        actor ConcurrencyTracker {
            var current = 0
            var maxObserved = 0

            func enter() {
                current += 1
                maxObserved = max(maxObserved, current)
            }

            func exit() {
                current -= 1
            }

            func peak() -> Int { maxObserved }
        }

        let executor = RateLimitedExecutor(maxConcurrency: 3, minIntervalNanoseconds: 20_000_000, maxRetries: 1, baseBackoffSeconds: 0.05)
        let tracker = ConcurrencyTracker()

        try await withThrowingTaskGroup(of: Int.self) { group in
            for idx in 0..<9 {
                group.addTask {
                    try await executor.execute {
                        await tracker.enter()
                        try await Task.sleep(nanoseconds: 60_000_000)
                        await tracker.exit()
                        return idx
                    }
                }
            }
            var count = 0
            for try await _ in group {
                count += 1
            }
            XCTAssertEqual(count, 9)
        }

        let peak = await tracker.peak()
        XCTAssertLessThanOrEqual(peak, 3)
        XCTAssertGreaterThanOrEqual(peak, 2)
    }

    func testExponentialBackoffRetriesOnHTTP429AndSucceeds() async throws {
        actor AttemptCounter {
            var attempts = 0
            func next() -> Int {
                attempts += 1
                return attempts
            }
        }

        let executor = RateLimitedExecutor(maxConcurrency: 3, minIntervalNanoseconds: 10_000_000, maxRetries: 3, baseBackoffSeconds: 0.05)
        let counter = AttemptCounter()

        let result: String = try await executor.execute {
            let attempt = await counter.next()
            if attempt < 3 {
                throw HTTPRateLimitError(statusCode: 429, retryAfterSeconds: 0.05, message: "Too Many Requests")
            }
            return "recovered"
        }

        XCTAssertEqual(result, "recovered")
        let finalAttempts = await counter.attempts
        XCTAssertEqual(finalAttempts, 3)
    }
}
