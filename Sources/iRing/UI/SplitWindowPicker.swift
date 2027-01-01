import iRingCore
import AppKit
import ScreenCaptureKit
import SwiftUI

/// Fills the empty side of a split with every open window, laid out like Mission Control. Clicking one
/// puts it there.
@MainActor
public final class SplitWindowPickerController {
    private let coordinator: StageCoordinator
    private let state = SplitWindowPickerState()
    private lazy var panel = makePanel()
    private var generation = 0
    private var target: (frameQuartz: CGRect, screenID: String, besideBundleID: String?)?
    private var monitors: [Any] = []
    private var observers: [NSObjectProtocol] = []

    public init(coordinator: StageCoordinator) {
        self.coordinator = coordinator
    }

    /// - Parameter ifNoWindows: Called instead when there is nothing to choose from.
    public func show(frameQuartz: CGRect, screenID: String, besideBundleID: String?, ifNoWindows: @escaping () -> Void) {
        dismiss(animated: false)
        generation &+= 1
        let current = generation
        let desktop = AXWindowController.SplitDesktop(screenID: screenID)
        let screens = DisplayGeometry.allScreens()
        let placed = AXWindowController.placedSplitWindow(beside: frameQuartz, bundleID: besideBundleID)
        let own = ProcessInfo.processInfo.processIdentifier
        let apps: [PickableWindow.App] = NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular, app.processIdentifier != own, let id = app.bundleIdentifier else { return nil }
            return .init(pid: app.processIdentifier, bundleID: id, name: AppNames.displayName(of: app) ?? id, icon: app.icon)
        }
        Task { [weak self] in
            let windows = await Self.collectWindows(of: apps, excluding: placed, screens: screens)
            guard let self, self.generation == current, desktop.isCurrent else { return }
            guard !windows.isEmpty else { return ifNoWindows() }
            self.present(windows, frameQuartz: frameQuartz, screenID: screenID, besideBundleID: besideBundleID, screens: screens)
        }
    }

    public func dismiss(animated: Bool = true) {
        generation &+= 1
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        observers.forEach {
            NSWorkspace.shared.notificationCenter.removeObserver($0)
        }
        observers = []
        guard target != nil else { return }
        target = nil
        let current = generation
        let duration = animated && !reducesMotion ? 0.14 : 0
        withAnimation(duration > 0 ? .easeOut(duration: duration) : nil) { state.isShown = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + duration + 0.02) { [weak self] in
            guard let self, self.generation == current else { return }
            self.panel.orderOut(nil)
            // Do not hold on to pictures of the user's windows.
            self.state.windows = []
            self.state.pictures = [:]
        }
    }

    // MARK: - Presenting

    private var reducesMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || coordinator.settings.isCleanModePreset
    }

    private func present(
        _ windows: [PickableWindow],
        frameQuartz: CGRect,
        screenID: String,
        besideBundleID: String?,
        screens: [DisplayGeometry.ScreenInfo]
    ) {
        coordinator.onSnapOverlaysDismissRequested?()
        target = (frameQuartz, screenID, besideBundleID)
        let frame = DisplayGeometry.quartzToAppKit(frameQuartz, primaryHeight: DisplayGeometry.primaryScreenHeight())
        let screen = screens.first { $0.id == screenID }
        state.wallpaper = DesktopWallpaper.thumbnail(forScreenID: screenID)
        state.screenSize = screen?.frameQuartz.size ?? frame.size
        state.offsetInScreen = CGPoint(
            x: frameQuartz.minX - (screen?.frameQuartz.minX ?? frameQuartz.minX),
            y: frameQuartz.minY - (screen?.frameQuartz.minY ?? frameQuartz.minY)
        )
        state.windows = windows
        state.pictures = [:]
        state.selectedID = nil
        state.canShowPictures = CGPreflightScreenCaptureAccess()
        state.layOut(in: frame.size)

        panel.setFrame(frame, display: true)
        state.isShown = false
        // Key without activating, so Esc and the arrow keys work while the split app stays in front.
        panel.makeKeyAndOrderFront(nil)
        withAnimation(reducesMotion ? nil : .spring(response: 0.32, dampingFraction: 0.86)) { state.isShown = true }
        installMonitors()
        if state.canShowPictures { loadPictures() }
    }

    private func makePanel() -> SplitWindowPickerPanel {
        let panel = SplitWindowPickerPanel()
        let host = NSHostingView(rootView: SplitWindowPickerView(
            state: state,
            onPick: { [weak self] in self?.pick($0) },
            onCancel: { [weak self] in self?.dismiss() },
            onAllowPictures: { [weak self] in
                self?.dismiss()
                CGRequestScreenCaptureAccess()
            }
        ))
        host.sizingOptions = []
        panel.contentView = host
        panel.onKey = { [weak self] in self?.handleKey($0) ?? false }
        return panel
    }

    private func installMonitors() {
        // Clicks anywhere else go to other apps, so only a global monitor sees them.
        if let outside = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.dismiss() }
        }) { monitors.append(outside) }
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismiss() }
        })
        observers.append(center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let id = app?.bundleIdentifier
            MainActor.assumeIsolated {
                // The app just placed may still be coming forward.
                guard let self, id != self.target?.besideBundleID, id != Bundle.main.bundleIdentifier else { return }
                self.dismiss()
            }
        })
    }

    private func pick(_ window: PickableWindow) {
        guard let target else { return }
        dismiss()
        if coordinator.settings.radialHapticsEnabled {
            NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
        }
        coordinator.fillOpenSide(
            target.frameQuartz,
            screenID: target.screenID,
            besideBundleID: target.besideBundleID,
            bundleID: window.app.bundleID,
            pid: window.app.pid,
            window: window.element
        )
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        switch event.keyCode {
        case 53: dismiss()
        case 36, 76:
            guard let window = state.windows.first(where: { $0.id == state.selectedID }) else { return true }
            pick(window)
        case 123: state.moveSelection(dx: -1, dy: 0)
        case 124, 48: state.moveSelection(dx: 1, dy: 0)
        case 125: state.moveSelection(dx: 0, dy: 1)
        case 126: state.moveSelection(dx: 0, dy: -1)
        default: return false
        }
        return true
    }

    // MARK: - Windows and their pictures

    private final class Results: @unchecked Sendable {
        private let lock = NSLock()
        private var found: [Int: [PickableWindow]] = [:]
        func add(_ windows: [PickableWindow], at index: Int) { lock.withLock { found[index] = windows } }
        var all: [PickableWindow] { lock.withLock { found.sorted { $0.key < $1.key }.flatMap(\.value) } }
    }

    private nonisolated static func collectWindows(
        of apps: [PickableWindow.App],
        excluding placed: CGWindowID?,
        screens: [DisplayGeometry.ScreenInfo]
    ) async -> [PickableWindow] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let results = Results()
                let group = DispatchGroup()
                for (index, app) in apps.enumerated() {
                    DispatchQueue.global(qos: .userInitiated).async(group: group) {
                        let windows = AXWindowController.listAppWindows(
                            for: app.pid, bundleID: app.bundleID, appName: app.name,
                            includingOtherDesktops: true, excluding: placed, screens: screens
                        )
                        results.add(windows.map { entry in
                            PickableWindow(
                                app: app,
                                item: entry.item,
                                element: entry.axElement,
                                number: entry.item.windowNumber ?? AXWindowController.windowNumber(of: entry.axElement)
                            )
                        }, at: index)
                    }
                }
                // An app that does not answer must not hold up the rest.
                _ = group.wait(timeout: .now() + 0.8)
                continuation.resume(returning: sorted(results.all))
            }
        }
    }

    /// Front to back, then other desktops, then minimized.
    private nonisolated static func sorted(_ windows: [PickableWindow]) -> [PickableWindow] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        var depth: [CGWindowID: Int] = [:]
        for (index, info) in list.enumerated() {
            if let number = info[kCGWindowNumber as String] as? CGWindowID { depth[number] = index }
        }
        func rank(_ window: PickableWindow) -> Int {
            if window.item.isMinimized { return 1_000_000 }
            return window.number.flatMap { depth[$0] } ?? 500_000
        }
        return windows.enumerated()
            .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
            .map(\.element)
    }

    private func loadPictures() {
        let current = generation
        let scale = panel.backingScaleFactor
        let wanted = Dictionary(
            zip(state.windows, state.frames).compactMap { window, frame in window.number.map { ($0, (window.id, frame.size)) } },
            uniquingKeysWith: { first, _ in first }
        )
        Task { [weak self] in
            guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false) else { return }
            await withTaskGroup(of: (String, CGImage?).self) { group in
                for window in content.windows {
                    guard let (id, size) = wanted[window.windowID] else { continue }
                    let filter = SCContentFilter(desktopIndependentWindow: window)
                    let config = SCStreamConfiguration()
                    let fit = min(1, max(size.width / max(1, window.frame.width), size.height / max(1, window.frame.height)))
                    config.width = max(1, Int(window.frame.width * fit * scale))
                    config.height = max(1, Int(window.frame.height * fit * scale))
                    config.showsCursor = false
                    config.ignoreShadowsSingleWindow = true
                    group.addTask {
                        (id, try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config))
                    }
                }
                for await (id, image) in group {
                    guard let self, self.generation == current else { return }
                    guard let image else { continue }
                    withAnimation(.easeOut(duration: 0.16)) { self.state.pictures[id] = image }
                }
            }
        }
    }
}

