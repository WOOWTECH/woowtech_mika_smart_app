#if WOOWTECHBOT
import UIKit

/// Reads public UIKit state only. A sheet containing this web view is its host,
/// not an obstruction. Another controller presented over that host is a cover,
/// including an iPad page sheet that does not send view/scene disappearance.
@MainActor enum BotWebMediaPresentation {
    static func isObscured(_ view: UIView) -> Bool {
        guard let window = view.window, let root = window.rootViewController else { return true }
        var responders = Set<ObjectIdentifier>()
        var next: UIResponder? = view
        var controllers = [root]
        while let item = next {
            guard responders.count < 128, responders.insert(ObjectIdentifier(item)).inserted else { return true }
            if let controller = item as? UIViewController { controllers.append(controller) }
            next = item.next
        }
        var visited = Set<ObjectIdentifier>()
        for controller in controllers {
            var current: UIViewController? = controller
            while let item = current, visited.insert(ObjectIdentifier(item)).inserted {
                guard visited.count < 128 else { return true }
                guard let presented = item.presentedViewController else { break }
                // Use viewIfLoaded: observation must not create or present a view.
                guard let host = presented.viewIfLoaded, view === host || view.isDescendant(of: host) else { return true }
                current = presented
            }
        }
        return false
    }
}
#endif
