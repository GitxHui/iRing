import iRingCore
import AppKit
import AVFoundation
import ImageIO
import SwiftUI

/// The current desktop picture, used as a realistic backdrop for glass previews. Read-only and local.
@MainActor
final class DesktopWallpaper: ObservableObject {
    @Published private(set) var image: NSImage?
    private var loadedURL: URL?
    private let maxPixel: CGFloat

    init(maxPixel: CGFloat = 1600) {
        self.maxPixel = maxPixel
    }

    private static var thumbnails: [String: DesktopWallpaper] = [:]

    /// A small, shared copy of one display's desktop picture. `screenID` is `ScreenInfo.id`.
    static func thumbnail(forScreenID screenID: String?) -> DesktopWallpaper {
        let screen = NSScreen.screens.first { displayID(of: $0).map(String.init) == screenID } ?? NSScreen.main
        let key = screen.flatMap(displayID(of:)).map(String.init) ?? ""
        let shared = thumbnails[key] ?? DesktopWallpaper(maxPixel: 480)
        thumbnails[key] = shared
        shared.refresh(for: screen)
        return shared
    }

    private static func displayID(of screen: NSScreen) -> CGDirectDisplayID? {
        screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    func refresh(for target: NSScreen? = nil) {
        guard let screen = target ?? NSScreen.main ?? NSScreen.screens.first,
              let url = Self.imageURL(for: screen),
              url != loadedURL
        else { return }
        loadedURL = url
        let maxPixel = maxPixel
        Task { [weak self] in
            let loaded = await Self.load(url, maxPixel: maxPixel)
            guard let self, self.loadedURL == url else { return }
            self.image = loaded.map { NSImage(cgImage: $0, size: .zero) }
        }
    }

    private static func imageURL(for screen: NSScreen) -> URL? {
        let reported = NSWorkspace.shared.desktopImageURL(for: screen)
        // For aerial wallpapers macOS reports only a generic placeholder, so look up the chosen aerial.
        if reported == nil || reported?.lastPathComponent == "DefaultDesktop.heic",
           let aerial = aerialURL(for: screen) {
            return aerial
        }
        return reported
    }

    /// The downloaded aerial video when there is one. The system thumbnail is tiny, so it is only a fallback.
    private static func aerialURL(for screen: NSScreen) -> URL? {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let root = support.appendingPathComponent("com.apple.wallpaper", isDirectory: true)
        guard let data = try? Data(contentsOf: root.appendingPathComponent("Store/Index.plist")),
              let index = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }

        var candidates: [Any?] = []
        if let number = displayID(of: screen),
           let uuid = CGDisplayCreateUUIDFromDisplayID(number)?.takeRetainedValue(),
           let name = CFUUIDCreateString(nil, uuid) as String? {
            candidates.append((index["Displays"] as? [String: Any])?[name])
        }
        candidates.append(index["AllSpacesAndDisplays"])
        candidates.append(index["SystemDefault"])

        for case let entry as [String: Any] in candidates {
            guard let desktop = entry["Desktop"] as? [String: Any],
                  let content = desktop["Content"] as? [String: Any],
                  let choice = (content["Choices"] as? [[String: Any]])?.first
            else { continue }
            guard choice["Provider"] as? String == "com.apple.wallpaper.choice.aerials",
                  let blob = choice["Configuration"] as? Data,
                  let config = try? PropertyListSerialization.propertyList(from: blob, format: nil) as? [String: Any],
                  let raw = config["assetID"] as? String,
                  let assetID = UUID(uuidString: raw)
            else { return nil }
            return ["aerials/videos/\(assetID.uuidString).mov", "aerials/thumbnails/\(assetID.uuidString).png"]
                .map { root.appendingPathComponent($0) }
                .first { FileManager.default.fileExists(atPath: $0.path) }
        }
        return nil
    }

    private nonisolated static func load(_ url: URL, maxPixel: CGFloat) async -> CGImage? {
        guard url.pathExtension == "mov" else {
            return await Task.detached(priority: .userInitiated) { downsampled(url, maxPixel: maxPixel) }.value
        }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixel, height: maxPixel)
        return try? await generator.image(at: CMTime(seconds: 1, preferredTimescale: 600)).image
    }

    private nonisolated static func downsampled(_ url: URL, maxPixel: CGFloat) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ] as CFDictionary)
    }
}

/// Fills its frame with part of the desktop picture. Shows `fallback` until, or unless, one can be read.
struct DesktopWallpaperBackdrop<Fallback: View>: View {
    @StateObject private var wallpaper = DesktopWallpaper()
    @ViewBuilder let fallback: Fallback

    var body: some View {
        // The overlay keeps the picture's own size from affecting layout.
        Color.clear
            .overlay {
                if let image = wallpaper.image {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                } else {
                    fallback
                }
            }
            .clipped()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear { wallpaper.refresh() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                wallpaper.refresh()
            }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.activeSpaceDidChangeNotification)) { _ in
                wallpaper.refresh()
            }
    }
}
