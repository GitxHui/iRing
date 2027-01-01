import AppKit
import ApplicationServices
import CoreGraphics
import ObjectiveC

/// Finds an app's windows wherever they are, including on desktops (Spaces) that are not showing.
///
/// `kAXWindowsAttribute` leaves out windows on other Spaces. Treating that as "no windows" and
/// reopening the app makes macOS jump to the Space the app is on, so split fills look further.
extension AXWindowController {

    /// What decides which of an app's windows should fill an empty split slot.
    public struct FillWindowTraits: Equatable, Sendable {
        public var isFullScreen: Bool
        public var isMinimized: Bool
        public var isOnVisibleSpace: Bool
        public var isOnTargetScreen: Bool
        public var isFocused: Bool
        public var area: CGFloat

        public init(
            isFullScreen: Bool = false,
            isMinimized: Bool = false,
            isOnVisibleSpace: Bool = false,
            isOnTargetScreen: Bool = false,
            isFocused: Bool = false,
            area: CGFloat = 0
        ) {
            self.isFullScreen = isFullScreen
            self.isMinimized = isMinimized
            self.isOnVisibleSpace = isOnVisibleSpace
            self.isOnTargetScreen = isOnTargetScreen
            self.isFocused = isFocused
            self.area = area
        }
    }

    /// Prefers the window that takes the least disruption to bring here.
    public static func bestFillWindowIndex(_ windows: [FillWindowTraits]) -> Int? {
        func rank(_ w: FillWindowTraits) -> [Double] {
            let flags: [Bool] = [
                !w.isFullScreen,
                !w.isMinimized,
                w.isOnVisibleSpace,
                w.isOnVisibleSpace && w.isOnTargetScreen,
                w.isFocused
            ]
            return flags.map { $0 ? 1 : 0 } + [Double(w.area)]
        }
        return windows.indices.max { rank(windows[$0]).lexicographicallyPrecedes(rank(windows[$1])) }
    }

    // MARK: - Window identity

    private typealias GetWindowFn = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private typealias CreateWithTokenFn = @convention(c) (CFData) -> Unmanaged<AXUIElement>?

    // Not in the public headers, so look them up at run time and carry on without them if they go away.
    private static let getWindowFn: GetWindowFn? = symbol("_AXUIElementGetWindow")
    private static let createWithTokenFn: CreateWithTokenFn? = symbol("_AXUIElementCreateWithRemoteToken")

    private typealias ConnectionFn = @convention(c) () -> Int32
    private typealias WindowSpacesFn = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private typealias DisplaySpacesFn = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private static let connectionFn: ConnectionFn? = symbol("CGSMainConnectionID")
    private static let windowSpacesFn: WindowSpacesFn? = symbol("CGSCopySpacesForWindows")
    private static let displaySpacesFn: DisplaySpacesFn? = symbol("CGSCopyManagedDisplaySpaces")

    private static func displaySpaces() -> [[String: Any]]? {
        guard let connectionFn, let displaySpacesFn else { return nil }
        return displaySpacesFn(connectionFn())?.takeRetainedValue() as? [[String: Any]]
    }

    private static func spaces(of number: CGWindowID) -> [NSNumber]? {
        guard let connectionFn, let windowSpacesFn,
              let ids = windowSpacesFn(connectionFn(), 7, [NSNumber(value: number)] as CFArray)?
                  .takeRetainedValue() as? [NSNumber], !ids.isEmpty
        else { return nil }
        return ids
    }

    private static func belongsToVisibleSpace(_ number: CGWindowID) -> Bool? {
        guard let displays = displaySpaces(), let ids = spaces(of: number) else { return nil }
        let visible = displays.compactMap { ($0["Current Space"] as? [String: Any])?["ManagedSpaceID"] as? NSNumber }
        guard !visible.isEmpty else { return nil }
        return ids.contains(where: visible.contains)
    }

    /// Keep the initiating desktop through picker collection, application launch and delayed retries.
    public struct SplitDesktop: Sendable {
        let screenID: String
        let id: UInt64?

        public init(screenID: String) {
            self.screenID = screenID
            id = currentDesktopID(on: screenID)
        }

        public var isCurrent: Bool { currentDesktopID(on: screenID) == id }

