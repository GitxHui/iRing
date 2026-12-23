import CoreGraphics

/// Lays windows out in rows, keeping their proportions, as large as the space allows.
public enum WindowOverviewLayout {
    public static let spacing: CGFloat = 22
    /// Room under each window for its title.
    public static let titleHeight: CGFloat = 28
    static let maxHeight: CGFloat = 300

    /// One frame per window, top-left origin, excluding the title below it.
    public static func frames(for sizes: [CGSize], in area: CGSize) -> [CGRect] {
        guard !sizes.isEmpty, area.width > 40, area.height > 40 else { return [] }
        // Very wide or tall windows would otherwise shrink everything else in their row.
        let ratios = sizes.map { min(2.4, max(0.5, $0.width / max(1, $0.height))) }

        var best: (height: CGFloat, rows: [Range<Int>]) = (0, [])
        for rowCount in 1...ratios.count {
            let rows = split(ratios, into: rowCount)
            let available = area.height - spacing * CGFloat(rows.count - 1) - titleHeight * CGFloat(rows.count)
            var height = min(maxHeight, available / CGFloat(rows.count))
            for row in rows {
                let room = area.width - spacing * CGFloat(row.count - 1)
                height = min(height, room / ratios[row].reduce(0, +))
            }
            if height > best.height { best = (height, rows) }
        }
        guard best.height > 0 else { return [] }

        let rowHeight = best.height + titleHeight
        let total = rowHeight * CGFloat(best.rows.count) + spacing * CGFloat(best.rows.count - 1)
        var y = (area.height - total) / 2
        var result: [CGRect] = []
        for row in best.rows {
            let width = ratios[row].reduce(0, +) * best.height + spacing * CGFloat(row.count - 1)
            var x = (area.width - width) / 2
            for ratio in ratios[row] {
                result.append(CGRect(x: x, y: y, width: ratio * best.height, height: best.height))
                x += ratio * best.height + spacing
            }
            y += rowHeight + spacing
        }
        return result
    }

    /// Fills rows in order, each up to an even share of the total width.
    private static func split(_ ratios: [CGFloat], into rowCount: Int) -> [Range<Int>] {
        let share = ratios.reduce(0, +) / CGFloat(rowCount)
        var rows: [Range<Int>] = []
        var start = 0
        var sum: CGFloat = 0
        var passed: CGFloat = 0
        for index in ratios.indices {
            sum += ratios[index]
            let rowsLeft = rowCount - rows.count - 1
            let itemsLeft = ratios.count - index - 1
            let reachedShare = passed + sum >= share * CGFloat(rows.count + 1) - ratios[index] * 0.5
            if rowsLeft > 0, itemsLeft >= rowsLeft, reachedShare || itemsLeft == rowsLeft {
                rows.append(start..<(index + 1))
                start = index + 1
                passed += sum
                sum = 0
            }
        }
        rows.append(start..<ratios.count)
        return rows
    }
}
