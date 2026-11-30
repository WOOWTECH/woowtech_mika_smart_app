# iOS 設定、次頁、配對與引導盤點（2026-11-30）

基底 `dacf6f15cabfbda995227fe33e73cb58f0c719b5`；此表是**原始碼路由盤點**，不等同逐頁點擊或實機驗收。盤點期間 PR #85 前進至 `91b1070262ec0495918696a4875dfb79a3a1eba4`，該提交修改原生配對畫面及其 UI 測試；配對畫面詳細樣式應依整合後最新版本另行複核。參考圖片是 Android「手機操作」的深色引導：深色背景、中性圓角卡片、列分隔、藍色當前步驟及綠色完成狀態。USB／無線偵錯、Android 無障礙讀碼及虛擬手機是 Android 能力，不是 iOS 功能，本次沒有新增入口或仿作能力。

## 版本與入口

`project.yml` 的 `WoowAssistant` target 對兩版均定義 `WOOWTECHBOT`；`project-woowtechbot.yml` include 該專案並覆寫 Bot 的 identity、資源和 plist。因此兩版的本機設定主路徑與 `MikaSettingsPalette` 都採用藍／灰 woowtechbot 風格，不可把條件編譯的 `#else` Apporo 介面誤當成上架版。入口由 `ContentView.swift` 的 `sectionContent`、`BotConversationViews.swift` 的歷史清單／選單及 `BotDetailPanel.swift` 提供。以下「兩版」是專案設定中的路由；具體內容仍受資料、使用者選擇、權限與伺服器狀態影響。

| 可達路由與條件 | 上架版 | Bot 版 | 程式碼中的樣式與覆蓋狀態 |
|---|---|---|---|
| 歷史清單設定 → 設定根頁 | 有 | 有 | `MikaAlignedSettingsView`：狀態卡、模型、語言與外觀、通知、我的資料、進階、關於；共用 `MikaSettingsCard/Row`。本次調整共用列間距與大字標題換行。 |
| 設定 → 模型 | 有 | 有 | `MikaModelSettingsDetailView`：主／看圖／輕量角色、服務商、新增或編輯及測試、帳號登入、授權提示、Token 用量；分組卡、欄位及部分 sheet。列表、帳號與網路狀態依實際設定。 |
| 模型 → 主／看圖／輕量模型挑選；模型 → 語音輸入 | 有 | 有 | 共用角色挑選和 `MikaSettingsRadioRow`；裝置辨識及關閉均有。服務商語音由 `WoowFeatureProviderSpeech` 控制，release 上架 plist 關、Bot plist 開，實際提供者能力與同意仍需確認。 |
| 設定 → 語言與外觀 | 有 | 有 | `MikaLanguageAppearanceView`：外觀與語言單選卡。兩版均使用設定 radio；本次修正深色淺藍選取圓點的前景對比。選項、持久化及實際 Dynamic Type 視覺仍待執行 UI 測試。 |
| 設定 → 通知 | 有 | 有 | `TaskNotificationSettingsView`：任務通知狀態及 iOS 系統通知設定；兩種任務通知共用 iOS app 層級設定。這與服務端 Bot 推播分開。 |
| 設定 → 我的資料；亦可由工具捷徑進入 | 有 | 有 | `MemoryDataView`：記憶／技能／待確認分頁、搜尋、編輯與分享、偏好開關、網站登入、已存路線及清除確認。可見操作依資料與儲存可用狀態而定；主要卡片共用設定樣式，編輯另有 dialog/sheet。 |
| 我的資料 → 網站登入／已存路線 | 有 | 有 | 由 `MemoryDataView` 推入 `WebsiteSignInsView`、`SavedRoutesView`；網站登入可回瀏覽器。需分別核對空、已存、刪除及返回路徑。 |
| 設定 → 進階與其他 → MCP 伺服器 | 有 | 有 | `MikaAdvancedSettingsView` → `MCPToolsView`；列表為設定卡與按鈕，`WOOWTECHBOT` 新增／編輯使用 `MCPServerDialog`。測試、登入及工具清單取決於伺服器。 |
| 設定 → 關於；歷史選單也可直達 | 有 | 有 | `MikaAboutView` 的版本、回饋、隱私政策、授權；回饋 sheet 可進診斷／複製／分享。設定列使用共用 row，授權與系統分享另行呈現。 |
| 瀏覽器 → 更多 → 搜尋引擎 | 有 | 有 | `BrowserSearchSettingsView` 是系統 `Form`／`NavigationStack` sheet，與設定卡樣式仍有差距；保留現有鍵盤避讓、名稱與網址驗證，未在本次改寫。 |
| 切換助理／服務 → 新增 | 有 | 有 | `BotServicesSheet` → `BotAddServiceDialog`：掃 QR、手動原生配對、或新增舊版網頁服務；Bot sheet/card/dialog 樣式。配對詳情交另一線 `BotNativePairingView`，本次無重疊修改。 |
| 原生配對 → 手動／相機 → 確認目的地 → 連線 | 有 | 有 | `BotNativePairingView` 以 `BotSheetScaffold`、`BotCard` 與確認 dialog 呈現；相機不支援或未授權可改手動。未兌換配對、未檢查真實服務或相機；本次只盤點呼叫點。 |
| 已開啟原生服務 → 管理 | 有 | 有 | `ContentView` 按 `nativePairing` 開啟 `BotNativeServiceScreen`；該畫面的管理是移除服務並登出，不應宣稱具有網頁服務管理的所有操作。 |
| 已開啟舊版網頁服務 → 管理 | 有 | 有 | `BotWebSession` → `BotManageSheet`：掃 QR、重新載入、分享、下載、中斷、登出、移除及確認。網頁內容由伺服器提供，無法從此 repo 靜態斷言各部署的所有設定次頁。 |
| 服務 Bot 推播通知 sheet | plist 關閉入口 | plist 開啟入口 | `AppEditionFeatures.botPush` 控制選單／網頁通知入口；`BotNotificationsSheet` 顯示權限、設定與各服務狀態。plist 開啟不代表 APNs 註冊或投遞成功。 |
| 首次啟動 → 歡迎 → 模型設定／稍後再說 | 條件成立時有 | 條件成立時有 | `FirstLaunchOnboarding`：沒有既有服務、可讀模型設定且未完成設定時才啟動；歡迎使用設定卡、模型頁含下一步。已有服務可略過；「稍後」不標記完成。沒有 Android 手機除錯步驟。 |