        func contains(_ window: AXUIElement, pid: pid_t) -> Bool {
            guard let id, let number = windowNumber(of: window) else {
                return isOnVisibleSpace(window, pid: pid)
            }
            return spaces(of: number)?.contains(NSNumber(value: id)) == true
        }
    }

    /// The display under the pointer and the display receiving a split can be different.
    public static func currentDesktopID(on screenID: String) -> UInt64? {
        guard let displays = displaySpaces(), let displayID = UInt32(screenID),
              let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue()
        else { return nil }
        let identifier = CFUUIDCreateString(nil, uuid) as String
        let display = displays.first { ($0["Display Identifier"] as? String)?.caseInsensitiveCompare(identifier) == .orderedSame }
            ?? (displays.count == 1 ? displays.first : nil)
        guard let current = display?["Current Space"] as? [String: Any],
              current["type"] as? Int == 0,
              let id = current["ManagedSpaceID"] as? NSNumber, id.uint64Value > 0
        else { return nil }
        return id.uint64Value
    }

    // SkyLight moves a single window asynchronously. Require the known ObjC signatures and
    // check the window's real Space again after dispatch before touching its geometry.
    private static let moveToDesktop: ((CGWindowID, UInt64) -> Bool)? = {
        let make = NSSelectorFromString("initWithWindows:spaceID:")
        let perform = NSSelectorFromString("performWithWMBridgeDelegate")
        guard let cls = NSClassFromString("SLSBridgedMoveWindowsToManagedSpaceOperation"),
              let initializer = class_getInstanceMethod(cls, make),
              let operation = class_getInstanceMethod(cls, perform),
              method_getTypeEncoding(initializer).map({ String(cString: $0) }) == "@32@0:8@16Q24",
              method_getTypeEncoding(operation).map({ String(cString: $0) }) == "v16@0:8"
        else { return nil }
        typealias Init = @convention(c) (Unmanaged<AnyObject>, Selector, NSArray, UInt64) -> Unmanaged<AnyObject>?
        typealias Perform = @convention(c) (AnyObject, Selector) -> Void
        let create = unsafeBitCast(method_getImplementation(initializer), to: Init.self)
        let invoke = unsafeBitCast(method_getImplementation(operation), to: Perform.self)
        return { number, desktopID in
            guard let raw = class_createInstance(cls, 0),
                  let request = create(.passRetained(raw as AnyObject), make, [NSNumber(value: number)], desktopID)?
                      .takeRetainedValue()
            else { return false }
            invoke(request, perform)
            return true
        }
    }()

    @MainActor
    static func requestDesktopMove(_ window: AXUIElement, to desktopID: UInt64) -> Bool {
        guard let number = windowNumber(of: window), let ids = spaces(of: number),
              ids.count == 1, ids[0].uint64Value != desktopID else { return false }
        return moveToDesktop?(number, desktopID) == true
    }

