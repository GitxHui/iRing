import iRingCore
import AppKit
import SwiftUI

// MARK: - Global Design Tokens (Apple Action Blue + Linear Charcoal Depth)

public enum iRingDesignTokens {
    // Primary & Semantic Accents
    public static func actionBlue(dark: Bool) -> Color {
        dark
            ? Color(red: 0.161, green: 0.592, blue: 1.0)    // #2997FF
            : Color(red: 0.0, green: 0.400, blue: 0.800)    // #0066CC
    }

    public static func actionBlueFocus(dark: Bool) -> Color {
        dark
            ? Color(red: 0.161, green: 0.592, blue: 1.0)    // #2997FF
            : Color(red: 0.0, green: 0.443, blue: 0.890)    // #0071E3
    }

    public static func successGreen(dark: Bool) -> Color {
        dark
            ? Color(red: 0.188, green: 0.820, blue: 0.345)  // #30D158
            : Color(red: 0.153, green: 0.651, blue: 0.267)  // #27A644
    }

    public static func warnOrange(dark: Bool) -> Color {
        dark
            ? Color(red: 1.0, green: 0.52, blue: 0.24)
            : Color(red: 0.90, green: 0.36, blue: 0.10)
    }

    // Typography Ink Hierarchy
    public static func inkPrimary(dark: Bool) -> Color {
        dark
            ? Color(red: 0.969, green: 0.973, blue: 0.973)  // #F7F8F8
            : Color(red: 0.114, green: 0.114, blue: 0.122)  // #1D1D1F
    }

    public static func inkSecondary(dark: Bool) -> Color {
        dark
            ? Color(red: 0.816, green: 0.839, blue: 0.878)  // #D0D6E0
            : Color(red: 0.200, green: 0.200, blue: 0.200)  // #333333
    }

    public static func inkMuted(dark: Bool) -> Color {
        dark
            ? Color(red: 0.541, green: 0.561, blue: 0.596)  // #8A8F98
            : Color(red: 0.478, green: 0.478, blue: 0.478)  // #7A7A7A
    }

    // Surface Ladder
    public static func recessedCanvas(dark: Bool) -> Color {
        dark
            ? Color(red: 0.027, green: 0.031, blue: 0.043)  // #07080B
            : Color(red: 0.925, green: 0.933, blue: 0.949)  // #ECEEF2
    }

    public static func shellSurface(dark: Bool) -> Color {
        dark
            ? Color(red: 0.047, green: 0.055, blue: 0.071)  // #0C0E12
            : Color(red: 0.961, green: 0.961, blue: 0.969)  // #F5F5F7
    }

    public static func cardSurface(dark: Bool) -> Color {
        dark
            ? Color(red: 0.086, green: 0.098, blue: 0.125)  // #161920
            : Color.white
    }

    public static func keycapSurface(dark: Bool, pressed: Bool) -> Color {
        if pressed {
            return actionBlue(dark: dark).opacity(dark ? 0.24 : 0.14)
        }
        return dark
            ? Color(red: 0.125, green: 0.141, blue: 0.180)  // #20242E
            : Color(red: 0.945, green: 0.953, blue: 0.969)
    }

    public static func hairline(dark: Bool) -> Color {
        dark
            ? Color.white.opacity(0.11)
            : Color.black.opacity(0.09)
    }

