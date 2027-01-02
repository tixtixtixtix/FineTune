import Foundation
import os

// A single long-lived control queue, even across engine disable/re-enable. Tap IO and
// tap lifetime management stay on their existing separate queues; none waits on this queue.
enum DropletHALControl {
    static let queue = DispatchQueue(label: "AdvancedAudioControl.HALControl", qos: .userInitiated)
}

final class DropletHALCancellation: Sendable {
    private let cancelled = OSAllocatedUnfairLock(initialState: false)
    var isCancelled: Bool { cancelled.withLock { $0 } }
    func cancel() { cancelled.withLock { $0 = true } }
}

/// Single flight with one merged pending value. Only the main actor edits scheduling
/// state; the worker runs synchronous HAL APIs without holding any application lock.
@MainActor
final class DropletHALRefresh<Input: Sendable, Output: Sendable> {
    private let queue: DispatchQueue
    private let delay: DispatchTimeInterval
    private let merge: (inout Input, Input) -> Void
    private let work: @Sendable (Input, DropletHALCancellation) -> Output
    private let publish: (Output) -> Void
    private var generation: UInt64 = 0
    private var lifetime = DropletHALCancellation()
    private var pending: Input?
    private var scheduled = false
    private(set) var isRunning = false

    init(queue: DispatchQueue = DropletHALControl.queue, delay: DispatchTimeInterval,
         merge: @escaping (inout Input, Input) -> Void,
         work: @escaping @Sendable (Input, DropletHALCancellation) -> Output,
         publish: @escaping (Output) -> Void) {
        self.queue = queue
        self.delay = delay
        self.merge = merge
        self.work = work
        self.publish = publish
    }

    func submit(_ input: Input, invalidating: Bool = true) {
        if invalidating { generation &+= 1 }
        if let previous = pending {
            var merged = previous
            merge(&merged, input)
            pending = merged
        } else {
            pending = input
        }
        schedule()
    }

    /// Cancels work not yet started and suppresses old results. An in-flight call
    /// still owns the flight until it returns; a timeout cannot cancel CoreAudio.
    func cancel() {
        generation &+= 1
        pending = nil
        lifetime.cancel()
        lifetime = DropletHALCancellation()
    }

    private func schedule() {
        guard !isRunning, !scheduled, pending != nil else { return }
        scheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.scheduled = false
            self.start()
        }
    }

    private func start() {
        guard let input = pending, !isRunning else { return }
        pending = nil
        isRunning = true
        let revision = generation
        let token = lifetime
        let operation = work
        queue.async { [weak self] in
            let result = token.isCancelled ? nil : operation(input, token)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isRunning = false
                if revision == self.generation, let result {
                    self.publish(result)
                }
                self.schedule()
            }
        }
    }
}
