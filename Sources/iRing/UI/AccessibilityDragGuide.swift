import AppKit
import SwiftUI
import iRingCore

struct AccessibilityDragGuide: View {
    nonisolated static let size = CGSize(width: 228, height: 216)

    let accent: Color
    let placement: Placement
    let move: (Placement) -> Void
    let reopen: () -> Void
    let back: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var pointsLeft: Bool { placement.pointsLeft }
    @State private var dragging = false
    @State private var hovered = false

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Button(action: back) {
                    Image(systemName: "chevron.left")
                        .frame(width: 20, height: 22)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.t("返回", "Back"))
                Spacer()
                Button(L10n.t("重新打开设置", "Reopen Settings"), action: reopen)
                    .buttonStyle(.link)
                    .font(.system(size: 12))
            }

            HStack(spacing: 8) {
                if pointsLeft { arrow }
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 46, height: 46)
                Text("iRing")
                    .font(.system(size: 17, weight: .semibold))
                if !pointsLeft { arrow }
            }
            .frame(maxWidth: .infinity, minHeight: 68)
            .background(accent.opacity(hovered ? 0.16 : 0.08), in: RoundedRectangle(cornerRadius: 15))
            .overlay {
                RoundedRectangle(cornerRadius: 15)
                    .strokeBorder(accent.opacity(hovered ? 0.95 : 0.55), style: StrokeStyle(lineWidth: 1.3, dash: [5, 4]))
            }
            .opacity(dragging ? 0.45 : 1)
            .scaleEffect(hovered && !dragging && !reduceMotion ? 1.035 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: hovered)
            .overlay { ApplicationDragSource(dragging: $dragging) }
            .onHover { hovered = $0 }
            .help(L10n.t("将 iRing 拖入应用列表", "Drag iRing into the app list"))

            VStack(spacing: 5) {
                Text(L10n.t("将 iRing 拖入应用列表", "Drag iRing into the list"))
                    .font(.system(size: 14, weight: .semibold))
                Text(L10n.t("按系统提示确认。\n已有 iRing？直接打开开关。", "Follow the system prompts.\nAlready listed? Turn on iRing."))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 17)
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled, !dragging, NSEvent.pressedMouseButtons == 0,
                      let next = Self.settingsPlacement() else { continue }
                move(next)
            }
        }
    }

    struct Placement: Equatable {
        var origin: CGPoint?
        var pointsLeft = true
    }

    // WindowServer exposes window bounds before Accessibility access is granted.
    static func settingsPlacement() -> Placement? {
        guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").first?.processIdentifier,
              let rect = AXWindowController.onScreenWindowFramesQuartz(for: pid).max(by: { $0.width * $0.height < $1.width * $1.height }),
              let screen = DisplayGeometry.screen(containingQuartzRect: rect, screens: DisplayGeometry.allScreens())
        else { return nil }

        let settings = DisplayGeometry.quartzToAppKit(rect, primaryHeight: DisplayGeometry.primaryScreenHeight())
        let frame = DisplayGeometry.accessibilityGuideFrame(settings: settings, visible: screen.visibleFrameAppKit, size: size)
        return Placement(origin: frame.origin, pointsLeft: frame.midX > settings.midX)
    }

    private var arrow: some View {
        Image(systemName: pointsLeft ? "arrow.left" : "arrow.right")
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(accent)
            .symbolEffect(.pulse, options: .repeating, isActive: !reduceMotion && !dragging)
            .accessibilityHidden(true)
    }
}

// Supply the running .app as a file URL, just like dragging it from Finder.
private struct ApplicationDragSource: NSViewRepresentable {
    @Binding var dragging: Bool

    func makeNSView(context: Context) -> SourceView { SourceView() }

    func updateNSView(_ view: SourceView, context: Context) {
        view.onDrag = { dragging = $0 }
    }

    final class SourceView: NSView, NSDraggingSource {
        var onDrag: ((Bool) -> Void)?

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .openHand)
        }

        override func mouseDown(with event: NSEvent) {
            guard Bundle.main.bundleURL.pathExtension == "app" else { return }
            let item = NSDraggingItem(pasteboardWriter: Bundle.main.bundleURL as NSURL)
            let point = convert(event.locationInWindow, from: nil)
            item.setDraggingFrame(CGRect(x: point.x - 24, y: point.y - 24, width: 48, height: 48),
                                  contents: NSApp.applicationIconImage)
            onDrag?(true)
            beginDraggingSession(with: [item], event: event, source: self)
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .outsideApplication ? .copy : []
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            onDrag?(false)
        }
    }
}