    public static func topCatchLight(dark: Bool) -> LinearGradient {
        LinearGradient(
            colors: dark
                ? [Color.white.opacity(0.26), Color.white.opacity(0.05), Color.clear]
                : [Color.white.opacity(0.92), Color.white.opacity(0.35), Color.black.opacity(0.06)],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    // Geometry & Shadow Discipline
    public enum Radius {
        public static let xs: CGFloat = 5
        public static let sm: CGFloat = 8
        public static let md: CGFloat = 11
        public static let lg: CGFloat = 16
        public static let xl: CGFloat = 18
    }

    public enum Spacing {
        public static let xxs: CGFloat = 4
        public static let xs: CGFloat = 8
        public static let sm: CGFloat = 12
        public static let md: CGFloat = 16
        public static let lg: CGFloat = 24
    }

    public static let calloutShadowPad: CGFloat = 16
    public static let calloutShadowRadius: CGFloat = 14
    public static let calloutShadowY: CGFloat = 5

    public static func lightGlassRimAngularGradient(peak: Double, mid: Double) -> AngularGradient {
        AngularGradient(
            gradient: Gradient(stops: [
                .init(color: Color.white.opacity(mid), location: 0.00),
                .init(color: Color.white.opacity(peak * 0.92), location: 0.125),
                .init(color: Color.white.opacity(mid), location: 0.25),
                .init(color: Color.white.opacity(peak * 0.72), location: 0.375),
                .init(color: Color.white.opacity(mid * 1.1), location: 0.50),
                .init(color: Color.white.opacity(peak), location: 0.625),
                .init(color: Color.white.opacity(mid), location: 0.75),
                .init(color: Color.white.opacity(peak * 0.78), location: 0.875),
                .init(color: Color.white.opacity(mid), location: 1.00)
            ]),
            center: .center
        )
    }

    public static func legacyVisualEffectMaterial(for style: AppleGlassStyle) -> NSVisualEffectView.Material {
        switch style {
        case .clear: return .underWindowBackground
        case .regular: return .hudWindow
        case .frosted: return .menu
        }
    }
}

// MARK: - Shared Liquid Glass & Obsidian Surface

private struct iRingRoundedVisualEffectBackdrop: NSViewRepresentable {
    let cornerRadius: CGFloat
    let material: NSVisualEffectView.Material
    let blurAlpha: CGFloat

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .active
        view.alphaValue = blurAlpha
        view.wantsLayer = true
        view.layer?.cornerRadius = cornerRadius
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.alphaValue = blurAlpha
        nsView.layer?.cornerRadius = cornerRadius
    }
}

/// A drop shadow drawn only outside `shape`, so it never greys out clear glass from behind.
struct iRingOuterShadow<S: Shape>: View {
    let shape: S
    let color: Color
    let radius: CGFloat
    let y: CGFloat

    var body: some View {
        ZStack {
            shape.fill(.black).shadow(color: color, radius: radius, y: y)
            shape.fill(.black).blendMode(.destinationOut)
        }
        .compositingGroup()
        .allowsHitTesting(false)
    }
}

public struct iRingRoundedGlassSurface: View {
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.accessibilityReduceTransparency) private var envReduceTransparency
    @Environment(\.colorSchemeContrast) private var envContrast

    let cornerRadius: CGFloat
    let theme: DynamicIslandTheme
    let glassOpacity: Double
    var isCompanion: Bool = false

    public init(
        cornerRadius: CGFloat,
        theme: DynamicIslandTheme,
        glassOpacity: Double,
        isCompanion: Bool = false
    ) {
        self.cornerRadius = cornerRadius
        self.theme = theme
        self.glassOpacity = glassOpacity
        self.isCompanion = isCompanion
    }

