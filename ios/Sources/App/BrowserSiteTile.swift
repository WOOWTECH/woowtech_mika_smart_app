import AssistantBrowser
import SwiftUI
import UIKit

/// Play's SiteTile (BrowserPageParts.kt): a saved site icon on white (62% of the
/// tile, a hairline edge); without one, the host's fixed colour with the name's
/// first character. The icon file is read off the main thread and kept in a small
/// in-process cache by file and save time, as Play's SiteIcons LruCache(64).
/// 54 points with 16 corners in 常用網站, 28 with 8 in the rows (Play's TileShape
/// and MiniShape). Decorative: the row or button around it carries the name.
struct BrowserSiteTile: View {
    let face: BrowserSiteFace
    let size: CGFloat
    @Environment(\.colorScheme) private var colorScheme
    @State private var loaded: (key: String, image: UIImage)?

    private var key: String? { face.icon.map { $0.path + "@" + String(face.iconAtMs) } }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size > 40 ? 16 : 8)
        let iconKey = key
        let image = iconKey.flatMap { wanted in loaded?.key == wanted ? loaded?.image : BrowserSiteIconCache.image(wanted) }
        Group {
            if let image {
                Image(uiImage: image).resizable().interpolation(.high).scaledToFit()
                    .frame(width: size * 0.62, height: size * 0.62)
                    .frame(width: size, height: size)
                    .background(Color.white, in: shape)
                    .overlay(shape.stroke(BrowserPalette(colorScheme).edge, lineWidth: 0.5))
                    .clipShape(shape)
            } else {
                Text(verbatim: face.initial)
                    .font(.system(size: size > 40 ? 20 : 13, weight: .bold))
                    .foregroundStyle(.white).lineLimit(1)
                    .frame(width: size, height: size)
                    .background(Self.color(face.color), in: shape)
            }
        }
        .accessibilityHidden(true)
        .task(id: iconKey) {
            guard let key = iconKey, let file = face.icon, loaded?.key != key else { return }
            if let image = await BrowserSiteIconCache.load(file, key: key) { loaded = (key, image) }
        }
    }

    /// An ARGB colour from BrowserSiteTiles.palette.
    static func color(_ argb: UInt32) -> Color {
        Color(.sRGB, red: Double((argb >> 16) & 0xFF) / 255, green: Double((argb >> 8) & 0xFF) / 255,
              blue: Double(argb & 0xFF) / 255, opacity: Double((argb >> 24) & 0xFF) / 255)
    }
}

/// Play's SiteIcons: decoded icons by "file@saved time", at most 64.
enum BrowserSiteIconCache {
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 64
        return cache
    }()

    static func image(_ key: String) -> UIImage? { cache.object(forKey: key as NSString) }

    static func load(_ file: URL, key: String) async -> UIImage? {
        if let hit = image(key) { return hit }
        let path = file.path
        let image = await Task.detached(priority: .utility) { UIImage(contentsOfFile: path) }.value
        if let image { cache.setObject(image, forKey: key as NSString) }
        return image
    }
}
