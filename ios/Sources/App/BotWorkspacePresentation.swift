#if WOOWTECHBOT
import AssistantPersistence
import Foundation
import SwiftUI

enum BotWorkspaceScript {
    /// The controls added to the website's sidebar: ⇄, and 🔔 only where bot push is on (AppEditionFeatures.botPush).
    static let actions: [String] = AppEditionFeatures.botPush ? ["services", "notifications"] : ["services"]
    private static let template: String? = {
        guard let url = Bundle.main.url(forResource: "workspace-controls", withExtension: "js") else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }()
    static func source(dark: Bool, localizer: AppLocalizer) -> String? {
        let english = localizer.language == .english
        let config: [String: Any] = ["skin": dark ? "midnight" : "daylight", "actions": actions,
                                     "services": english ? "Switch assistant or service" : "切換助理／服務", "notifications": english ? "Notifications" : "通知"]
        guard let template, let data = try? JSONSerialization.data(withJSONObject: config),
              let json = String(data: data, encoding: .utf8) else { return nil }
        return template.replacingOccurrences(of: "__WOOW_CONFIGURATION__", with: json)
    }
}
#endif
