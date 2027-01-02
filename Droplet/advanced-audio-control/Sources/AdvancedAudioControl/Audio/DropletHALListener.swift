import AudioToolbox
import Foundation
import os

/// Dropping the engine's token disables delivery immediately. Registration and
/// matching removal run FIFO on the control queue, never the notification queue.
@MainActor
final class DropletHALListener {
    private nonisolated static let deliveryQueue = DispatchQueue(label: "AdvancedAudioControl.HALNotifications")

    // Keep the original Objective-C block identity for the matching remove call.
    private typealias Block = @convention(block) @Sendable (UInt32, UnsafePointer<AudioObjectPropertyAddress>) -> Void

    private final class Registration: @unchecked Sendable {
        let object: AudioObjectID
        let selector: AudioObjectPropertySelector
        let scope: AudioObjectPropertyScope
        let block: Block
        let cancelled = DropletHALCancellation()
        let failed = OSAllocatedUnfairLock(initialState: false)
        // Only accessed on the control queue.
        var isRegistered = false

        init(object: AudioObjectID, selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope, block: @escaping Block) {
            self.object = object
            self.selector = selector
            self.scope = scope
            self.block = block
        }

        var address: AudioObjectPropertyAddress {
            AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        }
    }

    private let handler: @MainActor @Sendable () -> Void
    private var registration: Registration?
    var registrationFailed: Bool { registration?.failed.withLock { $0 } ?? false }

    init(
        _ object: AudioObjectID,
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        handler: @escaping @MainActor @Sendable () -> Void
    ) {
        self.handler = handler
        let registration = Registration(object: object, selector: selector, scope: scope, block: Self.makeBlock(self))
        self.registration = registration
        DropletHALControl.queue.async {
            guard !registration.cancelled.isCancelled else { return }
            var address = registration.address
            guard AudioObjectHasProperty(object, &address), !registration.cancelled.isCancelled else { return }
            let status = AudioObjectAddPropertyListenerBlock(object, &address, Self.deliveryQueue, registration.block)
            registration.isRegistered = status == noErr
            registration.failed.withLock { $0 = status != noErr }
            dropletHALLog.debug("Listener add object=\(object) selector=\(selector) scope=\(scope) status=\(status)")
        }
    }

    deinit {
        guard let registration else { return }
        registration.cancelled.cancel()
        DropletHALControl.queue.async {
            guard registration.isRegistered else { return }
            var address = registration.address
            let status = AudioObjectRemovePropertyListenerBlock(
                registration.object, &address, Self.deliveryQueue, registration.block
            )
            registration.isRegistered = false
            dropletHALLog.debug("Listener removed object=\(registration.object) selector=\(registration.selector) scope=\(registration.scope) status=\(status)")
        }
    }

    private nonisolated static func makeBlock(_ listener: DropletHALListener) -> Block {
        let pending = OSAllocatedUnfairLock(initialState: false)
        return { [weak listener] _, _ in
            let schedule = pending.withLock { queued in
                if queued { return false }
                queued = true
                return true
            }
            guard schedule else { return }
            // The lock never spans a HAL API, and neither queue waits for main.
            DispatchQueue.main.async { [weak listener] in
                pending.withLock { $0 = false }
                listener?.handler()
            }
        }
    }
}