// MARK: - Model

struct PickableWindow: Identifiable, @unchecked Sendable {
    struct App: @unchecked Sendable {
        let pid: pid_t
        let bundleID: String
        let name: String
        let icon: NSImage?
    }

    let app: App
    let item: AppWindowItem
    let element: AXUIElement
    let number: CGWindowID?

    var id: String { "\(app.pid)-\(item.id)" }
}

@MainActor
final class SplitWindowPickerState: ObservableObject {
    @Published var windows: [PickableWindow] = []
    @Published var frames: [CGRect] = []
    @Published var pictures: [String: CGImage] = [:]
    @Published var selectedID: String?
    @Published var isShown = false
    @Published var canShowPictures = false
    var wallpaper: DesktopWallpaper?
    var screenSize: CGSize = .zero
    var offsetInScreen: CGPoint = .zero

    static let margin: CGFloat = 40

    func layOut(in size: CGSize) {
        let area = CGSize(width: size.width - Self.margin * 2, height: size.height - Self.margin * 2 - 24)
        frames = WindowOverviewLayout.frames(for: windows.map(\.item.frameQuartz.size), in: area)
            .map { $0.offsetBy(dx: Self.margin, dy: Self.margin) }
    }

    func moveSelection(dx: CGFloat, dy: CGFloat) {
        guard frames.count == windows.count, !frames.isEmpty else { return }
        guard let current = windows.firstIndex(where: { $0.id == selectedID }) else {
            selectedID = windows[0].id
            return
        }
        if dy == 0 {
            let next = min(windows.count - 1, max(0, current + Int(dx)))
            selectedID = windows[next].id
            return
        }
        let from = frames[current]
        let nearest = frames.indices
            .filter { (frames[$0].midY - from.midY) * dy > from.height * 0.5 }
            .min {
                let a = abs(frames[$0].midY - from.midY) * 3 + abs(frames[$0].midX - from.midX)
                let b = abs(frames[$1].midY - from.midY) * 3 + abs(frames[$1].midX - from.midX)
                return a < b
            }
        if let nearest { selectedID = windows[nearest].id }
    }
}

