import SwiftUI

/// Unread count on an app icon, drawn to the system Dock's own proportions: a flat red capsule with
/// regular-weight white text, flush with the icon's top trailing corner.
///
/// The Dock lays its badge out on a 128-unit icon: 50 units tall, 25-unit text, 8 units of side padding.
/// Overlay it with `.topTrailing` alignment and no offset.
struct UnreadBadge: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    let label: String
    let iconSize: CGFloat

    private var displayLabel: String { label.count > 3 ? "99+" : label }
    /// Below this height the digits stop being readable.
    private var height: CGFloat { max(14, iconSize * 50 / 128) }

    private var red: Color {
        guard contrast == .increased || reduceTransparency else {
            return Color(.sRGB, red: 1.0, green: 0.2314, blue: 0.1882, opacity: 0.92)
        }
        return colorScheme == .dark
            ? Color(.sRGB, red: 0.843, green: 0, blue: 0.082)
            : Color(.sRGB, red: 1.0, green: 0.259, blue: 0.212)
    }

    var body: some View {
        Text(displayLabel)
            .font(.system(size: height / 2))
            .foregroundStyle(.white)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, height * 8 / 50)
            .frame(minWidth: height)
            .frame(height: height)
            .background {
                Capsule()
                    .fill(red)
                    .shadow(color: .black.opacity(0.2), radius: 1.75)
                    .shadow(color: .black.opacity(0.2), radius: 3, y: 1)
            }
            .accessibilityHidden(true)
    }
}