    public var body: some View {
        let reduceTransparency = envReduceTransparency || NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let increaseContrast = (envContrast == .increased) || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let isDark = (theme != .appleGlass) || (systemColorScheme == .dark)
        let m = StageSettings.resolvedGlassSurfaceMetrics(
            theme: theme,
            frost: glassOpacity,
            isDark: isDark,
            isCompanion: isCompanion,
            reduceTransparency: reduceTransparency,
            increaseContrast: increaseContrast
        )
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        ZStack {
            if theme == .obsidian {
                shape
                    .fill(
                        LinearGradient(
                            colors: NocturnalGlassPalette.obsidianBodyColors(opacity: reduceTransparency ? 0.99 : 0.95),
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay(
                        shape
                            .inset(by: 0.35)
                            .stroke(
                                Color.white.opacity(m.outerBorderOpacity),
                                style: StrokeStyle(lineWidth: m.outerBorderWidth, lineCap: .round, lineJoin: .round)
                            )
                    )
            } else if m.isOpaqueFallback {
                shape
                    .fill(iRingDesignTokens.cardSurface(dark: isDark).opacity(0.97))
                    .overlay(
                        shape
                            .inset(by: 0.5)
                            .stroke(iRingDesignTokens.topCatchLight(dark: isDark), lineWidth: 0.8)
                    )
                    .overlay(
                        shape
                            .inset(by: 0.35)
                            .stroke(
                                (isDark ? Color.white : Color.black).opacity(m.outerBorderOpacity),
                                lineWidth: m.outerBorderWidth
                            )
                    )
            } else {
                if #available(macOS 26.0, *) {
                    if m.clearBlurOpacity > 0.005 {
                        Color.clear
                            .glassEffect(.clear, in: shape)
                            .opacity(m.clearBlurOpacity)
                    }
                    if m.regularBlurOpacity > 0.005 {
                        Color.clear
                            .glassEffect(.regular, in: shape)
                            .opacity(m.regularBlurOpacity)
                    }
                } else if m.clearBlurOpacity > 0.005 {
                    let material = iRingDesignTokens.legacyVisualEffectMaterial(
                        for: StageSettings.derivedGlassStyle(forOpacity: glassOpacity)
                    )
                    iRingRoundedVisualEffectBackdrop(
                        cornerRadius: cornerRadius,
                        material: material,
                        blurAlpha: CGFloat(m.legacyBlurAlpha)
                    )
                }

                let bodySheenColors: [Color] = isDark
                    ? NocturnalGlassPalette.glassBodySheenColors(tintVeil: m.darkTintVeil)
                    : [
                        Color.white.opacity(m.lightVeilTop),
                        Color.white.opacity(m.lightVeilMid),
                        Color.white.opacity(m.lightVeilBottom)
                    ]

                shape.fill(
                    LinearGradient(
                        colors: bodySheenColors,
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )

                if !isCompanion {
                    shape
                        .inset(by: 1.3)
                        .stroke(
                            isDark
                                ? NocturnalGlassPalette.rimAngularGradient(peak: m.bevelPeakAlpha, mid: m.bevelMidAlpha)
                                : iRingDesignTokens.lightGlassRimAngularGradient(peak: m.bevelPeakAlpha, mid: m.bevelMidAlpha),
                            style: StrokeStyle(lineWidth: m.bevelWidth, lineCap: .round, lineJoin: .round)
                        )
                        .blur(radius: m.bevelBlur)
                        .clipShape(shape)
                }

                shape
                    .inset(by: 0.75)
                    .stroke(
                        isDark
                            ? NocturnalGlassPalette.rimAngularGradient(peak: m.specularPeakAlpha, mid: m.specularMidAlpha)
                            : iRingDesignTokens.lightGlassRimAngularGradient(peak: m.specularPeakAlpha, mid: m.specularMidAlpha),
                        style: StrokeStyle(lineWidth: isCompanion ? 0.95 : 1.05, lineCap: .round, lineJoin: .round)
                    )
                    .clipShape(shape)

                shape
                    .inset(by: 0.3)
                    .stroke(
                        (increaseContrast && isDark ? Color.white : Color.black).opacity(m.outerBorderOpacity),
                        style: StrokeStyle(lineWidth: m.outerBorderWidth, lineCap: .round, lineJoin: .round)
                    )
            }
        }
    }
}

// MARK: - Shared Non-Activating Floating Callout Panel & HUD Toast

public final class FloatingCalloutPanel: NSPanel {
    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }

    public init(contentRect: NSRect = NSRect(x: 0, y: 0, width: 240, height: 64)) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = false
        self.isMovable = false
        self.hidesOnDeactivate = false
        self.worksWhenModal = false
        self.ignoresMouseEvents = true
        self.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 3)
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        self.animationBehavior = .none
    }
}

@MainActor
private final class FloatingCalloutToastState: ObservableObject {
    @Published var icon: String = "arrow.uturn.backward.circle.fill"
    @Published var text: String = ""
    @Published var isDark: Bool = false
    @Published var theme: DynamicIslandTheme = .obsidian
    @Published var glassOpacity: Double = 0.18
    @Published var visible: Bool = false
}

@MainActor
public final class FloatingCalloutToastController {
    public static let shared = FloatingCalloutToastController()

    private let panel = FloatingCalloutPanel()
    private let state = FloatingCalloutToastState()
    private var hideWork: DispatchWorkItem?
    private var generation: UInt64 = 0

