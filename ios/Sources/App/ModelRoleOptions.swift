#if os(iOS)
import AssistantModels
import SwiftUI

extension MikaModelSettingsDetailView {
    /// The rows under a role's card on Settings › 模型 (Android RoleCard: 思考強度 and 上下文與壓縮,
    /// b9 and b10), also on the first launch. Nothing yet.
    @ViewBuilder func roleOptions(_ role: ModelRole) -> some View {}
}
#endif