    private static func symbol<T>(_ name: String) -> T? {
        guard let pointer = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil }
        return unsafeBitCast(pointer, to: T.self)
    }

    public static func windowNumber(of window: AXUIElement) -> CGWindowID? {
        var number: CGWindowID = 0
        guard let getWindowFn, getWindowFn(window, &number) == .success, number != 0 else { return nil }
        return number
    }

    /// Whether the window is on a Space that is showing now.
    public static func isOnVisibleSpace(_ window: AXUIElement, pid: pid_t) -> Bool {
        if let number = windowNumber(of: window) {
            return belongsToVisibleSpace(number) ?? (windowFrameIfOnScreen(number) != nil)
        }
        guard let f = frame(of: window) else { return false }
        return onScreenWindowFramesQuartz(for: pid).contains { other in
            let moved = abs(other.minX - f.minX) + abs(other.minY - f.minY)
            let resized = abs(other.width - f.width) + abs(other.height - f.height)
            return moved + resized <= 8
        }
    }

    private static func windowFrameIfOnScreen(_ number: CGWindowID) -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
              let info = list.first(where: { $0[kCGWindowNumber as String] as? CGWindowID == number }),
              let bounds = info[kCGWindowBounds as String] as? NSDictionary
        else { return nil }
        return CGRect(dictionaryRepresentation: bounds)
    }

    /// Preview availability only. Placement always checks actual arrival.
    public static func canShowOnThisDesktop(
        isOnVisibleSpace: Bool, isMinimized: Bool, displayCount: Int, supportsDesktopMove: Bool
    ) -> Bool {
        isOnVisibleSpace || isMinimized || supportsDesktopMove || displayCount > 1
    }

    public static var supportsDesktopMove: Bool {
        moveToDesktop != nil && windowSpacesFn != nil && displaySpacesFn != nil && getWindowFn != nil
    }

    // MARK: - Going to a window on another desktop

    private typealias ProcessForPIDFn = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus
    private typealias SetFrontFn = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, CGWindowID, UInt32) -> CGError
    private typealias PostRecordFn = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutablePointer<UInt8>) -> CGError
    private static let processForPIDFn: ProcessForPIDFn? = symbol("GetProcessForPID")
    private static let setFrontFn: SetFrontFn? = symbol("_SLPSSetFrontProcessWithOptions")
    private static let postRecordFn: PostRecordFn? = symbol("SLPSPostEventRecordTo")

    /// Brings an app forward by one particular window, so macOS goes to that window's desktop.
    /// Activating the app is not enough: with another of its windows here, macOS stays put.
    /// Returns `false` when the system does not offer this.
    @MainActor
    static func goToDesktop(of window: AXUIElement, app: NSRunningApplication) -> Bool {
        guard let processForPIDFn, let setFrontFn, let postRecordFn, let number = windowNumber(of: window) else { return false }
        if app.isHidden { app.unhide() }
        var process = ProcessSerialNumber()
        guard processForPIDFn(app.processIdentifier, &process) == noErr else { return false }
        let userGenerated: UInt32 = 0x200
        guard setFrontFn(&process, number, userGenerated) == .success else { return false }
        // The press and release that make this one the key window.
        for phase: UInt8 in [1, 2] {
            var record = [UInt8](repeating: 0, count: 0xf8)
            record[0x04] = 0xf8
            record[0x08] = phase
            record[0x3a] = 0x10
            for i in 0x20..<0x30 { record[i] = 0xff }
            withUnsafeBytes(of: number) { bytes in for i in 0..<4 { record[0x3c + i] = bytes[i] } }
            _ = postRecordFn(&process, &record)
        }
        // Raising is what makes macOS change desktops. The steps above only choose the window.
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        raise(window)
        return true
    }

    // MARK: - Lookup

    /// The app's standard windows on every Space.
    static func standardWindowsOnAllSpaces(for pid: pid_t) -> [AXUIElement] {
        let axApp = applicationElement(for: pid)
        var all = copyWindows(axApp) ?? []
        // The focused and main windows are reported even when they are on another Space.
        for attribute in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            if let window = copyElementAttribute(axApp, attribute as CFString),
               !all.contains(where: { CFEqual($0, window) }) {
                all.append(window)
            }
        }
        let standard = all.filter(isCandidateMainWindow)
        if !standard.isEmpty { return standard }
        let elsewhere = windowsByElementID(for: pid)
        if !elsewhere.isEmpty { return elsewhere }
        // Hidden and minimized windows can report themselves as dialogs.
        return all.filter { window in
            var subrole: CFTypeRef?
            AXUIElementCopyAttributeValue(window, kAXSubroleAttribute as CFString, &subrole)
            guard subrole as? String == kAXDialogSubrole, let f = frame(of: window) else { return false }
            return f.width >= 300 && f.height >= 200
        }
    }

    /// The app's windows on desktops that are not showing, which its own window list leaves out.
    static func windowsOnOtherDesktops(for pid: pid_t, known: [AXUIElement]) -> [AXUIElement] {
        guard let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        let knownNumbers = Set(known.compactMap { windowNumber(of: $0) })
        let missing = Set(list.compactMap { info -> CGWindowID? in
            guard info[kCGWindowOwnerPID as String] as? pid_t == pid,
                  info[kCGWindowLayer as String] as? Int == 0,
                  let number = info[kCGWindowNumber as String] as? CGWindowID, !knownNumbers.contains(number),
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds), frame.width >= 200, frame.height >= 140,
                  belongsToVisibleSpace(number) == false
            else { return nil }
            return number
        })
        guard !missing.isEmpty else { return [] }
        return windowsByElementID(for: pid, wanted: missing)
    }

    /// Last resort: asks for the app's elements by number, within a fixed time budget.
    /// With `wanted`, returns only those windows and stops once it has them all.
    private static func windowsByElementID(for pid: pid_t, wanted: Set<CGWindowID>? = nil) -> [AXUIElement] {
        guard let createWithTokenFn else { return [] }
        var remaining = wanted
        let deadline = ProcessInfo.processInfo.systemUptime + 0.1
        var found: [AXUIElement] = []
        for id in UInt64(0)..<1000 {
            if ProcessInfo.processInfo.systemUptime > deadline { break }
            var token = Data()
            withUnsafeBytes(of: pid) { token.append(contentsOf: $0) }
            withUnsafeBytes(of: Int32(0)) { token.append(contentsOf: $0) }
            withUnsafeBytes(of: Int32(0x636f636f)) { token.append(contentsOf: $0) }
            withUnsafeBytes(of: id) { token.append(contentsOf: $0) }
            guard let element = createWithTokenFn(token as CFData)?.takeRetainedValue() else { continue }
            AXUIElementSetMessagingTimeout(element, 0.02)
            if let number = windowNumber(of: element), remaining?.contains(number) ?? true, isCandidateMainWindow(element) {
                remaining?.remove(number)
                AXUIElementSetMessagingTimeout(element, 0.04)
                found.append(element)
                if remaining?.isEmpty == true { break }
            }
        }
        return found
    }

    /// The window of `pid` that should fill an empty slot on `screen`.
    static func windowForSplitFill(
        pid: pid_t,
        on screen: DisplayGeometry.ScreenInfo?,
        excluding excluded: CGWindowID? = nil
    ) -> AXUIElement? {
        let known = standardWindowsOnAllSpaces(for: pid)
        var windows = known.filter { excluded == nil || windowNumber(of: $0) != excluded }
        if windows.isEmpty, excluded != nil {
            windows = windowsOnOtherDesktops(for: pid, known: known).filter { windowNumber(of: $0) != excluded }
        }
        guard windows.count > 1 else { return windows.first }
        let focused = copyElementAttribute(applicationElement(for: pid), kAXFocusedWindowAttribute as CFString)
        let screens = DisplayGeometry.allScreens()
        let traits = windows.map { window -> FillWindowTraits in
            let f = frame(of: window) ?? .zero
            return FillWindowTraits(
                isFullScreen: isFullScreen(window),
                isMinimized: isMinimized(window),
                isOnVisibleSpace: isOnVisibleSpace(window, pid: pid),
                isOnTargetScreen: screen != nil && DisplayGeometry.screen(containingQuartzRect: f, screens: screens)?.id == screen?.id,
                isFocused: focused.map { CFEqual($0, window) } ?? false,
                area: f.width * f.height
            )
        }
        return bestFillWindowIndex(traits).map { windows[$0] }
    }

    // MARK: - Open slot for a chosen window

    /// The open split slot a specific window should fill, or `nil` when it is the split's own window
    /// or already sits on top of the split.
    public static func resolveOpenSlot(
        forWindow number: CGWindowID,
        in frontToBackWindows: [OnScreenWindowSnapshot],
        visibleFrameQuartz vis: CGRect,
        excludingPID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) -> ComplementaryFillTarget? {
        // With the chosen window left out below, its partner in a complete split would look unpaired.
        let formed = resolveFormedSplitWindowSnapshots(in: frontToBackWindows, visibleFrameQuartz: vis, excludingPID: excludingPID)
        guard formed.isEmpty,
              let slot = resolveOpenComplementarySlot(
                  in: frontToBackWindows,
                  visibleFrameQuartz: vis,
                  excludingPID: excludingPID,
                  ignoreWindowNumber: number
              )
        else { return nil }
        if let chosen = frontToBackWindows.firstIndex(where: { $0.windowNumber == number }),
           let anchor = frontToBackWindows.firstIndex(where: { $0.windowNumber == slot.anchor.windowNumber }),
           chosen < anchor {
            let overlap = frontToBackWindows[chosen].frameQuartz.intersection(slot.anchor.frameQuartz)
            let anchorArea = max(1, slot.anchor.frameQuartz.width * slot.anchor.frameQuartz.height)
            if !overlap.isNull, overlap.width * overlap.height / anchorArea >= 0.85 { return nil }
        }
        // Ignoring the split's own window can turn up an older split buried behind it.
        let withChosen = resolveOpenComplementarySlot(in: frontToBackWindows, visibleFrameQuartz: vis, excludingPID: excludingPID)
        return withChosen?.anchor.windowNumber == number ? nil : slot
    }

    static func detectOpenSlot(forWindow number: CGWindowID, on screen: DisplayGeometry.ScreenInfo) -> ComplementaryFillTarget? {
        resolveOpenSlot(forWindow: number, in: onScreenWindowSnapshots(), visibleFrameQuartz: screen.visibleFrameQuartz)
    }

    // MARK: - The side left empty by a split

    /// The rest of the screen next to a split frame: the other half, or for a quarter the one above or below it.
    public static func splitComplementFrame(of frame: CGRect, visibleFrameQuartz vis: CGRect, tolerance t: CGFloat = 16) -> CGRect? {
        guard vis.width > 1, vis.height > 1 else { return nil }
        let left = abs(frame.minX - vis.minX) <= t, right = abs(frame.maxX - vis.maxX) <= t
        let top = abs(frame.minY - vis.minY) <= t, bottom = abs(frame.maxY - vis.maxY) <= t
        let partial: ClosedRange<CGFloat> = 0.2...0.8

        if top, bottom, left != right, partial.contains(frame.width / vis.width) {
            return left
                ? CGRect(x: frame.maxX, y: vis.minY, width: vis.maxX - frame.maxX, height: vis.height)
                : CGRect(x: vis.minX, y: vis.minY, width: frame.minX - vis.minX, height: vis.height)
        }
        guard top != bottom, left || right, partial.contains(frame.height / vis.height) else { return nil }
        if left != right, !partial.contains(frame.width / vis.width) { return nil }
        return top
            ? CGRect(x: frame.minX, y: frame.maxY, width: frame.width, height: vis.maxY - frame.maxY)
            : CGRect(x: frame.minX, y: vis.minY, width: frame.width, height: frame.minY - vis.minY)
    }

    /// Whether a window is already tiled into `slot`. Bigger windows behind the split do not count.
    public static func isSplitSlotOccupied(
        _ slot: CGRect,
        in frontToBackWindows: [OnScreenWindowSnapshot],
        excludingPID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) -> Bool {
        let area = max(1, slot.width * slot.height)
        for window in frontToBackWindows where window.layer == 0 && window.pid != excludingPID {
            let f = window.frameQuartz
            let overlap = f.intersection(slot)
            guard !overlap.isNull, overlap.width * overlap.height / area >= 0.2 else { continue }
            guard slot.insetBy(dx: -24, dy: -24).contains(f) else { return false }
            let spansWidth = f.width >= slot.width * 0.9, spansHeight = f.height >= slot.height * 0.9
            if spansWidth || spansHeight { return true }
        }
        return false
    }

    /// A panel that did not move, or a frame still covering both halves, is not a filled slot.
    public static func occupiesSplitSlot(_ actual: CGRect, slot: CGRect) -> Bool {
        guard !actual.isEmpty, !slot.isEmpty else { return false }
        let overlap = actual.intersection(slot)
        guard !overlap.isNull else { return false }
        let area = overlap.width * overlap.height
        return area >= 0.7 * actual.width * actual.height && area >= 0.7 * slot.width * slot.height
    }

    /// The front window of `bundleID` that sits next to the empty side of a split.
    public static func placedSplitWindow(beside openFrame: CGRect, bundleID: String?) -> CGWindowID? {
        guard let bundleID, let pid = runningApp(bundleIdentifier: bundleID)?.processIdentifier else { return nil }
        return onScreenWindowSnapshots().first { window in
            guard window.pid == pid, window.layer == 0 else { return false }
            let overlap = window.frameQuartz.intersection(openFrame)
            let touches = window.frameQuartz.insetBy(dx: -28, dy: -28).intersects(openFrame)
            return touches && (overlap.isNull || overlap.width * overlap.height <= openFrame.width * openFrame.height * 0.2)
        }?.windowNumber
    }

    // MARK: - Process state

    /// Asks the kernel whether `pid` is still running from inside `bundlePath`.
    public static func isProcessAlive(_ pid: pid_t, bundlePath: String) -> Bool {
        guard pid > 0, !bundlePath.isEmpty else { return false }
        var buffer = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return false }
        return String(cString: buffer).hasPrefix(bundlePath.hasSuffix("/") ? bundlePath : bundlePath + "/")
    }
}
