import Foundation
import os

/// Deterministic worker checks: a semaphore models a HAL call which cannot be cancelled.
@main struct HALRefreshChecks {
    static func main() async throws {
        let entered = OSAllocatedUnfairLock(initialState: [Int]())
        let cancelled = OSAllocatedUnfairLock(initialState: [Int]())
        let release = DispatchSemaphore(value: 0)
        let queue = DispatchQueue(label: "AAC test worker")
        var displayed = [0] // last valid snapshot
        let refresh = DropletHALRefresh<Int, Int?>(queue: queue, delay: .milliseconds(0), merge: { $0 = $1 },
            work: { request, lifetime in
                dispatchPrecondition(condition: .onQueue(queue))
                entered.withLock { $0.append(request) }
                if request == 1 || request == 502 { release.wait() }
                if lifetime.isCancelled { cancelled.withLock { $0.append(request) } }
                return request == 501 ? nil : request
            }, publish: { value in
                if let value { displayed.append(value) }
            }
        )

        refresh.submit(1)
        try await until { entered.withLock { $0 == [1] } }
        for number in 2...500 { refresh.submit(number) }
        precondition(displayed == [0] && entered.withLock { $0 == [1] })
        release.signal()
        try await until { displayed == [0, 500] }
        precondition(entered.withLock { $0 == [1, 500] }, "Topology burst must produce one follow-up")

        refresh.submit(501)
        try await until { entered.withLock { $0.last == 501 } && !refresh.isRunning }
        precondition(displayed == [0, 500], "Failed discovery must keep the last valid snapshot")

        refresh.submit(502)
        try await until { entered.withLock { $0.last == 502 } }
        refresh.submit(503)
        refresh.cancel()
        refresh.submit(504) // simulate re-enable before the old HAL call returns
        precondition(refresh.isRunning && displayed == [0, 500])
        precondition(entered.withLock { !$0.contains(504) })
        release.signal()
        try await until { displayed == [0, 500, 504] }
        precondition(entered.withLock { $0 == [1, 500, 501, 502, 504] })
        precondition(cancelled.withLock { $0 == [502] })

        refresh.submit(505)
        refresh.cancel() // cancel even if a drain has been scheduled, but not yet started
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { queue.async { DispatchQueue.main.async { c.resume() } } }
        }
        precondition(entered.withLock { !$0.contains(505) })
        print("PASS: 499 topology requests coalesced; stale/failed snapshots rejected; main responsive during block; shutdown/re-enable waits for the same worker")
    }

    @MainActor private static func until(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            precondition(ContinuousClock.now < deadline, "Worker check timed out")
            try await Task.sleep(for: .milliseconds(2))
        }
    }
}
