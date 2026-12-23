import AppKit

/// Hides the mouse pointer during a drag, even though another app is in front.
///
/// macOS ignores `NSCursor` and `CGDisplayHideCursor` from a background app unless its window server
/// connection has asked to set the cursor in the background.
@MainActor
final class PointerHider {
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias SetProperty = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32

    private static let worksInBackground: Bool = {
        let handle = UnsafeMutableRawPointer(bitPattern: -2)
        guard let connection = dlsym(handle, "CGSMainConnectionID"), let set = dlsym(handle, "CGSSetConnectionProperty") else { return false }
        let id = unsafeBitCast(connection, to: MainConnection.self)()
        return unsafeBitCast(set, to: SetProperty.self)(id, id, "SetsCursorInBackground" as CFString, kCFBooleanTrue) == 0
    }()

    private(set) var isHidden = false
    private var releaseCheck: Timer?

    func hide() {
        guard !isHidden, Self.worksInBackground, CGDisplayHideCursor(CGMainDisplayID()) == .success else { return }
        isHidden = true
        // A drag can end without telling us. The pointer must never stay hidden once the button is up.
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                if !CGEventSource.buttonState(.combinedSessionState, button: .left) { self?.show() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        releaseCheck = timer
    }

    func show() {
        releaseCheck?.invalidate()
        releaseCheck = nil
        // Hides are counted, so each one is undone exactly once.
        guard isHidden else { return }
        isHidden = false
        CGDisplayShowCursor(CGMainDisplayID())
    }
}
