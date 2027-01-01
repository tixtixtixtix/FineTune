import AudioToolbox
import Foundation
import os

/// The engine owns a token for as long as it wants notifications. HAL never owns
/// the token, so dropping it also invalidates any notification already enqueued to main.
@MainActor
final class DropletHALListener {
    private nonisolated static let deliveryQueue = DispatchQueue(label: "AdvancedAudioControl.HALNotifications")

    // Keep the original Objective-C block identity for the matching remove call.
    private typealias Block = @convention(block) @Sendable (UInt32, UnsafePointer<AudioObjectPropertyAddress>) -> Void

    private struct Registration: Sendable {
        let object: AudioObjectID
        let selector: AudioObjectPropertySelector
        let scope: AudioObjectPropertyScope
        let block: Block

        var address: AudioObjectPropertyAddress {
            AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        }
    }

    private let handler: @MainActor @Sendable () -> Void
    private var registration: Registration?

    init?(
        _ object: AudioObjectID,
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        handler: @escaping @MainActor @Sendable () -> Void
    ) {
        self.handler = handler
        let registration = Registration(object: object, selector: selector, scope: scope, block: Self.makeBlock(self))
        var address = registration.address
        guard AudioObjectHasProperty(object, &address),
              AudioObjectAddPropertyListenerBlock(object, &address, Self.deliveryQueue, registration.block) == noErr else {
            return nil
        }
        self.registration = registration
        dropletHALLog.debug("Listener added object=\(object) selector=\(selector) scope=\(scope)")
    }

    deinit {
        guard let registration else { return }
        // HAL can wait for an in-flight notification during unregister. Neither the
        // main actor nor the notification's delivery queue may wait for this call.
        DropletCoreAudioTap.lifecycleQueue.async {
            var address = registration.address
            let status = AudioObjectRemovePropertyListenerBlock(
                registration.object, &address, Self.deliveryQueue, registration.block
            )
            dropletHALLog.debug("Listener removed object=\(registration.object) selector=\(registration.selector) scope=\(registration.scope) status=\(status)")
        }
    }

    private nonisolated static func makeBlock(_ listener: DropletHALListener) -> Block {
        { [weak listener] _, _ in
            // Even when HAL delivers synchronously, this queue never waits on main.
            DispatchQueue.main.async { [weak listener] in listener?.handler() }
        }
    }
}