功能開關以 `Configuration/Info-Release.plist`、`Info-Debug.plist` 及 `Info-WoowtechBot.plist` 為準：上架版 `AskThisPage`、`BotPush`、`ProviderSpeech`、`DenyPageMedia` 為 false；Bot 版為 true。Debug 測試參數可覆寫其中部分旗標，不代表 release 行為。

## 路由原始碼索引

- 共用入口：[ContentView](../Sources/App/ContentView.swift)、[歷史清單與選單](../Sources/App/BotConversationViews.swift)、[設定根頁與進階](../Sources/App/MikaAlignedSettingsView.swift)。
- 子頁：[模型與角色](../Sources/App/ModelProviderSettingsView.swift)、[語音](../Sources/App/VoiceSettingsView.swift)、[語言與外觀](../Sources/App/MikaLanguageAppearanceView.swift)、[任務通知](../Sources/App/TaskNotificationSettingsView.swift)、[我的資料](../Sources/App/MemoryDataView.swift)、[MCP](../Sources/App/MCPToolsView.swift)、[關於](../Sources/App/MikaAboutView.swift)、[瀏覽器搜尋引擎](../Sources/App/BrowserSearchSettingsView.swift)。
- 服務、配對與引導：[服務切換／管理／通知 sheet](../Sources/App/BotWorkspaceSheets.swift)、[網頁服務](../Sources/App/BotWebSession.swift)、[原生服務](../Sources/App/BotNativeServiceScreen.swift)、[原生配對](../Sources/App/BotNativePairingView.swift)、[首次啟動](../Sources/App/OnboardingView.swift)。
- 版本與樣式：[專案](../project.yml)、[Bot 專案](../project-woowtechbot.yml)、[功能開關](../Sources/App/AppEditionFeatures.swift)、[設定共用元件](../Sources/App/MikaSettingsStyle.swift)。

## 本次改動與檢查

- `MikaSettingsRadioRow` 選取點改用現有 `MikaVisualPalette.onAccent`：深色為深色點、淺色為白點。共用於語言、外觀、語音及模型角色等單選列；沒有改動選擇與儲存邏輯。
- `MikaSettingsRow` 加入上下留白，標題允許垂直換行，影響設定根頁、進階、關於、Token 用量的共用列；原有輔助大字值的 AX3 上限保留，避免假定已解決長單字斷行。
- `python3 ios/scripts/test_settings_selection_contrast.py`：兩項通過。依原始碼色票計算，深色選取點對比 9.55:1（原白點 1.93:1），淺色白點 5.38:1；這是色票／來源連線檢查，不是螢幕量測。
- `SelfConfigurationUITests.testSettingsRowsAndAppearanceSelectionAtAccessibilitySize` 新增兩版可執行的 UI 驗收案例；本次未 build、未執行 UI 測試。

## 未知與後續驗收

1. 上表為可從程式碼追蹤的路徑，並非兩版每一畫面都已在執行中的 App 打開；特別是分享、權限、登出、模型／MCP 網路錯誤和各種 dialog 尚未逐態驗證。
2. 在各版 iPhone 與 iPad、深／淺色及一般／輔助大字執行設定根頁、語言／外觀、語音、角色選取與返回流程，檢查裁切、分隔、選取狀態與 VoiceOver；新 UI 測試須先由整合線編譯與執行。普通字級的長 provider 值仍可能被單行截斷。
3. Bot sheet 的關閉按鈕、固定標題、原生配對與相機／取消流程由另一線處理與驗證；此工作未修改 `BotNativePairingView.swift`。真實 QR、服務端 session、iOS 相機與推播尚未驗證。
4. Browser 搜尋引擎、部分模型與 MCP 次頁仍含系統表單／原生 sheet；是否需要逐頁視覺改版需以實際畫面及鍵盤、窄寬度驗收決定。服務端 web 設定因版本、功能及登入不同，仍需連到目標部署後盤點，不能憑本機 wrapper 宣稱完整。
5. 本次未操作實體裝置，未測量真實螢幕對比或完成 App Store／TestFlight 驗收；本文件不宣稱兩版已全面視覺對齊。
