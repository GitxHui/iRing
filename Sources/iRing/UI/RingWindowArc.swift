import AppKit
import SwiftUI
#if canImport(iRingCore)
import iRingCore
#endif

/// The app's windows, fanned out beyond its icon on the ring. Push past the icon to choose one.
@MainActor
final class RingWindowArcController {
    private let state = RingWindowArcState()
    private let hosting: NSHostingView<RingWindowArcView>
    private let panel = LoopOverlayPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), level: .popUpMenu)
    private var placement: RingWindowArcLayout.Placement?
    private var ringCenter: CGPoint = .zero
    private var pointerAtOpen: CGPoint = .zero
    private var isArmed = true
    private var hideWork: DispatchWorkItem?

    var isShown: Bool { placement != nil }

    init(coordinator: StageCoordinator) {
        hosting = NSHostingView(rootView: RingWindowArcView(coordinator: coordinator, state: state))
        hosting.sizingOptions = []
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting
        panel.alphaValue = 0
    }

    func present(
        windows: [AppWindowItem],
        icon: NSImage,
        palette: (primary: Color, secondary: Color),
        ringCenter: CGPoint,
        iconCenter: CGPoint,
        innerRadius: CGFloat,
        pointer: CGPoint,
        within bounds: CGRect,
        below ringPanel: NSPanel,
        animated: Bool
    ) {
        guard let placement = RingWindowArcLayout.placement(
            count: windows.count,
            center: ringCenter,
            innerRadius: innerRadius,
            towards: RingWindowArcLayout.screenAngle(from: ringCenter, to: iconCenter),
            within: bounds
        ) else { return }
        hideWork?.cancel()
        hideWork = nil
        self.placement = placement
        self.ringCenter = ringCenter
        pointerAtOpen = pointer
        isArmed = hypot(pointer.x - ringCenter.x, pointer.y - ringCenter.y) < placement.engageRadius

        // Room for the lifted card, its glow, and the bounce of the opening spring.
        let area = placement.frames.reduce(CGRect(origin: iconCenter, size: .zero)) { $0.union($1) }.insetBy(dx: -48, dy: -48).integral
        func local(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x - area.minX, y: area.maxY - p.y) }
        state.isShown = false
        state.selectedIndex = nil
        state.icon = icon
        state.primary = palette.primary
        state.secondary = palette.secondary
        state.size = area.size
        state.iconCenter = local(iconCenter)
        state.pointer = local(pointer)
        state.cards = zip(windows, placement.frames).enumerated().map { index, pair in
            let center = local(CGPoint(x: pair.1.midX, y: pair.1.midY))
            return .init(index: index, window: pair.0, center: center)
        }
        state.settleOrder = Self.settleOrder(count: state.cards.count)
        panel.setFrame(area, display: true)
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        if ringPanel.isVisible { panel.order(.below, relativeTo: ringPanel.windowNumber) }
        state.animates = animated
        // Draw every card inside the icon first, so they have somewhere to grow from.
        hosting.layoutSubtreeIfNeeded()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isShown else { return }
            self.state.isShown = true
        }
    }

    /// The card under the pointer, or `nil` while the ring itself is in charge.
    func select(at pointer: CGPoint) -> Int? {
        guard let placement else { return nil }
        if !isArmed {
            let inside = hypot(pointer.x - ringCenter.x, pointer.y - ringCenter.y) < placement.engageRadius
            let travel = hypot(pointer.x - pointerAtOpen.x, pointer.y - pointerAtOpen.y)
            isArmed = inside || travel >= RingWindowArcLayout.engageTravel
            guard isArmed else { return nil }
        }
        let index = RingWindowArcLayout.cardIndex(at: pointer, center: ringCenter, placement: placement)
        if index != nil { state.pointer = CGPoint(x: pointer.x - panel.frame.minX, y: panel.frame.maxY - pointer.y) }
        if state.selectedIndex != index { state.selectedIndex = index }
        return index
    }

    func hide() {
        guard placement != nil else { return }
        placement = nil
        state.isShown = false
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isShown else { return }
            self.panel.alphaValue = 0
            self.panel.orderOut(nil)
            self.state.cards = []
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (state.animates ? RingWindowArcView.closeDuration + 0.03 : 0), execute: work)
    }

    /// The middle card leaves the icon first and the outer ones follow.
    private static func settleOrder(count: Int) -> [Int] {
        let middle = Double(count - 1) / 2
        return (0..<count).map { Int(abs(Double($0) - middle).rounded(.down)) }
    }
}

