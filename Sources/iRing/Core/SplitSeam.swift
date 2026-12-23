import CoreGraphics
import Foundation

/// Which way a shared seam divides the windows touching it.
public enum SplitSeamAxis: Equatable, Sendable, CaseIterable {
    /// A vertical seam between left and right windows, dragged horizontally.
    case leftRight
    /// A horizontal seam between top and bottom windows, dragged vertically.
    case topBottom

    /// Swaps x/y for `.topBottom`, so every rule below is written once for the left/right case.
    /// Applying it twice returns the original value.
    func canonical(_ r: CGRect) -> CGRect {
        self == .leftRight ? r : CGRect(x: r.minY, y: r.minX, width: r.height, height: r.width)
    }

    func canonical(_ p: CGPoint) -> CGPoint {
        self == .leftRight ? p : CGPoint(x: p.y, y: p.x)
    }

    /// The coordinate that moves while this seam is dragged.
    public func position(of point: CGPoint) -> CGFloat {
        self == .leftRight ? point.x : point.y
    }
}

/// Tiled windows sharing one draggable seam. `leading` is left/top, `trailing` is right/bottom.
/// All coordinates are Quartz (top-left origin).
public struct SplitSeam: Equatable, Sendable {
    public typealias Window = AXWindowController.OnScreenWindowSnapshot

    public let axis: SplitSeamAxis
    public let leading: [Window]
    public let trailing: [Window]
    /// Seam x (`.leftRight`) or y (`.topBottom`).
    public let position: CGFloat
    /// Space kept between both sides while dragging.
    public let gap: CGFloat
    /// Stretch along the seam where both sides touch.
    public let extentMin: CGFloat
    public let extentMax: CGFloat

    public var windows: [Window] { leading + trailing }

    public init?(axis: SplitSeamAxis, leading: [Window], trailing: [Window], visibleFrameQuartz vis: CGRect) {
        let lead = leading.map { axis.canonical($0.frameQuartz) }
        let trail = trailing.map { axis.canonical($0.frameQuartz) }
        guard let l = lead.first, let r = trail.first,
              let leadMin = lead.map(\.minY).min(), let leadMax = lead.map(\.maxY).max(),
              let trailMin = trail.map(\.minY).min(), let trailMax = trail.map(\.maxY).max()
        else { return nil }
        let v = axis.canonical(vis)
        self.axis = axis
        self.leading = leading
        self.trailing = trailing
        self.position = (l.maxX + r.minX) * 0.5
        self.extentMin = max(leadMin, trailMin)
        self.extentMax = min(leadMax, trailMax)
        // Keep a gap only when the layout has a matching outer margin. Otherwise it is a leftover
        // of an app's own size steps (e.g. Terminal), which should close instead of adding up.
        let outerMargin = max(0, min(extentMin - v.minY, v.maxY - extentMax))
        self.gap = min(outerMargin, max(0, r.minX - l.maxX)).rounded()
    }

    /// Space both sides share: from the innermost leading far edge to the innermost trailing far edge.
    private var span: (min: CGFloat, max: CGFloat) {
        (
            leading.map { axis.canonical($0.frameQuartz).minX }.max() ?? position,
            trailing.map { axis.canonical($0.frameQuartz).maxX }.min() ?? position
        )
    }

    /// Leading side's share (0...1) with the seam at `position`.
    public func ratio(at position: CGFloat) -> CGFloat {
        let s = span
        return min(1, max(0, (position - s.min) / max(1, s.max - s.min)))
    }

    /// Keeps both sides at 25% or more, without jumping when the seam already sits outside that range.
    public func clamped(_ requested: CGFloat) -> CGFloat {
        let s = span
        let quarter = (s.max - s.min) * 0.25
        let lower = min(position, s.min + quarter)
        let upper = max(position, s.max - quarter)
        return min(upper, max(lower, requested))
    }

    /// Frames with the seam at `position`. Only the edges on the seam move.
    public func frames(at position: CGFloat) -> (leading: [CGRect], trailing: [CGRect]) {
        let leadEdge = (position - gap * 0.5).rounded()
        let trailEdge = leadEdge + gap
        return (
            leading.map {
                let f = axis.canonical($0.frameQuartz)
                return axis.canonical(CGRect(x: f.minX, y: f.minY, width: leadEdge - f.minX, height: f.height))
            },
            trailing.map {
                let f = axis.canonical($0.frameQuartz)
                return axis.canonical(CGRect(x: trailEdge, y: f.minY, width: f.maxX - trailEdge, height: f.height))
            }
        )
    }

    /// When an app refuses to shrink below its minimum size, returns where the seam has to sit so the
    /// two sides do not overlap. Returns `position` when every window accepted its frame.
    public func settledPosition(_ position: CGFloat, actualLeading: [CGRect], actualTrailing: [CGRect]) -> CGFloat {
        let target = frames(at: position)
        func overflow(_ actual: [CGRect], _ wanted: [CGRect]) -> CGFloat {
            zip(actual, wanted).map { axis.canonical($0).width - axis.canonical($1).width }.max() ?? 0
        }
        let lead = overflow(actualLeading, target.leading)
        if lead > 1 { return position + lead }
        let trail = overflow(actualTrailing, target.trailing)
        if trail > 1 { return position - trail }
        return position
    }