    private init() {
        let hosting = NSHostingView(rootView: FloatingCalloutToastView(state: state))
        hosting.sizingOptions = []
        hosting.translatesAutoresizingMaskIntoConstraints = true
        hosting.autoresizingMask = [.width, .height]
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        hosting.layer?.shadowOpacity = 0
        panel.contentView = hosting
    }

    public func show(
        icon: String,
        text: String,
        appearanceMode: AppAppearanceMode = .system,
        theme: DynamicIslandTheme = .obsidian,
        glassOpacity: Double = 0.18,
        duration: TimeInterval = 1.25
    ) {
        hideWork?.cancel()
        hideWork = nil
        generation &+= 1
        let gen = generation

        let systemDark: Bool = switch appearanceMode {
        case .dark: true
        case .light: false
        case .system: NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }
        let isDark = (theme == .obsidian) || systemDark

        state.icon = icon
        state.text = text
        state.isDark = isDark
        state.theme = theme
        state.glassOpacity = min(1.0, max(0.0, glassOpacity))

        let pillView = FloatingCalloutToastView(state: state)
        let hosting = NSHostingView(rootView: pillView)
        hosting.sizingOptions = []
        let fitting = hosting.fittingSize
        let totalW = max(140, ceil(fitting.width))
        let totalH = max(56, ceil(fitting.height))

        let mouseAppKit = NSEvent.mouseLocation
        let primaryH = DisplayGeometry.primaryScreenHeight()
        let mouseQuartz = CGPoint(x: mouseAppKit.x, y: primaryH - mouseAppKit.y)
        let screens = DisplayGeometry.allScreens()
        let targetScreen = DisplayGeometry.screen(containingQuartzPoint: mouseQuartz, screens: screens) ?? screens.first
        let vis = targetScreen?.visibleFrameAppKit ?? NSRect(x: 0, y: 0, width: 1280, height: 800)

        let originX = round(vis.midX - totalW * 0.5)
        let originY = round(vis.minY + 56)
        let frame = NSRect(x: originX, y: originY, width: totalW, height: totalH)

        panel.setFrame(frame, display: true)
        panel.contentView?.frame = NSRect(origin: .zero, size: frame.size)
        panel.alphaValue = 1.0
        panel.orderFrontRegardless()

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        state.visible = false
        if reduceMotion {
            withAnimation(.easeOut(duration: 0.14)) {
                state.visible = true
            }
        } else {
            withAnimation(.spring(response: 0.22, dampingFraction: 1.0)) {
                state.visible = true
            }
        }

        let work = DispatchWorkItem { [weak self] in
            guard let self, self.generation == gen else { return }
            withAnimation(.easeOut(duration: 0.14)) {
                self.state.visible = false
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self] in
                guard let self, self.generation == gen else { return }
                self.panel.orderOut(nil)
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }
}

private struct FloatingCalloutToastView: View {
    @Environment(\.accessibilityReduceMotion) private var envReduceMotion
    @ObservedObject var state: FloatingCalloutToastState

    var body: some View {
        let isDark = state.isDark
        let reduceMotion = envReduceMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let accent = iRingDesignTokens.actionBlue(dark: isDark)

        HStack(spacing: iRingDesignTokens.Spacing.xs) {
            Image(systemName: state.icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(accent)
            Text(state.text)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(iRingDesignTokens.inkPrimary(dark: isDark))
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background {
            iRingRoundedGlassSurface(
                cornerRadius: 999,
                theme: state.theme,
                glassOpacity: state.glassOpacity,
                isCompanion: true
            )
        }
        .clipShape(Capsule())
        .shadow(
            color: Color.black.opacity(isDark ? 0.38 : 0.14),
            radius: iRingDesignTokens.calloutShadowRadius,
            y: iRingDesignTokens.calloutShadowY
        )
        .padding(iRingDesignTokens.calloutShadowPad)
        .scaleEffect(reduceMotion ? 1.0 : (state.visible ? 1.0 : 0.95))
        .opacity(state.visible ? 1.0 : 0.0)
    }
}