@MainActor
final class RingWindowArcState: ObservableObject {
    struct Card: Identifiable {
        let index: Int
        let window: AppWindowItem
        let center: CGPoint
        var id: String { window.id }
    }

    @Published var cards: [Card] = []
    @Published var isShown = false
    @Published var selectedIndex: Int?
    @Published var pointer: CGPoint = .zero
    var settleOrder: [Int] = []
    var size: CGSize = .zero
    var iconCenter: CGPoint = .zero
    var icon: NSImage?
    var primary: Color = .accentColor
    var secondary: Color = .accentColor
    var animates = true
}

struct RingWindowArcView: View {
    static let closeDuration = 0.16
    private static let cardRadius: CGFloat = 18
    private static let pad: CGFloat = 6

    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var coordinator: StageCoordinator
    @ObservedObject var state: RingWindowArcState

    private var isAppleGlass: Bool { coordinator.settings.dynamicIslandTheme == .appleGlass }
    private var isDark: Bool { !isAppleGlass || systemColorScheme == .dark }
    private var moves: Bool { state.animates && !reduceMotion }

    var body: some View {
        ZStack {
            beam
            glassGroup {
                ZStack {
                    ForEach(state.cards) { card in surface(card) }
                }
            }
            ForEach(state.cards) { card in content(card) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.colorScheme, isAppleGlass ? systemColorScheme : .dark)
        .allowsHitTesting(false)
        .ignoresSafeArea()
    }

    /// Lets neighboring glass run together while the cards are still leaving the icon, like drops parting.
    @ViewBuilder
    private func glassGroup<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: RingWindowArcLayout.gap * 0.6) { content() }
        } else {
            content()
        }
    }

    // MARK: Cards

    private func surface(_ card: RingWindowArcState.Card) -> some View {
        let isSelected = state.selectedIndex == card.index
        let shape = RoundedRectangle(cornerRadius: Self.cardRadius, style: .continuous)
        return iRingRoundedGlassSurface(
            cornerRadius: Self.cardRadius,
            theme: coordinator.settings.dynamicIslandTheme,
            glassOpacity: coordinator.settings.clampedGlassOpacity,
            isCompanion: true
        )
        .overlay {
            // A breath of the app's color, deeper on the chosen window.
            shape.fill(LinearGradient(
                colors: [state.primary.opacity(isSelected ? 0.78 : 0.16), state.secondary.opacity(isSelected ? 0.44 : 0.04)],
                startPoint: gradientStart(card),
                endPoint: gradientEnd(card)
            ))
        }
        .overlay {
            shape.strokeBorder(
                LinearGradient(colors: [.white.opacity(0.85), state.primary, state.secondary.opacity(0.8)], startPoint: gradientStart(card), endPoint: gradientEnd(card)),
                lineWidth: 1.4
            )
            .opacity(isSelected ? 1 : 0)
        }
        .frame(width: RingWindowArcLayout.cardSize.width, height: RingWindowArcLayout.cardSize.height)
        .shadow(color: .black.opacity(isDark ? 0.32 : 0.16), radius: isSelected ? 14 : 7, y: isSelected ? 7 : 3)
        .shadow(color: state.primary.opacity(isSelected ? 0.60 : 0), radius: 20)
        .modifier(pose(card))
    }

    private func content(_ card: RingWindowArcState.Card) -> some View {
        let isSelected = state.selectedIndex == card.index
        let size = RingWindowArcLayout.cardSize
        return VStack(spacing: 0) {
            WindowMiniatureView(
                window: card.window,
                appIcon: state.icon,
                wallpaper: DesktopWallpaper.thumbnail(forScreenID: card.window.screenID),
                isHighlighted: false,
                isDarkSurface: isDark,
                size: CGSize(width: size.width - Self.pad * 2, height: 60),
                cornerRadius: Self.cardRadius - Self.pad,
                showsBadge: false
            )
            .overlay(alignment: .topTrailing) { statusMark(card.window) }
            .modifier(PointerLean(
                amount: isSelected && moves ? lean(on: card) : .zero,
                isLifted: isSelected && moves,
                animates: state.animates
            ))

            Text(card.window.displayTitle)
                .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected || isDark ? Color.white.opacity(isSelected ? 1 : 0.80) : Color.primary.opacity(0.80))
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, Self.pad)
                .frame(maxHeight: .infinity)
        }
        .padding(.top, Self.pad)
        .frame(width: size.width, height: size.height)
        .modifier(pose(card))
    }

    @ViewBuilder
    private func statusMark(_ window: AppWindowItem) -> some View {
        let symbol: String? = if window.isMinimized { "arrow.down.right.and.arrow.up.left" }
            else if window.isFullScreen { "arrow.up.left.and.arrow.down.right" }
            else if window.isOnOtherDesktop { "square.on.square" }
            else { nil }
        if let symbol {
            Image(systemName: symbol)
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 17, height: 17)
                .background(Circle().fill(.black.opacity(0.46)))
                .padding(4)
        }
    }

    private func pose(_ card: RingWindowArcState.Card) -> CardPose {
        let isSelected = state.selectedIndex == card.index
        let away = CGVector(dx: card.center.x - state.iconCenter.x, dy: card.center.y - state.iconCenter.y)
        let reach = max(1, hypot(away.dx, away.dy))
        var shift = CGSize.zero
        if moves, isSelected {
            // Rises toward the hand.
            shift = CGSize(width: away.dx / reach * 6, height: away.dy / reach * 6)
        } else if moves, let chosen = state.selectedIndex.flatMap({ index in state.cards.first { $0.index == index } }) {
            // Neighbors make a little room.
            let dx = card.center.x - chosen.center.x, dy = card.center.y - chosen.center.y
            let far = max(1, hypot(dx, dy))
            let push = 7 * min(1, 120 / far)
            shift = CGSize(width: dx / far * push, height: dy / far * push)
        }
        let order = state.settleOrder.indices.contains(card.index) ? state.settleOrder[card.index] : 0
        return CardPose(
            isOpen: state.isShown,
            center: card.center,
            origin: state.iconCenter,
            isSelected: isSelected,
            isDimmed: state.selectedIndex != nil && !isSelected,
            shift: shift,
            delay: Double(order) * 0.035,
            moves: moves,
            animates: state.animates
        )
    }

    /// How far from the middle of the card the pointer sits, from -1 to 1 each way.
    private func lean(on card: RingWindowArcState.Card) -> CGSize {
        let size = RingWindowArcLayout.cardSize
        return CGSize(
            width: max(-1, min(1, (state.pointer.x - card.center.x) / (size.width / 2))),
            height: max(-1, min(1, (state.pointer.y - card.center.y) / (size.height / 2)))
        )
    }

    private func gradientStart(_ card: RingWindowArcState.Card) -> UnitPoint {
        let dx = state.iconCenter.x - card.center.x, dy = state.iconCenter.y - card.center.y
        let reach = max(1, hypot(dx, dy))
        return UnitPoint(x: 0.5 + dx / reach * 0.5, y: 0.5 + dy / reach * 0.5)
    }

    private func gradientEnd(_ card: RingWindowArcState.Card) -> UnitPoint {
        let start = gradientStart(card)
        return UnitPoint(x: 1 - start.x, y: 1 - start.y)
    }

    // MARK: Beam

    /// Light running from the app's icon into the chosen window. It swings along with the choice.
    private var beam: some View {
        let chosen = state.selectedIndex.flatMap { index in state.cards.first { $0.index == index } }
        let end = chosen?.center ?? state.iconCenter
        return RingWindowBeam(end: end, start: state.iconCenter)
            .fill(LinearGradient(
                colors: [state.primary.opacity(0.95), state.secondary.opacity(0.55)],
                startPoint: unit(state.iconCenter),
                endPoint: unit(chosen?.center ?? CGPoint(x: state.iconCenter.x + 1, y: state.iconCenter.y))
            ))
            .blur(radius: 4)
            .opacity(state.isShown && chosen != nil ? 1 : 0)
            .animation(state.animates ? .interactiveSpring(response: 0.24, dampingFraction: 0.78) : nil, value: state.selectedIndex)
            .animation(state.animates ? .easeOut(duration: Self.closeDuration) : nil, value: state.isShown)
    }

    private func unit(_ point: CGPoint) -> UnitPoint {
        UnitPoint(x: point.x / max(1, state.size.width), y: point.y / max(1, state.size.height))
    }
}