private final class SplitWindowPickerPanel: NSPanel {
    var onKey: ((NSEvent) -> Bool)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovable = false
        hidesOnDeactivate = false
        acceptsMouseMovedEvents = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        animationBehavior = .none
    }

    override func keyDown(with event: NSEvent) {
        if onKey?(event) != true { super.keyDown(with: event) }
    }
}

// MARK: - Views

struct SplitWindowPickerView: View {
    @ObservedObject var state: SplitWindowPickerState
    let onPick: (PickableWindow) -> Void
    let onCancel: () -> Void
    let onAllowPictures: () -> Void

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let wallpaper = state.wallpaper {
                SplitPickerBackdrop(wallpaper: wallpaper, screenSize: state.screenSize, offset: state.offsetInScreen)
                    .opacity(state.isShown ? 1 : 0)
            }
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(perform: onCancel)

            if state.frames.count == state.windows.count {
                ForEach(Array(zip(state.windows, state.frames)), id: \.0.id) { window, frame in
                    SplitPickerCard(
                        window: window,
                        size: frame.size,
                        picture: state.pictures[window.id],
                        isSelected: state.selectedID == window.id
                    )
                    .scaleEffect(state.isShown ? 1 : 0.9)
                    .opacity(state.isShown ? 1 : 0)
                    .onHover { if $0 { state.selectedID = window.id } else if state.selectedID == window.id { state.selectedID = nil } }
                    .onTapGesture { onPick(window) }
                    .position(x: frame.midX, y: frame.midY + WindowOverviewLayout.titleHeight / 2)
                }
            }
        }
        .overlay(alignment: .bottom) {
            if !state.canShowPictures {
                Button(action: onAllowPictures) {
                    Label(L10n.t("显示窗口画面", "Show Window Previews"), systemImage: "eye")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(.white.opacity(0.18)))
                }
                .buttonStyle(.plain)
                .help(L10n.t(
                    "需要「屏幕录制」权限。画面只在本机显示，不保存也不上传。",
                    "Needs Screen Recording permission. Previews stay on this Mac and are never saved."
                ))
                .padding(.bottom, 18)
                .opacity(state.isShown ? 1 : 0)
            }
        }
        .clipped()
        .environment(\.colorScheme, .dark)
    }
}

