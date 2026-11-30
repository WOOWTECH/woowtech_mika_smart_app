# iOS 通知、對話預覽與浮層盤點（2026-11-30）

## 基準與參考

- 本文件檢視 settings worktree 的 PR #85 基底 `dacf6f15cabfbda995227fe33e73cb58f0c719b5`，以及其後的設定樣式提交 `2babfbd4d94642b4a6384f79e0eabfddf9836034`。這是程式碼盤點，不表示目前 PR 最新內容或已出貨版本均相同。
- Owner 提供的 `Screenshot_20261130-210724.png` 是 Android 在另一個 App 上方顯示的互動式對話浮窗，含對話內容、輸入與關閉控制。這張圖不是 iOS 畫面或 iOS 功能證據。
- 下表的「兩版」指 `WoowAssistant` 上架版和 `WoowtechBot` 版：兩者使用共用 App 原始碼與 `WOOWTECHBOT` 編譯條件，功能仍受各自 plist 開關和執行條件限制。見 [project.yml](../project.yml)、[上架版 plist](../Configuration/Info-Release.plist)、[Bot 版 plist](../Configuration/Info-WoowtechBot.plist)。
- 這次沒有執行 App、模擬器、實機或遠端推播；以下「有」僅代表基準原始碼包含入口／實作，不代表交付、送達或畫面已驗證。

## 覆蓋清單

| 項目與入口 | 上架版 | Bot 版 | 程式碼可核實的行為與界線 |
| --- | --- | --- | --- |
| 設定 → 通知 → 任務通知 | 有 | 有 | [設定路由](../Sources/App/MikaAlignedSettingsView.swift)進入 [TaskNotificationSettingsView](../Sources/App/TaskNotificationSettingsView.swift)。需要你處理、任務結果兩列讀取同一 App 的 iOS 通知設定；無 Android 類似的任務進度常駐通知。權限及實際顯示由系統和使用者設定決定。 |
| 本機任務通知 | 有 | 有 | [種類與固定內容](../Sources/AssistantDomain/TaskNotificationTypes.swift)包括完成、待核准、測試、網頁暫停及需要處理；[OS adapter](../Sources/App/TaskNotificationCenterAdapter.swift)只建立本地化固定標題、內文及可選聲音，不帶對話內容、附件或自訂動作。前景已在相關目的地時會抑制橫幅；其他情況請求 banner/list，實際呈現仍由 iOS 控制。預設點按只導到聊天或瀏覽器，不能在通知中核准操作。 |
| 收件匣鈴鐺 → Bot 遠端推播設定 | 功能開關關閉，鈴鐺不顯示 | 功能開關開啟，鈴鐺及設定頁有條件可達 | [入口](../Sources/App/BotConversationViews.swift)、[設定頁](../Sources/App/BotWorkspaceSheets.swift)、[旗標](../Sources/App/AppEditionFeatures.swift)。Bot 版還需要使用者啟用、通知權限、正確 Firebase 設定、HTTPS 已登入服務及服務端支援；開關為 true 不保證可註冊或送達。依 [BotPushController](../Sources/App/BotPushController.swift)，原生配對服務排除於現有網站 cookie 推播註冊，標為服務尚未就緒；註冊確認也不等於送達確認。 |
| Bot 遠端通知內容預覽 | 功能關閉 | 有條件實作，未驗證送達 | 兩版 target 都嵌入 [通知服務擴充](../Sources/BotNotificationService/NotificationService.swift)；Bot 開關及服務註冊條件仍適用。擴充嘗試使用已驗證服務的憑證取得 bot 名稱及回覆摘要；沒有憑證、取得失敗或逾時則保留原本的通用通知內容。這是系統通知內容處理，不是自訂通知畫面或聊天浮窗。通知分類沒有自訂按鈕；有效的預設點按會經 App 檢查後開啟對話。鎖定畫面預覽可見性由 iOS 設定控制。 |
| App 內即時對話與收件匣摘要 | 有 | 有 | [ContentView](../Sources/App/ContentView.swift)將串流回覆顯示在聊天逐字稿內；[BotConversationViews](../Sources/App/BotConversationViews.swift)列出對話及摘要。這些內容在 App 介面中，並非跨 App 可互動預覽。是否有實際內容取決於對話及服務狀態。 |
| App 內網頁任務小預覽、展開和接手 | 有 | 有 | [ChatWebTaskViews](../Sources/App/ChatWebTaskViews.swift)顯示任務網頁，不是聊天浮窗；[ContentView](../Sources/App/ContentView.swift)只在聊天頁且歷史抽屜未覆蓋時顯示。小預覽在輔助使用文字大小或高度小於 700 時預設隱藏，可由任務介面操作；展開網頁只有進入使用者接手時允許網頁互動。App 到背景時的暫停／提示邏輯不保證任務在背景繼續。 |
| App 內選單、抽屜、詳情面板、附件預覽 | 有 | 有 | [ContentView](../Sources/App/ContentView.swift)、[BotUIComponents](../Sources/App/BotUIComponents.swift)與 [BotDetailPanel](../Sources/App/BotDetailPanel.swift)實作 App 內 overlay/popover/面板；[ChatAttachmentViews](../Sources/App/ChatAttachmentViews.swift)以系統 Quick Look 控制器呈現附件。系統呈現的介面也不等於可停留在其他 App 上的聊天浮窗。 |

本次檢索 App 原始碼、設定及 target 定義，未找到與參考圖相當的跨其他 App 互動式聊天浮窗，亦未找到 Picture in Picture、Live Activity 或自訂通知內容擴充的實作。這是對此基準程式碼的觀察，並非對所有 iOS App 的能力作一般斷言。

## 待驗證與後續驗收

- 在兩版各自執行：設定頁進出及通知權限狀態、前景同目的地抑制、前景其他目的地的系統呈現、本機通知點按目的地、需要核准時只能回到 App 決定；還要測通知關閉及 Focus 等系統設定。既有 [NotificationUITests](../Tests/WoowAssistantUITests/NotificationUITests.swift) 含系統橫幅流程；[ChatStreamingUITests](../Tests/WoowAssistantUITests/ChatStreamingUITests.swift) 含通知送出嘗試的觀察。測試程式存在不等於本次已通過。
- 在兩版測聊天摘要、App 內選單與詳情面板、網頁預覽顯示／收合／切換畫面和接手狀態，覆蓋小螢幕、橫向、深淺色及輔助使用文字大小。網頁接手展開工具列目前三個按鈕固定在同一個 `HStack`，大字或窄寬可能擠壓；是否真的截斷、遮擋或無法操作尚未以畫面確認。[ChatWebTaskUITests](../Tests/WoowAssistantUITests/ChatWebTaskUITests.swift)已有 fixture 接手流程，但不等於已覆蓋這些佈局。
- Bot 遠端推播需要另行確認對應建置設定、服務註冊、背景／前景系統呈現、摘要及通用回退、點按後目的地；實際 APNs 送達與鎖定畫面須在獲授權的環境另驗。本次沒有執行、沒有推播到任何裝置，也沒有把假服務或模擬器結果當成實機送達。
- 本次無法檢查 iOS 實際截圖、VoiceOver 焦點、Quick Look 可支援的各類附件、系統通知文字隱私設定或背景執行時序。無畫面證據下未修改這些 UI，也未聲稱與 Android 參考圖視覺一致。