/// Where a card sits: tucked inside the icon, at rest on the arc, or lifted under the pointer.
private struct CardPose: ViewModifier {
    let isOpen: Bool
    let center: CGPoint
    let origin: CGPoint
    let isSelected: Bool
    let isDimmed: Bool
    let shift: CGSize
    let delay: Double
    let moves: Bool
    let animates: Bool

    func body(content: Content) -> some View {
        let isTucked = moves && !isOpen
        content
            .scaleEffect(isSelected && moves ? 1.10 : 1)
            .offset(shift)
            .animation(animates ? .interactiveSpring(response: 0.26, dampingFraction: 0.74) : nil, value: isSelected)
            .animation(animates ? .interactiveSpring(response: 0.26, dampingFraction: 0.80) : nil, value: shift)
            .scaleEffect(isTucked ? 0.16 : 1)
            .position(isTucked ? origin : center)
            .animation(travel, value: isOpen)
            .opacity(isOpen ? (isDimmed ? 0.88 : 1) : 0)
            .animation(fade, value: isOpen)
    }

    private var travel: Animation? {
        guard animates, moves else { return nil }
        return isOpen ? .spring(response: 0.40, dampingFraction: 0.70).delay(delay) : .easeIn(duration: RingWindowArcView.closeDuration)
    }