/// The part of the desktop picture behind the empty side, softened so the windows stand out.
private struct SplitPickerBackdrop: View {
    @ObservedObject var wallpaper: DesktopWallpaper
    let screenSize: CGSize
    let offset: CGPoint

    var body: some View {
        // An overlay, so the full-screen picture does not stretch the picker itself.
        Color(red: 0.13, green: 0.15, blue: 0.19).overlay(alignment: .topLeading) {
            if let image = wallpaper.image {
                Color.clear
                    .frame(width: screenSize.width, height: screenSize.height)
                    .overlay { Image(nsImage: image).resizable().interpolation(.high).scaledToFill() }
                    .blur(radius: 22, opaque: true)
                    .offset(x: -offset.x, y: -offset.y)
            }
        }
        .overlay(Color.black.opacity(0.26))
        .clipped()
        .allowsHitTesting(false)
    }
}

private struct SplitPickerCard: View {
    let window: PickableWindow
    let size: CGSize
    let picture: CGImage?
    let isSelected: Bool

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 10, style: .continuous) }

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                if let picture {
                    Image(decorative: picture, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                        .frame(width: size.width, height: size.height)
                        .transition(.opacity)
                } else {
                    placeholder
                }
            }
            .frame(width: size.width, height: size.height)
            .clipShape(shape)
            .overlay(shape.strokeBorder(.white.opacity(0.16), lineWidth: 0.5))
            .overlay {
                shape.inset(by: -4)
                    .stroke(Color.accentColor, lineWidth: 3.5)
                    .opacity(isSelected ? 1 : 0)
            }
            .overlay(alignment: .topTrailing) {
                if let badge = window.item.badgeText {
                    Text(badge)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(.black.opacity(0.5)))
                        .padding(7)
                }
            }
            .shadow(color: .black.opacity(0.34), radius: 12, y: 6)

            HStack(spacing: 5) {
                if let icon = window.app.icon {
                    Image(nsImage: icon).resizable().frame(width: 18, height: 18)
                }
                Text(window.item.displayTitle)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .shadow(color: .black.opacity(0.5), radius: 2, y: 1)
            }
            .frame(maxWidth: size.width)
            .frame(height: WindowOverviewLayout.titleHeight - 6)
        }
        .contentShape(Rectangle())
        .scaleEffect(isSelected ? 1.025 : 1)
        .animation(.spring(response: 0.2, dampingFraction: 0.8), value: isSelected)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(window.app.name), \(window.item.displayTitle)")
        .accessibilityAddTraits(.isButton)
    }

    private var placeholder: some View {
        let side = min(72, max(24, min(size.width, size.height) * 0.4))
        return ZStack(alignment: .topLeading) {
            LinearGradient(colors: [.white.opacity(0.26), .white.opacity(0.15)], startPoint: .top, endPoint: .bottom)
            HStack(spacing: 4) {
                ForEach([Color(red: 1, green: 0.37, blue: 0.34), Color(red: 1, green: 0.74, blue: 0.18), Color(red: 0.16, green: 0.79, blue: 0.25)], id: \.self) {
                    Circle().fill($0).frame(width: 6, height: 6)
                }
            }
            .padding(9)
            if let icon = window.app.icon {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: side, height: side)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}