    public func withFrames(leading l: [CGRect], trailing t: [CGRect], visibleFrameQuartz vis: CGRect) -> SplitSeam? {
        func updated(_ windows: [Window], _ frames: [CGRect]) -> [Window] {
            zip(windows, frames).map {
                Window(windowNumber: $0.windowNumber, pid: $0.pid, layer: $0.layer, frameQuartz: $1)
            }
        }
        return SplitSeam(axis: axis, leading: updated(leading, l), trailing: updated(trailing, t), visibleFrameQuartz: vis)
    }

    /// Finds the seam under the cursor between tiled windows: side by side, stacked, one beside a stack, or 2x2.
    /// Every window that must move to avoid a gap or an overlap is included.
    public static func resolve(
        in frontToBackWindows: [Window],
        cursorQuartz: CGPoint,
        visibleFrameQuartz: CGRect,
        excludingPID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) -> SplitSeam? {
        for axis in SplitSeamAxis.allCases {
            if let seam = resolve(
                axis: axis,
                in: frontToBackWindows,
                cursorQuartz: cursorQuartz,
                visibleFrameQuartz: visibleFrameQuartz,
                excludingPID: excludingPID
            ) {
                return seam
            }
        }
        return nil
    }

    private static func resolve(
        axis: SplitSeamAxis,
        in windows: [Window],
        cursorQuartz: CGPoint,
        visibleFrameQuartz: CGRect,
        excludingPID: pid_t
    ) -> SplitSeam? {
        let vis = axis.canonical(visibleFrameQuartz)
        let cursor = axis.canonical(cursorQuartz)
        guard vis.width > 1, vis.height > 1 else { return nil }

        let list = windows.filter { $0.pid != excludingPID }.map {
            Window(windowNumber: $0.windowNumber, pid: $0.pid, layer: $0.layer, frameQuartz: axis.canonical($0.frameQuartz))
        }
        func top(at p: CGPoint) -> Window? { list.first { $0.frameQuartz.contains(p) } }
        func overlap(_ a: CGRect, _ b: CGRect) -> CGFloat { min(a.maxY, b.maxY) - max(a.minY, b.minY) }
        // Tiled windows rest on a screen edge. Loose windows that merely touch each other do not.
        func isTiled(_ f: CGRect) -> Bool {
            min(abs(f.minX - vis.minX), abs(f.maxX - vis.maxX), abs(f.minY - vis.minY), abs(f.maxY - vis.maxY)) <= 28
        }

        guard let left = top(at: CGPoint(x: cursor.x - 24, y: cursor.y)),
              let right = top(at: CGPoint(x: cursor.x + 24, y: cursor.y)),
              left.layer == 0, right.layer == 0,
              left.windowNumber != right.windowNumber
        else { return nil }

        let l = left.frameQuartz
        let r = right.frameQuartz
        let seamX = (l.maxX + r.minX) * 0.5
        guard l.minX < r.minX, l.maxX < r.maxX,
              abs(r.minX - l.maxX) <= 24,
              abs(cursor.x - seamX) <= 18,
              cursor.y >= max(l.minY, r.minY) + 16,
              cursor.y <= min(l.maxY, r.maxY) - 16,
              overlap(l, r) >= min(l.height, r.height) * 0.5,
              isTiled(l), isTiled(r),
              AXWindowController.resolveUnobstructedSplitPair(
                  in: list,
                  leftWindowNumber: left.windowNumber,
                  rightWindowNumber: right.windowNumber,
                  dividerXQuartz: seamX,
                  sampleYQuartz: cursor.y,
                  excludingPID: excludingPID
              ) != nil
        else { return nil }

        // Grow the group: a window on one side joins when it borders a member on the other side.
        func isVisible(_ w: Window, atX x: CGFloat) -> Bool {
            [0.25, 0.5, 0.75].contains { fraction in
                top(at: CGPoint(x: x, y: w.frameQuartz.minY + w.frameQuartz.height * fraction))?.windowNumber == w.windowNumber
            }
        }
        var leading = [left]
        var trailing = [right]
        var grew = true
        while grew {
            grew = false
            for w in list where w.layer == 0 && isTiled(w.frameQuartz) {
                guard !(leading + trailing).contains(where: { $0.windowNumber == w.windowNumber }) else { continue }
                let f = w.frameQuartz
                if abs(f.maxX - l.maxX) <= 12,
                   trailing.contains(where: { overlap($0.frameQuartz, f) > 24 }),
                   isVisible(w, atX: f.maxX - 14) {
                    leading.append(w)
                    grew = true
                } else if abs(f.minX - r.minX) <= 12,
                          leading.contains(where: { overlap($0.frameQuartz, f) > 24 }),
                          isVisible(w, atX: f.minX + 14) {
                    trailing.append(w)
                    grew = true
                }
            }
        }

        func restored(_ group: [Window]) -> [Window] {
            group.compactMap { member in windows.first { $0.windowNumber == member.windowNumber } }
        }
        return SplitSeam(
            axis: axis,
            leading: restored(leading),
            trailing: restored(trailing),
            visibleFrameQuartz: visibleFrameQuartz
        )
    }
}
