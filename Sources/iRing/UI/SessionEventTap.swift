import CoreGraphics
import Foundation
import iRingCore

/// Both input controllers install their taps on the main run loop.
@MainActor
final class SessionEventTap {
    private(set) var port: CFMachPort?
    private var source: CFRunLoopSource?
    private var lastRetry: TimeInterval?
    private var retryPending = false

    deinit {
        if let port { CFMachPortInvalidate(port) }
    }

    func install(_ tap: CFMachPort) {
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        self.port = tap
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    func invalidate() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let port { CFMachPortInvalidate(port) }
        source = nil
        port = nil
        retryPending = false
        lastRetry = nil
    }

    func disabled(_ reason: CGEventType, coordinator: StageCoordinator, setActive: @escaping (Bool) -> Void) {
        guard let tap = port else { return }
        setActive(false)
        // Respect user disables. A slow callback gets one delayed retry, never a tight loop.
        guard reason == .tapDisabledByTimeout, !retryPending,
              lastRetry.map({ ProcessInfo.processInfo.systemUptime - $0 >= 10 }) ?? true
        else {
            retryPending = false
            return
        }
        retryPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.port === tap, self.retryPending else { return }
            self.retryPending = false
            coordinator.refreshAccessibilityTrust()
            guard coordinator.isAccessibilityTrusted, self.port === tap, CFMachPortIsValid(tap) else { return }
            self.lastRetry = ProcessInfo.processInfo.systemUptime
            CGEvent.tapEnable(tap: tap, enable: true)
            setActive(CGEvent.tapIsEnabled(tap: tap))
        }
    }
}
