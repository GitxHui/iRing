import CoreGraphics
import Foundation

/// Places an app's windows as cards outside the ring, fanned around the app's own icon.
///
/// Points are in AppKit screen coordinates. Angles run clockwise on screen from the right-hand side.
public enum RingWindowArcLayout {
    public static let cardSize = CGSize(width: 110, height: 88)
    public static let gap: CGFloat = 12
    public static let maxCards = 8
    /// How far the pointer has to travel once the cards are open, if it was already out there.
    public static let engageTravel: CGFloat = 14
    private static let releaseAngle: CGFloat = 38 * .pi / 180
    private static let releaseDistance: CGFloat = 70

    public struct Placement: Equatable, Sendable {
        public let frames: [CGRect]
        /// Pushing past this distance from the ring's center moves on to the cards.
        public let engageRadius: CGFloat
    }

    /// `innerRadius` is the outer edge of the app icons. Card 0 comes first in reading order.
    public static func placement(
        count: Int,
        center: CGPoint,
        innerRadius: CGFloat,
        towards angle: CGFloat,
        within bounds: CGRect
    ) -> Placement? {
        guard count > 0 else { return nil }
        let n = min(count, maxCards)
        let step = CGFloat.pi / 90
        var best: (score: CGFloat, frames: [CGRect])?
        for i in 0..<180 {
            guard let fan = fan(from: CGFloat(i) * step, count: n, center: center, innerRadius: innerRadius + gap) else { continue }
            let overflow = fan.frames.reduce(CGFloat(0)) { $0 + overflowLength(of: $1, outside: bounds) }
            // Staying on screen matters more than staying centered on the icon.
            let score = overflow * 10 + abs(angularDistance(fan.middle, angle))
            if best == nil || score < best!.score - 0.0001 { best = (score, fan.frames) }
        }
        guard var frames = best?.frames else { return nil }
        // Clockwise reads right to left below the ring and bottom to top on its left.
        if cos(angle) - sin(angle) < 0 { frames.reverse() }
        return Placement(frames: frames.map { clamped($0, to: bounds) }, engageRadius: innerRadius)
    }

    /// The card the pointer is choosing, or `nil` when it has gone back to the ring or on to another app.
    public static func cardIndex(at pointer: CGPoint, center: CGPoint, placement: Placement) -> Int? {
        let hit = placement.frames.firstIndex { $0.contains(pointer) }
        if let hit { return hit }
        guard hypot(pointer.x - center.x, pointer.y - center.y) >= placement.engageRadius else { return nil }
        let nearest = placement.frames.indices.min {
            distance(from: pointer, to: placement.frames[$0]) < distance(from: pointer, to: placement.frames[$1])
        }
        guard let nearest else { return nil }
        let frame = placement.frames[nearest]
        guard distance(from: pointer, to: frame) <= releaseDistance else { return nil }
        let cardAngle = screenAngle(from: center, to: CGPoint(x: frame.midX, y: frame.midY))
        return abs(angularDistance(screenAngle(from: center, to: pointer), cardAngle)) <= releaseAngle ? nearest : nil
    }

    public static func screenAngle(from center: CGPoint, to point: CGPoint) -> CGFloat {
        atan2(center.y - point.y, point.x - center.x)
    }

    // MARK: - Helpers

    private static func fan(from start: CGFloat, count: Int, center: CGPoint, innerRadius: CGFloat) -> (frames: [CGRect], middle: CGFloat)? {
        var frames = [card(at: start, center: center, innerRadius: innerRadius)]
        var angle = start
        let step = CGFloat.pi / 180
        while frames.count < count {
            angle += step
            guard angle - start < 2 * .pi else { return nil }
            let next = card(at: angle, center: center, innerRadius: innerRadius)
            let padded = next.insetBy(dx: -gap / 2, dy: -gap / 2)
            if frames.allSatisfy({ !$0.insetBy(dx: -gap / 2, dy: -gap / 2).intersects(padded) }) { frames.append(next) }
        }
        return (frames, (start + angle) / 2)
    }

    /// An upright card that just clears the circle: near enough to belong to the ring, never on top of it.
    private static func card(at angle: CGFloat, center: CGPoint, innerRadius: CGFloat) -> CGRect {
        let dx = abs(cos(angle)), dy = abs(sin(angle))
        let halfW = cardSize.width / 2, halfH = cardSize.height / 2
        var reach = innerRadius
        while hypot(max(0, reach * dx - halfW), max(0, reach * dy - halfH)) < innerRadius { reach += 1 }
        return CGRect(
            x: (center.x + cos(angle) * reach - cardSize.width / 2).rounded(),
            y: (center.y - sin(angle) * reach - cardSize.height / 2).rounded(),
            width: cardSize.width,
            height: cardSize.height
        )
    }

    private static func overflowLength(of rect: CGRect, outside bounds: CGRect) -> CGFloat {
        max(0, bounds.minX - rect.minX) + max(0, rect.maxX - bounds.maxX)
            + max(0, bounds.minY - rect.minY) + max(0, rect.maxY - bounds.maxY)
    }

    private static func clamped(_ rect: CGRect, to bounds: CGRect) -> CGRect {
        CGRect(
            x: max(bounds.minX, min(rect.minX, bounds.maxX - rect.width)),
            y: max(bounds.minY, min(rect.minY, bounds.maxY - rect.height)),
            width: rect.width,
            height: rect.height
        )
    }

    private static func distance(from point: CGPoint, to rect: CGRect) -> CGFloat {
        hypot(max(rect.minX - point.x, 0, point.x - rect.maxX), max(rect.minY - point.y, 0, point.y - rect.maxY))
    }

    private static func angularDistance(_ a: CGFloat, _ b: CGFloat) -> CGFloat {
        atan2(sin(a - b), cos(a - b))
    }
}