    private var fade: Animation? {
        guard animates else { return nil }
        return isOpen ? .easeOut(duration: 0.12).delay(delay) : .easeIn(duration: RingWindowArcView.closeDuration)
    }
}

/// The chosen window floats off its glass and leans toward the pointer.
private struct PointerLean: ViewModifier {
    let amount: CGSize
    let isLifted: Bool
    let animates: Bool

    func body(content: Content) -> some View {
        content
            .rotation3DEffect(.degrees(amount.width * 11), axis: (x: 0, y: 1, z: 0), perspective: 0.5)
            .rotation3DEffect(.degrees(-amount.height * 11), axis: (x: 1, y: 0, z: 0), perspective: 0.5)
            .scaleEffect(isLifted ? 1.05 : 1)
            .shadow(color: .black.opacity(isLifted ? 0.34 : 0), radius: 7, x: -amount.width * 4, y: 4 - amount.height * 3)
            .animation(animates ? .interactiveSpring(response: 0.20, dampingFraction: 0.80) : nil, value: amount)
            .animation(animates ? .interactiveSpring(response: 0.26, dampingFraction: 0.72) : nil, value: isLifted)
    }
}

/// A drop of light: narrow at the icon, wide where it meets the window.
private struct RingWindowBeam: Shape {
    var end: CGPoint
    let start: CGPoint

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(end.x, end.y) }
        set { end = CGPoint(x: newValue.first, y: newValue.second) }
    }

    func path(in rect: CGRect) -> Path {
        let dx = end.x - start.x, dy = end.y - start.y
        let length = max(1, hypot(dx, dy))
        let nx = -dy / length, ny = dx / length
        func side(_ t: CGFloat, _ half: CGFloat) -> CGPoint { CGPoint(x: start.x + dx * t + nx * half, y: start.y + dy * t + ny * half) }
        return Path { p in
            p.move(to: side(0, 18))
            p.addCurve(to: side(1, 40), control1: side(0.42, 13), control2: side(0.60, 16))
            p.addLine(to: side(1, -40))
            p.addCurve(to: side(0, -18), control1: side(0.60, -16), control2: side(0.42, -13))
            p.closeSubpath()
        }
    }
}
