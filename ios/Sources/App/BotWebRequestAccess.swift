#if WOOWTECHBOT
import Foundation
import WebKit

/// WebKit's Objective-C accessors can return nil on initial app-initiated
/// navigation on supported older systems, despite the nonoptional Swift import.
/// Read the public properties as optional objects before bridging URLRequest.
/// Missing frame information never supplies a source URL or native authority.
@MainActor enum BotWebRequestAccess {
    static func sourceFrame(of action: WKNavigationAction) -> WKFrameInfo? {
        action.value(forKey: #keyPath(WKNavigationAction.sourceFrame)) as? WKFrameInfo
    }

    static func request(of action: WKNavigationAction) -> URLRequest? {
        guard let request = action.value(forKey: #keyPath(WKNavigationAction.request)) as? NSURLRequest else { return nil }
        return request as URLRequest
    }

    static func url(of frame: WKFrameInfo?) -> URL? {
        requestURL(of: frame)
    }

    /// The nullable Objective-C boundary is separately testable without
    /// constructing a WKFrameInfo, which is created and owned by WebKit.
    static func requestURL(of object: NSObject?) -> URL? {
        guard let object, object.responds(to: #selector(getter: WKFrameInfo.request)) else { return nil }
        let request = object.value(forKey: #keyPath(WKFrameInfo.request)) as? NSURLRequest
        return request?.url
    }
}
#endif
