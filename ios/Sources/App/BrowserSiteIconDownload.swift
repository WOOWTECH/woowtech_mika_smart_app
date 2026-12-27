import AssistantBrowser
import AssistantModels
import Foundation
import ImageIO
import Network
import UIKit

/// Play saves the icon its WebView receives (UserBrowser onIcon): at least 16
/// pixels, scaled to at most 128 pixels square, as PNG. WebKit gives no icon on
/// iOS, so the address BrowserSiteIcons.source picked is fetched here: through
/// the browser's proxy (WebProxy, like the page itself), without cookies or a
/// cache, only following redirects the browser may open, and at most
/// BrowserSiteIcons.maximumBytes. Any failure just leaves the tile with its
/// colour and first character.
enum BrowserSiteIconDownload {
    static func png(from icon: URL, page: URL) async -> Data? {
        guard let data = await fetch(icon, page: page) else { return nil }
        return scaled(data)
    }

    private static func fetch(_ icon: URL, page: URL) async -> Data? {
        if icon.scheme?.lowercased() == "data" {
            guard let data = try? Data(contentsOf: icon), data.count <= BrowserSiteIcons.maximumBytes else { return nil }
            return data
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 15
        configuration.proxyConfigurations = WebProxy.configurations(for: NetworkProxy.shared.current())
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: icon)
        request.setValue("image/*", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await session.data(for: request, delegate: Redirects(page: page)),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              let final = http.url, BrowserSiteIcons.allows(final, page: page),
              !data.isEmpty, data.count <= BrowserSiteIcons.maximumBytes else { return nil }
        return data
    }

    /// The largest bitmap in the file up to 256 pixels (an .ico holds several), else the first; nil below 16 pixels.
    static func scaled(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let count = min(CGImageSourceGetCount(source), 16)
        var best: CGImage?
        for index in 0..<count {
            guard let image = CGImageSourceCreateImageAtIndex(source, index, nil) else { continue }
            guard let current = best else { best = image; continue }
            if image.width <= 256 && (image.width > current.width || current.width > 256) { best = image }
        }
        guard let image = best, let side = BrowserSiteIcons.side(width: image.width, height: image.height) else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let size = CGSize(width: side, height: side)
        // Like Play's createScaledBitmap(icon, side, side): the bitmap fills the square.
        return UIGraphicsImageRenderer(size: size, format: format).pngData { _ in
            UIImage(cgImage: image).draw(in: CGRect(origin: .zero, size: size))
        }
    }

    private final class Redirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        let page: URL
        init(page: URL) { self.page = page }
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            guard let url = request.url, BrowserSiteIcons.allows(url, page: page) else { return nil }
            return request
        }
    }
}
