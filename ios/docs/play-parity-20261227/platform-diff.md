# iOS 和 Play 版的平台差異表（12/27）

只讀查核。沒有建置、沒有 push、沒碰實機。比對的兩邊：
- Play：0.1.37-play.10＝e1606772（woowtech flavor）。
- iOS：ae94b6dc（本分支的 ios/）。

「出處」寫法：P: 是 e1606772 底下的路徑，I: 是 ios/ 底下的路徑。`…` 代表 `app/src/main/java/com/wangzan101/mika`。
分類：same＝已一致；ios_only＝iOS 有、Play 沒有；play_only_doable＝Play 有、iOS 能做還沒做；play_only_impossible＝iOS 做不到；differs＝兩邊都有，但做法或用詞不同。
「等 Android」＝要不要等 Android 驗收結果才能定。

owner 12/25 的規則（decisions-20261225.md「iOS 平台題」）：第 4 題 iOS 有、Play 沒有的先用開關關掉並列表；第 5 題 Play 有、iOS 做不到的不做，記進本表。

**12/27 更新**：B4e、F4、D1、G11 和 5 個 iOS 獨有功能（C3、C7／D3、D5、D9、F3）已有決定：owner 12/27 透過 cluster1 轉達採用「(c)3 全照建議」。照決定改的程式都只在本機分支（commit 見第十二節），本機已改、未編譯、未實測；這些列的「已一致」都要等 GitHub runner 編譯、跑測試後才算數。12/27 晚另照 Play 改了 B5、B6、G5、F5（同樣本機已改、未編譯、未實測，commit 見第十二節）。表中其他列沒有重查，仍是 12/27 上午的唯讀結果。

## 一、導覽與側欄

| # | 項目 | Play | iOS | 分類 | 等 Android | 怎麼處理 |
|---|---|---|---|---|---|---|
| A1 | 收件匣頂列：⚙（設定／關於）、⇄、＋（新對話／新增服務） | P:…/ui/BotUiHistory.kt:199-222 | I:Sources/App/BotConversationViews.swift:231-249,447-463 | same | 否 | — |
| A2 | 頂列 🔔 通知 | 有（BotUiHistory.kt:213） | botPush 關，按鈕藏起來（BotConversationViews.swift:242-247；Info-Release.plist:53-54） | play_only_doable | 否 | 推播做好後打開開關 |
| A3 | 收件匣標題列、本機助理卡、機器人分段 | BotUiHistory.kt:225-260 | BotConversationViews.swift:252-300 | same | 否 | — |
| A4 | 平板常駐側欄（768 寬起，寬 280） | P:…/ui/components/Adaptive.kt:35-36 | I:ContentView.swift:33-35 | same | 否 | — |
| A5 | 重開 App 回到上次的服務 | P:…/woowbot/BotResumeEntry.kt | I:BotWorkspaceStore.swift:49-50,341 | same | 否 | — |
| A6 | 快捷功能：記憶與技能、MCP 伺服器、瀏覽器、檔案 | BotUiHistory.kt:174-181 | BotConversationViews.swift:465-472 | same | 否 | — |
| A7 | 快捷功能「定時任務」 | BotUiHistory.kt:173；PlansScreen.kt；精確鬧鐘權限 main AndroidManifest.xml:16 | 沒查到排程程式 | play_only_impossible | 否 | iOS 不能在指定時間在背景跑 AI 任務。記入本表，這輪不做 |
| A8 | 快捷功能／進階「連接電腦」（電腦透過中繼使用手機上的助理） | BotUiHistory.kt:176；PlayTransportPolicy.kt:14-18 | 沒有 | play_only_impossible | 否 | 前景時技術上能連，但 iOS 不能像 Play 在背景一直連著。要 owner 確認歸類 |
| A9 | 快捷功能「背景螢幕」 | BotUiHistory.kt:178；ScreensScreen.kt | 沒有 | play_only_impossible | 否 | 記入本表 |
| A10 | 收件匣搜尋、列選單（名稱與圖示、置頂、刪除） | BotUiHistory.kt | BotConversationViews.swift:473-494 | same（沒逐項比） | 否 | 畫面實測時再核對 |

## 二、設定

| # | 項目 | Play | iOS | 分類 | 等 Android | 怎麼處理 |
|---|---|---|---|---|---|---|
| B1 | 設定怎麼呈現 | 底部面板，寬螢幕置中視窗（MainActivity.kt:337,537,543；BotUiSettingsSheet.kt:66-80） | 整頁 NavigationStack（ContentView.swift:578-582） | differs | 是 | Android 設定頁還在對齊，等它定案 |
| B2 | 狀態卡（一切就緒、去修） | SettingsScreen.kt:289 | MikaAlignedSettingsView.swift:74,160-190 | same | 否 | — |
| B3 | 常用：模型、語言與外觀、通知 | SettingsScreen.kt:291-307；strings_settings.xml:6-14 | MikaAlignedSettingsView.swift:76-110；AppText.swift:3437-3443 | same | 否 | — |
| B4a | 任務執行 › 自主模式（付款仍會先問） | SettingsSubPages.kt:209-214（DuringWorkScreen 第一組，不分版本都畫）；DeveloperOptionsScreen.kt:40-44 AutonomyCopy；ApprovalStore.kt（預設關）；ApprovalControl.kt；PlayApprovalPolicy.kt（商店版 paymentsAlwaysAsk＝PLAY_EDITION＝true）；core action/ConfirmDecision.kt:63-102；woowtech strings_woowtech.xml:29-32 | 12/27 照 Play 加：「設定 › 任務執行」最上面一組「做事方式」，一列「自主模式」（沒有圖示，跟 Play 的 ListRow(null, …) 一樣），預設關（新鍵 taskRun.autonomous.v1）；說明照 Play 渥屋版原文「開啟後渥屋助理不停下來問就把任務做完；付款不論開關，一律先問你。」（英文版照 strings_woowtech.xml＋品牌替換後的「How woowtech agent works」）；首頁「任務執行」副標改成「自主模式、螢幕常亮與步數上限」。只有使用者能改：settings_list／settings_set 不列也改不了（Play 商店版 SelfConfigImpl 也只有外觀和螢幕常亮）。接到 iOS 的確認流程：每個請求開始時讀一次（ChatSession.requestAutonomous），交給網頁工作（ChatWebTaskSession → ChatWebTaskRunner.Settings.approval＝ChatWebApproval）；ChatWebApproval 照 Play ConfirmDecision 的規則「自主而且付款不必先問才放行」，iOS 跟 Play 商店版一樣 paymentsAlwaysAsk＝true，所以下單、頁面有應付金額時的送出／刪除照樣要「允許這一次」，付款照樣交給使用者 （MikaAlignedSettingsView.swift、SelfConfigurationStore.swift、ChatWebSpending.swift、ChatWebTaskRunner.swift、ChatWebTaskSession.swift、ChatSession.swift、AppText.json） | play_only_doable→照 Play（本機已改、未編譯、未實測） | 否 | 已知差異：① Play 商店版的開關除了付款以外還會跳過兩種詢問：工具自己聲明要問的（只有 root 指令，商店版沒有）、找不到點在哪個元素上的動作（Unresolved），iOS 網頁工作的動作都是用控制項編號點，不會有後者，所以兩邊實際要問的步驟一樣，開關在 iOS 不改變任何詢問；② Play 換開關時正在跑的任務也跟著換（ApprovalControl.setAutonomous），iOS 只在請求開始時讀，商店版付款永遠先問，所以沒有看得出來的差別；③ 首頁副標 Play 渥屋版是「自主模式、螢幕常亮、步數上限與同時任務數」（strings_woowtech.xml:29），iOS 不寫「同時任務數」（Play 上架版也看不到那一列，見 B4d）；④ Play 電腦經 MCP 交來的任務不管開關一律詢問，iOS 沒有這種任務。測試：SelfConfigurationTests.taskAutonomy（預設關、只寫自己的鍵、助手看不到也改不了）、ChatWebTaskChecks.actions（自主模式開著下單照樣要同意、付款照樣交給使用者、應徵不問）、TaskRunSettingsTests.testTheTaskRunTextIsPlays（文字）、SelfConfigurationUITests.testAutonomousModeFollowsPlay（第一列、預設關、說明、重開仍在），等 runner 跑 |
| B4b | 任務執行 › 任務進行時螢幕常亮 | SettingsSubPages.kt:220-222；FeatureFlags.kt:51（預設開）；TaskRun.kt:553、KeepAwake.kt | 12/27 照 Play 加：「設定 › 任務執行 › 螢幕保持常亮」，預設開（鍵 taskRun.keepScreenOn.v1）。任務進行中（ChatSession.isWorking：模型回覆、工具、網頁工作）而且 App 在前景時，TaskScreenAwake 把 UIApplication.isIdleTimerDisabled 設成 true；任務結束或 App 離開前景就設回 false，回到前景時任務還在跑就再設回 true。跟 Play 的 TaskRun 一樣在任務開始時讀設定，任務中改的（包括助手用 settings_set 改的）從下一個任務起算（52b017f4c；ContentView.swift、TaskScreenAwake.swift） | play_only_doable→照 Play（本機已改、未編譯、未實測） | 是 | 已知差異：① Play 的說明是「任務進行時螢幕不熄滅（沒在用時照常變暗），結束後恢復」，iOS 關掉閒置計時器後螢幕也不會變暗，所以拿掉括號那句；② Play 在等使用者接手／回答時，3 秒後先放開（KeepAwake.releaseLater），iOS 在網頁工作等使用者時（isWorking 仍是 true）照樣保持常亮。測試：SelfConfigurationTests.taskRunSettings、TaskRunSettingsTests（開關規則、離開前景、任務開始時才讀）、SelfConfigurationUITests.testKeepScreenOnAndStepLimitFollowPlay，等 runner 跑 |
| B4c | 任務執行 › 步數上限 | SettingsSubPages.kt:223-289（StepLimitDialog）；FeatureFlags.kt:44-48（預設 null＝不限制，最多 500）；TaskRun.kt:779-783；AgentLoop.kt finalTurn | 12/27 照 Play 加：「設定 › 任務執行 › 每個任務的步數上限」，預設「不限制」（鍵 taskRun.stepLimit.v1，存 0＝不限制）。點了開對話框：說明、不限制、30／60／120／240 步，點了就套用；「自訂（1–500）」輸入框只收數字、最多 3 位，1–500 才能按「使用」，否則顯示「請輸入 1 到 500 的整數。」；目前是自訂的數時輸入框帶著它。接到原本寫死的步數上限：MCP 步驟（MCPConversationLimits，原本固定 60）用設定值當模型呼叫和工具呼叫上限，執行器的上限檢查從 60 放寬到 500；技能工具步驟（ChatSkillRunLimits，自己的上限 10 次模型、12 次工具）只有設定值比它小時才跟著降。網頁工作（ChatWebTaskRunner，原本沒有步數上限）也照 Play 的 AgentLoop 接上：開始網頁工作的那次聊天回覆算第 1 步，之後每次模型回合加 1 步，到上限就停（驗收時補上，在網頁上問的問題也算）。請求開始時讀一次。被使用者設的上限停下時，回覆顯示「已達到 N 步上限，任務沒有完成。」（Play StopRules.stepLimit 的話）（52b017f4c；ChatSession.swift、MCPConversationTypes.swift、ChatSkillTools.swift、MikaAlignedSettingsView.swift） | play_only_doable→照 Play（本機已改、未編譯、未實測） | 是 | 已知差異：① Play「不限制」真的沒有上限；iOS 的 MCP 步驟仍要一個數，不限制時是 500 步，而且照舊 30 分鐘就停；技能工具步驟不限制時照舊 10／12 次；② Play 用完步數後還給模型最後一輪（只剩 end_not_done）讓它收尾回答，iOS 直接停下；③ Play 的對話框是置中對話框，iOS 用 sheet（「取消」「使用」在上方工具列）；④ Play 一個任務共用一個上限，iOS 的 MCP 步驟、技能工具步驟、網頁工作各自計算。測試：SelfConfigurationTests.taskRunSettings（預設、1–500、存值）、MCPConversationChecks.budgetsAndRepeatedCalls（設定值換成上限、240 被接受、1 步就停）、TaskRunSettingsTests（技能步驟上限、停下的文字、列與對話框文字）、ChatWebTaskChecks.runner（網頁工作 1／3／6 步上限與不限制）、SelfConfigurationUITests.testKeepScreenOnAndStepLimitFollowPlay，等 runner 跑 |
| B4d | 任務執行 › 同時任務數 | 只在 speed.parallelTasks 開時顯示（SettingsScreen.kt:131 `parallel = if (!speed.parallelTasks) null else …`；SettingsSubPages.kt:193、227 parallel 為 null 就不畫這一列） | 沒有 | same（12/27 查過：上架版預設不顯示） | 否 | 不做。依據：① parallelTasks 預設關（core SpeedFlags.kt:10 `parallelTasks: Boolean = false`）；② 上架版的預設值升級只開 inlineScreen、batchSteps、adaptiveVision、replay（FeatureFlags.kt:145-147 SPEED_UPGRADES v2、v3），不碰 parallelTasks；③ 唯一能打開它的是「開發者選項」的開關（DeveloperOptionsScreen.kt:34），而開發者選項只在 DetailedTraces.supportedBuild＝DEBUG 或 perf 建置類型時才列（DetailedTraces.kt:11；SettingsScreen.kt:139、155、395），上架版是 release，看不到也進不去；④ 別處沒有寫 speed_flags 的地方（setSpeed 只在 SettingsScreen.kt:221 開發者頁呼叫；商店版 settings_set 只有外觀和螢幕常亮）。所以 Play 上架版使用者永遠看不到這一列，iOS 不加就一樣。另：Play woowtech 的首頁副標仍寫「…與同時任務數」（strings_woowtech.xml:29），是 Play 自己的字串沒跟著改，見 B4a、B4e ③ |
| B4e | 任務執行 › 允許助手改自己的設定 | SettingsSubPages.kt:236-245；SelfConfigImpl.kt:19-27 | 12/27 照 Play 加回：「設定 › 任務執行 › 允許渥屋助理改自己的設定」，預設關（新鍵 selfConfiguration.assistantMayChange.v2，11/13 以前存的舊授權不算數）；打開後聊天才提供 settings_list、settings_set，能改外觀和螢幕常亮（keep_screen_on，52b017f4c 補上）（b38f56a82、a50b48969、52b017f4c；docs/ANDROID_PARITY_WORKLIST.md 該列已改） | differs→照 Play（本機已改、未編譯、未實測） | 否 | owner 12/27 透過 cluster1 轉達採用「(c)3 全照建議」：照 Play 加回。**補齊情況**：螢幕常亮已照 Play 商店版（SelfConfigImpl.kt:19-24）補上（52b017f4c：鍵 keep_screen_on、值 on／off，settings_set 收 on／true／yes、off／false／no，說明文字也照 Play 改成「（外觀、螢幕常亮）」）；內建技能 configure-mika 12/27 也照 Play 加回（本機已改、未編譯）：原文跟 Play 一字不差（core/src/main/resources/skills/configure-mika/SKILL.md，雜湊 25560ad1…，和上游 0c172724 相同），所以聊天的技能清單跟 Play 一樣永遠列出它、開關關著時模型讀到也沒有設定工具可用；目錄資源雜湊、NOTICE、SkillCatalogTests（六項、「只有它提到 settings_set」）、CheckChatSkillTools（清單 7 行）已更新。已知差異：① settings_set 給模型的說明，Play 是「改之前先說要改哪一項」，iOS 的指令回覆只能放 JSON、同一則回覆講不了話，所以改成「改完再說改了什麼、新值是什麼」（12/27 修正輪；b38f56a82 原本還多了一句「不清楚就反問」，Play 沒有，已拿掉；b38f56a82 訊息說「照 prompts/tools/settings_*.md」說得太滿）；② 給模型看的標籤 Play 寫死簡體「外观」「干活时屏幕常亮」，iOS 用同樣的字轉成繁體「外觀」「幹活時屏幕常亮」；③ 首頁「任務執行」那一列的副標，Play 是「自主模式、螢幕常亮、步數上限與同時任務數」（strings_woowtech.xml:29），iOS 只列有的「螢幕常亮與步數上限」（52b017f4c；B4a 加了自主模式後改成「自主模式、螢幕常亮與步數上限」）；④ settings_set 的說明多一句「螢幕常亮從下一個任務起算」，對應 Play 說明的「只在之後的任務生效的也要說」；⑤ iOS 內建目錄每項都另有一份可匯入成個人技能的「iOS 文字版」（configure-mika 的叫「改渥屋助理自己的設定（iOS 文字版）」，品牌名用「渥屋助理」），Play 沒有這個機制；原文裡講到 Android 才有的項目（操作節奏、靜音、膠囊、容器聯網與代理）照 Play 原樣留著，Play 商店版也一樣列不出這些項目 |
| B5 | 我的資料 › 記憶與資料的副標 | 「記憶、技能與網站登入」／"Memories, skills, and website sign-ins"（woowtech strings_woowtech.xml:26） | 12/27 照 Play 改成「記憶、技能與網站登入」／"Memories, skills, and website sign-ins"（59a6dca8b；AppText.json settingsHomeMemoryDetail，重產 AppText.swift 和兩份 App.strings） | differs→照 Play（本機已改、未編譯、未實測） | 否 | 已知差異：無。測試：MikaSettingsLocalizationTests.testSettingsMemoryAndMCPEntriesHaveCompleteTranslations 改成新字、WoowAssistantUITests.testSettingsMemoryAndMCPEntriesOpenExistingScreensAndKeepDrawerRoutes 加查副標，等 runner 跑 |
| B6 | 隱私權政策放在哪 | 設定 › 我的資料，「記憶與資料」下面一列，Info 圖示、沒有副標、右邊箭頭，點了用瀏覽器開（SettingsScreen.kt:314-317；MainActivity.kt:421-428 只在 PLAY_EDITION）；關於頁沒有這一列（AboutScreen.kt 只有回報問題、原始碼、說明）；/privacy/play（strings_woowtech.xml:61） | 12/27 照 Play 搬到「設定 › 我的資料」記憶與資料下面：Info 圖示、「隱私權政策」／"Privacy policy"、沒有副標、右邊箭頭，點了用 openURL 開 /privacy/ios（網址維持 iOS 的，MikaAboutInfo.swift MikaPrivacyPolicy）；「關於」頁拿掉這一列和它的副標「渥屋助理怎麼處理你的資料」（ec71190e8；MikaAlignedSettingsView.swift、MikaAboutView.swift、MikaAboutInfo.swift） | differs→照 Play（本機已改、未編譯、未實測） | 否 | 已知差異：① 網址分平台：iOS /privacy/ios、Play /privacy/play；② Play 只有商店版（PLAY_EDITION）有這一列，直裝版沒有；iOS 上架版、Bot 版都顯示（Bot 版也經 App Store Connect 發、AI 分享同意頁也連到同一頁）；③ 標題沿用 MikaAboutKey.privacyPolicy（關於頁專用的文字表），沒有搬進 AppText.json，文字和 Play 一樣。測試：testSettingsMemoryAndMCPEntriesOpenExistingScreensAndKeepDrawerRoutes 查這一列在記憶與資料之下、進階與其他之上（不點，點了會離開 App）、testSettingsAboutShowsInstalledVersionAndReturnsToSettings 查關於頁沒有 settings.about.privacyPolicy、PlayVisualAlignmentUITests 設定首頁觸控大小清單加上這一列，等 runner 跑 |
| B7 | 進階 › 網路代理 | SettingsScreen.kt:119-126,188,230-240,362-364；NetProxySettings.kt；NetProxyStore.kt；core/net/NetProxy.kt、ProxyAddress.kt、LocalHosts.kt；cap/web/WebProxy.kt；用處：ProviderStore.kt:1133-1145（模型、模型清單、帳號登入、語音轉文字）、McpServerStore.kt:90（MCP）、WebStack.kt:43（瀏覽器下載）；woowtechbot 自己的 OkHttp 和回報（AiResponseReportDelivery.kt）不走 | 12/27 照 Play 加：「設定 › 進階與其他 › 網路與連接」第一列「網路代理」（Link 圖示；副標照 Play 說它管哪些連線，https:// 代理、帶帳密的 SOCKS 在瀏覽器時改說不用的原因；右邊「未設定」或只寫協議、主機、連接埠的位址，不顯示帳密），下面才是 MCP 伺服器。點了開 sheet：Play 的說明、輸入框（提示 http://127.0.0.1:7890）、寫錯時就地顯示怎麼寫且「儲存」不能按；預設空＝直連。驗證照 Play 的 ProxyAddress：http、https、socks5、socks5h，要有主機和 1–65535 的連接埠，後面不能有路徑、查詢、#，可帶「使用者:密碼@」（解碼一次，+ 保留）。存在鑰匙圈（io.woowtech.assistant.net-proxy.v1，僅本機、首次解鎖後可讀，重裝後由 FreshInstallKeychainReset 清掉；UI 測試用各自的命名空間），去掉頭尾空白，空的就刪。套用範圍照 Play 的 NetProxy：模型（HTTPChatModelClient、ResponsesModelClient、Anthropic／Gemini 的 ModelEventStream）、模型清單與帳號登入（URLSessionAccountHTTP）、語音轉文字（URLSessionSpeechTransport）、MCP（MCPHTTPTransport、MCPLegacySSE、MCPOAuth）都經 NetworkProxy：本機和區網位址（Play LocalHosts.bypassesProxy 同一套）直連，其他用 iOS 17 URLSessionConfiguration.proxyConfigurations（http＝HTTP CONNECT、socks5／socks5h＝SOCKSv5，帳密用 applyCredential）；https:// 代理不用、照舊直連。改設定後下一個請求就用新的，進行中的照舊跑完。內建瀏覽器（含網頁工作）和每個 woowtechbot 服務的網頁照 Play「整個 App 的 WebView」都設 WKWebsiteDataStore.proxyConfigurations（部署目標就是 iOS 17，不用 #available 分支），帶帳密的 SOCKS 不設、直連；woowtechbot 原生連線（BotNativeHTTP、推播、預覽）和 AI 回覆回報照 Play 不走代理。首頁「進階與其他」副標改成 Play 的「網路代理與 MCP 伺服器」。（NetworkProxy.swift、NetProxySettings.swift、MikaAlignedSettingsView.swift、BrowserWorkspace.swift、BotWorkspaceStore.swift 等）12/27 補錯誤（本機已改、未編譯）：照 Play NetProxy.classify／failure、HttpSupport、ListFailure.of、proxyReason，請求真的走了代理（NetworkProxy.failure(for:error:)，直連的不算）且錯在代理那一段時，分成「連不上網路代理」（CFNetwork 306／310／311、SOCKS 100–129 除 122、NSURLErrorDomain 的 cannotConnectToHost／cannotFindHost／dnsLookupFailed）和「代理拒絕帳號或密碼」（CFNetwork 307、SOCKS5 122、userAuthenticationRequired）；HTTP 407 不管有沒有走代理一律算後者（Play requireProxyAccepted）。新增 HTTPChatModelError.proxy、AccountModelList.Failure.proxy、ModelProbeFailure.proxy、ModelConnectionCheck.Failure.proxy、SpeechProviderError.proxy、MCPConversationError.modelProxyUnreachable／modelProxyAuthFailed；套用在聊天回覆（ChatModelFailure：只說代理那句，Play ModelErrorCopy.failure）、MCP 步驟裡的模型呼叫（只說代理那句，不加 MCP 的「已收到的工具結果保留」）、模型清單、「測試並儲存」與連線測試（「試著讓模型「…」…失敗：」接代理那句）、語音轉文字試轉、網站研究（代碼 proxy_unreachable／proxy_auth）。重試照 Play RetryPolicy：連不上代理會重試，帳密被拒不重試（ChatWebModelRetry）。新增 2 個 App 文字目錄字串 netProxyUnreachable、netProxyAuthFailed，文字照 Play 原文（含「設定 › 網路代理」）。 | play_only_doable→照 Play（本機已改、未編譯、未實測） | 否 | 已知差異：① 代理錯誤的辨識只看錯誤碼：Play 讀例外訊息（"authenticate with proxy"、"for CONNECT"、"SOCKS"），iOS 讀 NSURLErrorDomain／kCFErrorDomainCFNetwork 的碼和底下的錯誤（最多 6 層），iOS 17 proxyConfigurations 實際回哪個碼沒在真代理上實測；Play 把「連線逾時」算連不上代理，iOS 分不出是連線還是讀取逾時，照舊算逾時；② MCP 伺服器本身（工具清單、呼叫工具、MCP 登入）的連線失敗照 Play 不分代理（Play 的 MCP 也沒分），只有 MCP 步驟裡呼叫模型的失敗會說代理；帳號登入（ChatGPT、xAI 換令牌）同樣照 Play 不分；③ iOS 一般聊天本來就不自動重試（Play 的 RetryPolicy 用在模型呼叫上），「連不上代理會重試」目前只用在網頁工作，跟其他一時的故障一樣；④ 瀏覽器的直連規則：WebKit 只能排除網域，所以 iOS 只排除 localhost、local、lan、home.arpa、internal，Play 另外直連的 127/8、10/8、172.16/12、192.168/16、169.254/16、100.64/10、fc00::/7、fe80::/10 和不帶點的主機名，iOS 瀏覽器會走代理（App 自己的連線照 Play 直連）；⑤ Play 的 http:// 代理對明文 http 請求用一般 HTTP 代理，iOS 一律用 CONNECT（上架版照 C3 本來只允許本機明文 HTTP，本機又直連，實際影響小）；⑥ 瀏覽器遇到 HTTP 代理要帳密時，Play 自己回答（每頁最多 3 次），iOS 交給 WebKit 用設定裡的帳密，沒實測；改設定後已開的網頁從下一個請求起才換，沒實測；⑦ Play 讀設定前會把舊版只給容器用的 container-proxy.bin 搬過來，iOS 沒有舊資料不需要；⑧ Play「這台手機的 WebView 不支援」那句 iOS 17 用不到，沒有加；⑨ 說明裡「這台手機」照 iOS 其他文案改成「這台裝置」；⑩ Play 是置中對話框，iOS 用 sheet（「取消」「儲存」在上方工具列），鑰匙圈寫入失敗時 sheet 不關。測試：NetworkProxyFailureTests（classify 的兩類與不算代理的錯誤、只有走代理的請求才怪代理、模型清單 407／連不上／斷線／沒代理、試轉與連線測試的分類、錯誤不帶位址）、NetProxyErrorCopyTests（兩句的中英原文、聊天與 MCP 步驟只說代理那句、模型清單、測試呼叫與語音的原因）、ModelClientChecks 加 407、MCPConversationChecks 與 WebResearchRunnerTests 加兩種代理錯誤、ChatWebTaskChecks 加重試規則 2 條、ProviderSpeechChecks 加 407、ConfiguredProviderSpeechChecks 加試轉原因；NetworkProxyTests（Play ProxyAddressTest、LocalHostsTest、NetProxyTest 的位址與直連案例，連線副本、改設定、release、每請求設定）、NetProxySettingsTests（存讀、去空白、空的刪除、首次解鎖前讀不到再讀、命名空間與重裝清除、列的值與副標、瀏覽器模式、資料儲存跟著設定）、NetProxyUITests（預設未設定、寫錯不能存、存後不顯示帳密、取消不改、重開還在、兩種不用的說明、清空回未設定、首頁副標），等 runner 跑 |
| B8 | 進階 › MCP 伺服器（HTTP／SSE，沒有 stdio） | PlayTransportPolicy.kt:11 | MCPTypes.swift:57-60 | same | 否 | — |
| B9 | 開發者選項 | 正式版不顯示（record/DetailedTraces.kt:11） | 沒有 | same | 否 | — |
| B10 | 關於頁：沒有 GitHub 入口；有回饋、診斷、授權 | AboutScreen.kt:58-62 | MikaAboutView.swift:64-110 | same | 否 | 標題沒逐字對 |
| B11 | 語言：系統／繁中／英文；簡中和粵語顯示繁中 | build.gradle.kts resourceConfigurations；brand.properties ui.languages | AppLanguage.swift（docs/ANDROID_PARITY_WORKLIST.md:25） | same | 否 | — |

## 三、模型與語音

| # | 項目 | Play | iOS | 分類 | 等 Android | 怎麼處理 |
|---|---|---|---|---|---|---|
| C1 | 服務商預設（OpenRouter、Requesty、OpenCode Go、Anthropic、Gemini、OpenAI、xAI、Mistral、Groq、Ollama、LM Studio、自訂） | settings/ProviderPresets.kt | AssistantModels/ModelProviders.swift:707-720 | same | 否 | — |
| C2 | 帳號登入 | ChatGPT、xAI／Grok、OpenRouter（ui/AccountSignIn.kt:45-48） | 上架版只有 ChatGPT、OpenRouter；除錯版還有 xAI（ModelAccountViews.swift:89-95；三種的定義在 ModelAccountSignIn.swift:24-25） | differs | 否 | owner 11/24 決定上架版不開 xAI（App Review 5.2.2，commit 2538958b），維持 |
| C3 | 模型服務／MCP 走區網 HTTP | 禁止，只能 HTTPS 或 localhost（PlayTransportPolicy.kt:20-24） | 允許（LocalNetworkAddress.swift:22-29；Info-Release.plist:17-20,28-29） | ios_only→照 Play（本機已改、未編譯、未實測） | 否 | owner 12/27 透過 cluster1 轉達採用「(c)3 全照建議」。新開關 LANModelHTTP，正式版關（bd4261d96：套件內 ModelTransportPolicy 由 App 啟動時設定；只允許 127.0.0.1／localhost 的 HTTP，跟 Play 一樣；以前存的區網 HTTP 服務還打得開、可以刪，但送出會被擋；上架版的區網權限說明改成「區域網路上的 HTTPS 位址」）。12/27 修正輪：以前存的區網 HTTP 服務，抓模型清單也不送（ModelCatalog 的每一頁和 AccountModelList.fetch 都先檢查，API Key 不會走明文區網），畫面上顯示「這台裝置以外的服務請使用 https://…」；聊天送出被擋時也改顯示這句，不再是一般的「傳送失敗」。MCP：App 目標有定義 WOOWTECHBOT（12/01 合成單一 App），所以上架版也是用同一個 MCP 對話框，裡面有「允許 HTTP」勾選框；上架版的勾選框文字改成「允許這台裝置的 HTTP」，跟錯誤訊息一致，勾了可以存 127.0.0.1／localhost 的 HTTP（跟 Play「允許同一支手機的 HTTP」一樣）。以前存的區網 HTTP MCP 伺服器，載入位址時就會丟「這台裝置以外的伺服器請使用 HTTPS…」。還沒處理：Play 的 BotServiceRegistry 也禁止 woowtechbot 走區網 HTTP，iOS 這條沒動 |
| C4 | Token 用量 | UsageScreen.kt | TokenUsageView.swift | same | 否 | — |
| C5 | 語音輸入：系統辨識、關閉 | voice/SystemSpeech.kt；SpeechModelScreen.kt | VoiceSettingsView.swift | same | 否 | — |
| C6 | 語音輸入：服務商語音模型 | voice/ProviderSpeech.kt | 開關 providerSpeech 關（AppEditionFeatures.swift:8；Info-Release.plist:57-58） | play_only_doable | 否 | 隱私頁寫進去之後打開 |
| C7 | 中文朗讀（本機產生語音檔） | 沒查到 | VoiceSettingsView.swift:83-87；AudioSpeechCreationView.swift | ios_only→上架版關（本機已改、未編譯、未實測） | 否 | owner 12/27 透過 cluster1 轉達採用「(c)3 全照建議」。新開關 LocalAudio，上架版關：語音設定不顯示「中文朗讀」（21b86d25c） |

## 四、聊天

| # | 項目 | Play | iOS | 分類 | 等 Android | 怎麼處理 |
|---|---|---|---|---|---|---|
| D1 | 空對話的 6 個範例 | 「幫我寫一則友善的訊息回覆」這組（strings_woowtech.xml:18-23） | 家庭情境（App.strings:113-118） | differs（保留） | 否 | owner 12/27 透過 cluster1 轉達採用「(c)3 全照建議」：維持家庭情境，不改。理由：owner 11/24 為了回 App Review 4.3 改成家庭情境（commit 2538958b），改回 Play 那組可能削弱對 4.3 的回應 |
| D2 | 附件：相機、相簿、檔案 | ui/AttachSources.kt | ContentView.swift:1255-1256 | same | 否 | — |
| D3 | 附件面板「本機音訊混音」 | 沒有 | ContentView.swift:1201,1257-1266；ChatAudioMix.swift | ios_only→上架版關（本機已改、未編譯、未實測） | 否 | owner 12/27 透過 cluster1 轉達採用「(c)3 全照建議」。新開關 LocalAudio，上架版關：附件面板沒有「本機音訊混音」按鈕和混音卡片（21b86d25c）。面板外框仍固定 320pt 高，留白變多，要看實際畫面 |
| D4 | 訊息選單：複製、引用、選取文字、檢舉、分支／重新問 | ui/MessageMenu.kt | ChatMessageActions.swift:95-107 | same | 否 | — |
| D5 | 訊息選單「產生文件」 | MessageMenu.kt 沒有 | ChatMessageActions.swift:99-101；ContentView.swift:1412-1413 | ios_only→上架版關（本機已改、未編譯、未實測） | 否 | owner 12/27 透過 cluster1 轉達採用「(c)3 全照建議」。新開關 ReplyExport，上架版關：選單沒有「產生文件」，ContentView 處理這個動作時也會再檢查（21b86d25c） |
| D6 | 回覆進行中也能打字；排隊訊息可編輯、收回 | strings_chat.xml:149-150 | ChatSession.swift:721-734 | same | 否 | — |
| D7 | AI 建 PDF | create_document（DocumentToolDefinition.kt:16） | file_create pdf（DocumentCreation.swift:404-424） | same | 否 | — |
| D8 | AI 建 HTML、CSV（create_document） | 有（DocumentToolDefinition.kt:16；SandboxTools.kt:492-524；Document.kt；DocumentPdf.kt） | 上架版（OfficeFiles 關）的建檔工具改成 Play 的 create_document（CreateDocument.swift；ChatFileCreation.swift 的 makeDocument）；Bot 版（OfficeFiles 開）維持 file_create（markdown＋file_name，另有 Word／Excel／PowerPoint／ZIP／WAV） | play_only_doable→照 Play（本機已改、未編譯、未實測） | 否 | 上架版照 Play（d3608dc6e）：工具名 create_document，參數 format（html、pdf、csv，大小寫要對）＋document（title＋sections：heading／paragraph／bulletList／orderedList／table）＋tableIndex（只在 CSV 讀，0～199，接受數字字串）；另允許 reason。檢查順序與錯誤訊息照 Play 的 Args＋Document.parse（invalid_arguments，訊息「欄位: 原因」，例如「format: Expected html, pdf or csv」「document: Title must contain 1-200 characters」）；上限 250000 字元、200 段、每表 12 欄 1000 列、標題 1～200 字元。檔名照 Play 的 Document.fileName（用 title，控制／格式字元和 \\ / : * ? " < > \| 換成 _，去頭尾空白和點，最多 80 個 UTF-16 單位，空的用 document）；同名照 Play 加「 (2)」。HTML 照 Play 的 Document.html 逐字（純文字，** 照原樣，CSP 只有 default-src 'none' 等四項、沒有 lang）；CSV 照 Play 的 Document.csv（BOM、CRLF、每格加引號、去前導空白後 =+-@ 或開頭 tab／CR／LF 就加撇號、不改換行）；CSV 成功結果附 Play 原文 notice。PDF 用 App 的繪製器、新增「不畫任何標記」模式、上限照 Play 200 頁。給模型的提示換成 Play 的 create_document 說明逐字＋兩個範例＋tableIndex 說明。Bot 版的 file_create 回 create_document 指令會失敗、上架版收到 file_create 回 unsupported_tool，兩者不混用。已知差異：① 結果格式仍是 iOS 的（file_name、format、bytes、note 和檔案卡片，Play 是 path、bytesWritten、next 和 share_file），屬平台差異；② PDF 版面是 iOS 繪製器的（字級、頁首頁尾與 Play 的 DocumentPdf 不同），檔案超過 16 MB 回 file_too_large「Document exceeds 16 MB」（Play 20 MB）；③ PDF 遇到空白文字、沒有資料列的表格時 iOS 繪製器不收：空白文字補零寬空白、沒列的表格補一列空白格，C0 控制字元畫成空白；標題和第一段完全相同的 1 級標題時 iOS 只畫一次（HTML 照 Play 兩次都有）；PDF 走 iOS 繪製器的上限：一份最多 64 個表格、全部表格合計 50,000 格（含表頭），超過時回 invalid_arguments「document: The PDF could not be laid out…」，Play 在 200 個區塊、每表 12 欄 1000 列內都能畫（HTML、CSV 不受影響）；④ heading 的 level 給 2.0 這種小數形的整數 iOS 收、Play 拒；未知參數有多個時 iOS 報字母序第一個（Play 報 JSON 裡第一個）；⑤ 檔案卡片新增「HTML 網頁」「CSV 表格」兩個類型名稱（7db2761c6）。測試：PlayParityHostToolsTests 的建檔段改寫成 7 個（含 Bot 版 file_create 不變）、scripts/CheckDocumentCreation.swift 新增 createDocumentParsing（Play 訊息、檔名規則）與 4 個 create_document 樣本、validate_created_files.py 接受 Play 的 CSP 並檢查沒有 strong 等標記和用標題命名，都等 runner 跑 |
| D9 | AI 建 Word、Excel、PowerPoint、ZIP、WAV | 沒有 | DocumentCreation.swift:4,404-424 | ios_only→上架版關（本機已改、未編譯、未實測） | 否 | owner 12/27 透過 cluster1 轉達採用「(c)3 全照建議」。新開關 OfficeFiles，上架版關：給模型的提示只提 PDF；模型仍要別的格式時回 unsupported_format、不產檔（21b86d25c）。D8 之後上架版的提示改成 PDF、HTML、CSV（見 D8）；d3608dc6e 起上架版的工具是 create_document，模型要別的格式回 invalid_arguments「format: Expected html, pdf or csv」，送 file_create 回 unsupported_tool，都不產檔 |
| D10 | 執行過程（時間線）頁、來源頁 | RunTimelineScreen.kt；RunTimelineViewModel.kt；SourceScreen.kt；入口 ChatScreen.kt SiteChatDoneLine（查看執行過程）、SourceChip（來源）、SiteChatWorkBlock；MainActivity.kt Route.Run／Route.Source；上架版也顯示，沒有開關 | 12/27 照 Play 加（0b8582c43；RunTimeline.swift、RunTimelineViews.swift、ChatSession.swift、ContentView.swift、ChatWebTaskRunner.swift）：每一輪結束（答完、沒有完成、已停止）都在本機存一筆執行記錄，掛在那則回覆下面，只留最新 30 筆（Play RunStore keep=30），刪對話時一起刪；不送給模型或伺服器。回覆上方那行（用時・Token）後面多「查看執行過程」，點了開「執行過程」頁：目標、步數 已用／上限（有設上限時）、結局（辦成了／沒有完成／已取消）、用時、「更多詳情」展開模型呼叫次數和耗時說明；下面「共 N 步」逐步列出：第 N 步、工具與細節、完成／出錯了、耗時（約 總計・模型・操作・含重試，沒量到寫「耗時未記錄」）、標籤（你同意了／你沒同意／請你接手）。記錄已被擠掉時顯示「這次的記錄已過期」。答完而且網頁工作有來源時，回覆下面出現「來源 · 網站」膠囊，點了開「來源」頁：每筆「第 N 步 · 網站 · 標題」，下面是那一步讀到的文字。網頁工作進行中，卡片的「檢視過程」開同一頁，結局寫「進行中」、步驟隨進度增加。12/27 晚補差異（a3418dcc2；RunTimeline.swift、RunTimelineViews.swift、ChatSession.swift、ContentView.swift）：一般聊天和 MCP 步驟進行中，工作中那一行下面就有「查看執行過程」（Play SiteChatWorkBlock），點了開同一頁、結局「進行中」，步驟和模型呼叫次數隨進度即時更新，結束後同一頁換成存下的記錄；從回覆建立分支（從這裡分支、從這裡重新問）後，新對話的回覆打開它複製的那則回覆的執行記錄（Play 複製對話時連 runId 一起複製）；頁首加「運行小結」（共 用時 · 和模型來回 N 次 · Token，點「看時間花在哪」展開輸入 Token、輸出 Token、快取命中、沒報用量、步數）和「匯出用量記錄」（存成 mika-usage-<記錄編號>.jsonl，系統的儲存到檔案，成功時頁內寫「已儲存用量記錄」）；有運行小結時不再另列「用時」（Play 同樣）。資料來源：網頁工作的步驟（ChatWebStep 新增模型／操作／重試毫秒，每次模型回合記在它的第一步，等使用者的步驟不算操作時間）、MCP 工具和資源呼叫（從要模型下一步到結果回來）、ChatWebTaskResult 的來源和讀到的文字（evidence）。上架版、Bot 版都有 | play_only_doable→照 Play（本機已改、未編譯、未實測） | 否 | 已知差異：① Play 頁首還有「標準」、核查結果、RunTraceSection、用到的記憶，iOS 沒有這些資料，沒做。運行小結只有結束後才有（Play 進行中也有），沒有「第一次回報」、時間去向（模型思考／讀取螢幕／操作／其他、其中重試等待）、全部邏輯呼叫／HTTP 請求、讀取螢幕／操作次數：iOS 沒量每次模型回覆的耗時（一般聊天回覆本身沒量）、也不分讀和操作；步數是記錄裡的步數（Play 是主循環走到第幾輪）。匯出用量記錄：iOS 沒有每次模型回覆的事件，檔案只有 task_started（含模型）、model_calls（整輪的回覆數、沒報用量數、輸入／快取／輸出 Token）、task_ended 三行，沒有 model_reply、compressed；model_calls 的 calls 是驗證過的回覆數（Play 含失敗的呼叫）；說明文字因此改成「將這次的 Token 用量、快取命中和模型呼叫次數儲存為 JSONL。」（Play：「將每次模型回覆的 Token 用量、快取命中和上下文壓縮事件儲存為 JSONL。」）；進行中不顯示匯出（Play 顯示）；成功提示放在頁內（Play 用 Toast）；② Play 點有畫面的步驟看當時畫面、來源頁放截圖，iOS 不存畫面，來源頁只放讀到的文字（每步最多 2,000 字，Play 沒有截圖時也是放文字）；③ Play 一步可列多個動作（看了幾次、效果）、模型說的話、「有效」結果，iOS 每步只有工具與細節、完成／出錯了；④ 進行中的「查看執行過程」iOS 只在工作中那一行出現：回覆文字正在長出來時不顯示（Play 同樣），網頁工作進行中照舊由卡片的「檢視過程」開（卡片取代工作中那一行）；頁面跟著狀態即時更新，不是 Play 的每秒重讀；一般聊天第一個回覆還沒回來前，模型呼叫是 0 次；⑤ 開始網頁工作的那次聊天回覆沒有模型耗時（第 1 步只有操作時間）；⑥ iOS「來源」膠囊放在回覆泡泡下面，Play 放在回覆框裡面；iOS 網頁工作的回覆文字照舊附來源清單；⑦ 分支的回覆和原回覆共用一筆記錄（不複製，最新 30 筆只算一次）；刪掉原對話時記錄留給分支，用到它的對話都刪了才刪（Play 刪對話不刪記錄，只靠 30 筆淘汰）。測試：RunTimelineTests（結局、來源與摘錄、MCP 耗時、只留最新、用詞、進行中、運行小結與用量記錄、分支）、ChatStreamingChecks.runRecordsFollowTheTurn、ChatStreamingChecks.runRecordsWhileRunningAndInBranches、ChatWebTaskChecks.runner／handovers 的步驟耗時、ChatWebTaskUITests（來源頁、執行過程頁含運行小結與匯出、進行中）、ChatFollowUpUITests.testTraceOpensWhileAReplyRuns，等 runner 跑 |
| D11 | AI 安全規則、付款規則 | task/PlayAiSafetyPrompt.kt；PlayApprovalPolicy.kt | AssistantModels/AISafetyRules.swift:9；AssistantBrowser/ChatWebSpending.swift:3-7 | same | 否 | — |
| D12 | 檢舉 AI 回覆 | AiResponseReportDialog.kt | AIResponseReportSheet.swift | same | 否 | — |
| D13 | App 退到背景後任務繼續跑 | 前景服務 TaskService（main AndroidManifest.xml:117） | 只有短暫背景時間（ContentView.swift:614；ChatWebTaskSession.swift:269） | play_only_impossible | 否 | 記入本表 |

## 五、記憶、技能

| # | 項目 | Play | iOS | 分類 | 等 Android | 怎麼處理 |
|---|---|---|---|---|---|---|
| E1 | 記憶／技能／待確認、三個開關、網站登入、已存路線；技能匯入、分享、試用、還原 | MemoryScreen.kt；SkillsSection.kt | MemoryDataView.swift；SavedDataViews.swift | same（沒逐項比） | 否 | 畫面實測時逐項核對 |

## 六、內建瀏覽器

| # | 項目 | Play | iOS | 分類 | 等 Android | 怎麼處理 |
|---|---|---|---|---|---|---|
| F1 | 分頁、常用網站、最近瀏覽、桌面／行動版切換 | browser/UserBrowser.kt | BrowserView.swift；docs/MANUAL_BROWSER_SITE_MODES.md | same（沒逐項比） | 否 | — |
| F2 | 問這一頁 | BrowserScreen.kt:53,148 | 開關 askThisPage 關（BrowserView.swift:384-387；Info-Release.plist:51-52） | play_only_doable | 否 | 隱私頁寫進去之後打開 |
| F3 | 搜尋引擎選擇、自訂搜尋引擎 | 固定 Google（brand.properties:20；AddressInput.kt:15） | BrowserSearchSettingsView.swift；BrowserView.swift:550-555 | ios_only→上架版關（本機已改、未編譯、未實測） | 否 | owner 12/27 透過 cluster1 轉達採用「(c)3 全照建議」。新開關 SearchEngineChoice，上架版關：「更多」選單沒有搜尋引擎入口；搜尋、搜尋頁比對、網頁任務一律用 Google，以前存的選擇也當 Google（21b86d25c） |
| F4 | 網頁要用相機、麥克風 | 一律拒絕（cap/web/WebTab.kt:316-318） | 改之前正式版會問；12/27 起上架版一律拒絕（BrowserSession.swift:1431-1440 的 DenyPageMedia 判斷） | ios_only→照 Play（本機已改、未編譯、未實測） | 否 | owner 12/27 透過 cluster1 轉達採用「(c)3 全照建議」：DenyPageMedia 上架版改 true（Release、Debug 兩份 plist；ebd3bf4a3），取代 11/29「照舊會問」的決定。權限說明已改（本機、未建置）：NSCameraUsageDescription、NSMicrophoneUsageDescription（Release、Debug 兩份 plist 和 Sources/App/Resources 三份 InfoPlist.strings）把「或允許網站使用相機／麥克風時」改成只講「你所選 woowtechbot 服務的網站經你同意使用時」（BotWebSession.swift:783 起：服務頁要相機或麥克風都會先在 App 裡問，同意後再問系統），AppLanguageIntegrationTests 釘的麥克風文字一起改；Bot 版自己的 BotResources 和 Info-WoowtechBot.plist 沒動 |
| F5 | 網頁要用位置 | 一律拒絕（WebTab.kt:320-322；瀏覽器 UserBrowser 和網頁工作都用 WebTab） | 12/27 照 Play 擋：瀏覽器（BrowserSession）和聊天的網頁工作分頁（ChatWebTaskTab）的設定都加一段網頁腳本，換掉每個框架的 navigator.geolocation 三個方法，一律立刻回 PERMISSION_DENIED（code 1），不會走到系統權限提示（7fd47eac4；WebGeolocationScripts.swift） | ios_only→照 Play（本機已改、未編譯、未實測） | 否 | 已知差異：iOS 27 以前 WebKit 沒有位置權限的委派，只能用網頁腳本擋；網頁若從新開的空白子框架（about:blank）拿原生的 geolocation，可能繞過腳本走到 WebKit 自己的詢問和系統提示，沒實測。測試：BotWebGeolocationTests.testBrowserAndWebTaskPagesCarryTheDenialOnce（兩種分頁都裝一次、彈出視窗共用時不重複）、testDeniedPageGetsPermissionDeniedWithoutAPrompt（getCurrentPosition／watchPosition 都回 1），等 runner 跑 |
| F6 | 下載 | 存到系統「下載」（cap/web/WebDownloads.kt） | App 內下載清單（BrowserDownloadViews.swift） | differs | 否 | 平台不同，維持 |

## 七、網站工作區（連線模式）

| # | 項目 | Play | iOS | 分類 | 等 Android | 怎麼處理 |
|---|---|---|---|---|---|---|
| G1 | 新增服務：掃 QR、網址加配對碼、電子信箱登入 | playbot/…/BotWebEntryActivity.kt:99-113 | BotWorkspaceSheets.swift:223-252；BotWebConnectView.swift | differs（用詞、排列） | 是 | Android PR #116 還是草稿，等定案 |
| G2 | 選檔上傳 | 系統選擇器，最多 16 個（arch-facts-20261225.md:18） | 系統選擇器；上限沒查到 | same | 否 | 實測時核對 |
| G3 | 下載 | 存到「下載」 | App 的下載資料夾，管理面板多「下載項目」（BotWorkspaceSheets.swift:255-330） | differs | 否 | 平台不同，維持 |
| G4 | 網站用相機、麥克風（先問網站、再問系統） | BotWebMediaPermissions.kt | BotWebMediaGate.swift | same | 否 | — |
| G5 | 網站用位置 | 先問網站、再問系統，只給粗略位置（woowtech AndroidManifest.xml:9；BotWebGeolocationPermissions.kt；BotWebGeolocationAndroid.kt；bot_web_location.xml） | 12/27 照 Play 做（7fd47eac4；WebGeolocationScripts.swift、BotWebGeolocation.swift、BotWebSession.swift、Info-Release.plist、Info-Debug.plist）：woowtechbot 服務頁的網頁腳本把 navigator.geolocation 交給 App。只有這個服務自己的 HTTPS 來源、畫面上看得到、選中、目前這一頁的請求才會先跳 App 的詢問「網站要求使用位置」「允許 %@ 在此頁面開啟時使用您的大略位置？」「不允許／允許」（en：Website location request／Allow %@ to use your approximate location while this page is open?／Deny／Allow，照 Play）；按了允許才問系統（使用 App 期間），系統也允許才給位置。位置用 CoreLocation 的 kCLLocationAccuracyReduced 取一次（標頭寫明：拿到的和使用者沒開「精確位置」時一樣，約 5 公里），所以使用者在設定打開精確位置也只給粗略位置；上架版兩份 plist 另加 NSLocationDefaultAccuracyReduced＝true。照 Play：同一頁已回答過就不再問（允許的話只重讀系統權限、不再跳系統提示）、一次只處理一個請求、最多 60 秒、換頁／離開畫面／到背景／網頁程序當掉／關掉服務都取消並回拒絕；拒絕、逾時回 PERMISSION_DENIED（1），拿不到位置回 POSITION_UNAVAILABLE（2）。其他來源的框架、未選中的服務一律拒絕、不跳詢問 | differs→照 Play（本機已改、未編譯、未實測） | 否 | **鍵名查核**：NSLocationDefaultAccuracyReduced 這台離線、沒能上網對 Apple 文件；SDK 標頭沒寫 Info.plist 鍵名，但 CoreLocation.tbd 有 `_kCLCommonLocationDefaultAccuracyReducedKey`，對得上（iOS 14 起）。**影響範圍**：全 App 只有 woowtechbot 網頁用位置（Sources 裡沒有其他 CoreLocation 程式），這個鍵只讓系統提示預設給粗略位置，不影響其他功能；真正保證粗略的是 kCLLocationAccuracyReduced（網頁路徑）。Info-WoowtechBot.plist 沒加（沒有建置在用，見第十節）。已知差異：① iOS 27 以前 WebKit 沒有位置權限委派，改用網頁腳本＋App 自己取位置；網頁若從新開的 about:blank 子框架拿原生 geolocation 可能繞過，會走到 WebKit 自己的詢問和系統提示（拿到的仍是系統權限下的位置），沒實測；② watchPosition 只給一次位置，不持續更新（Play WebView 會持續給）；③ Play 拿到精確位置權限（ACCESS_FINE_LOCATION）時直接拒絕，iOS 改成照樣給，但用降低精度取，結果一樣是粗略；④ Play 在詢問階段 Activity 暫停就取消，iOS 在詢問階段場景短暫變 inactive（例如拉下控制中心）不取消，到背景才取消；⑤ Play 在允許位置後開檔案選擇器會先提醒（Android 選檔會毀掉頁面），iOS 不會毀頁面，沒做。測試：BotWebGeolocationTests（新檔：不允許不問系統、允許才問系統並給粗略位置、系統拒絕、拿不到位置回 2、同頁不再問／新頁重問、離開與換頁取消、未選中直接拒絕、關掉後不再回答、App 套件有 NSLocationDefaultAccuracyReduced）、BotMobileCapabilityUITests 三支位置測試改寫（App 內詢問按不允許不會跳系統提示；允許後系統拒絕回 1；允許後系統允許拿到 accuracy ≥ 1000 公尺的位置、不是 simctl 設的精確點），ios-mobile-capability-audit.yml 的 bot-core 測試數 12→13，等 runner 跑。**12/27 第四輪（隱私清單）**：權限說明 NSLocationWhenInUseUsageDescription 原本寫「只在你允許目前網站使用位置時提供位置」（任何網站），改成照 Play 口吻只講所選 woowtechbot 服務的網站、App 裡同意、大略位置、不給精確位置（Release、Debug 兩份 plist 和 Sources/App/Resources 三份 InfoPlist.strings；AppLanguageIntegrationTests 釘中英文、scripts/test_voice_input.py 檢查 plist 和 zh-Hant 一致且不再出現「目前網站」）；Info-WoowtechBot.plist、BotResources 沒動。App Privacy 照 S1 不申報位置（判斷依據見 store-materials-draft.md 2.1a），PrivacyInfo.xcprivacy 只加註解 |
| G6 | 分享出去 | 轉成系統分享（BotWebShareBridge.kt） | 系統分享面板；分享檔案改走下載 | differs | 否 | 實機驗收 |
| G7 | 剪貼簿 | Android 清單沒列為已接上 | 有 | differs | 是 | 等 Android 無障礙測試結果 |
| G8 | 全螢幕影片、深淺色注入、掃 QR 配對 | BotWebFullscreen.kt；BotWorkspaceAppearance.kt；BotPairingQr.kt | 有（docs/MOBILE-CAPABILITY-AUDIT-1202.md） | same | 否 | — |
| G9 | 連不上時：一行錯誤加「重試」 | BotServiceActivity.kt:284-288 | BotWebSession.swift:1051 | same（兩邊都要改成 App 自己的錯誤頁） | 是 | 以 Android 版為準 |
| G10 | 「在瀏覽器開啟服務網站」和登入提示 | BotServiceActivity.kt:290-297（只在 PLAY_EDITION） | BotWebSession.swift 的 browserOptionRows、noteTransitionShown、openServiceInBrowser；新開關 WoowFeatureServiceBrowserOption（上架版 true、Bot 版 false） | play_only_doable→照 Play（本機已改、未編譯、未實測） | 是 | 照 Play：轉場輪詢看到登入表單（workspace-list.js 回 form）時，頂部狀態區顯示「若網站需要其他登入服務，可在瀏覽器開啟服務網站重新開始登入。」＋「在瀏覽器開啟服務網站」按鈕，下面再一行「若網站要求登入或配對，請在網站完成後使用工作區。」；出現「此連結不屬於設定的服務，或格式無效。」時也顯示說明＋按鈕（沒有登入那行）；換頁（commit）就清掉。服務網址要是 https、有主機、沒有帳密、不超過 2,048 字（Play 的 safeExternal）。按下去先問「在外部瀏覽器開啟連結？」，內文是主機（含埠）和「瀏覽器與此 App 的網站使用不同的登入狀態。在瀏覽器登入不會自動登入此處。」，按「開啟」才用系統瀏覽器（openURL＝UIApplication.open）開服務網址。文字照 Play 原文，新增 4 個 App 文字目錄字串。12/27 補（本機已改、未編譯）：系統瀏覽器開不起來時照 Play（status＝bot_services_load_failed）顯示「無法載入服務，請檢查網址與網路後重試。」＋「重試」（和網頁載入失敗同一列，重試重新載入服務頁），不再顯示「此連結不屬於…」；「在瀏覽器開啟服務網站」和點網頁裡的外部連結兩條路都一樣（Play 兩邊共用同一個對話框，兩個版本都這樣）；Play 只有一行狀態，所以這行和「此連結不屬於…」互相取代，重試或重新開啟服務時清掉（Play 也只在重試、切換服務時清）。點網頁裡的外部連結的確認框，上架版（WoowFeatureServiceBrowserOption 開）照 Play 上架版顯示主機加埠（網址有寫埠才加，BotWebSession.externalHost）和「瀏覽器與此 App 的網站使用不同的登入狀態。在瀏覽器登入不會自動登入此處。」，Bot 版照 Play 其他版本只顯示主機。沒有新字串（沿用既有的 botWebExternalSessionNotice 和失敗列文字）。已知差異：① Play 的通知區有最高半個畫面、可捲動，iOS 的頂部狀態區沒有限高；② IPv6 位址 Java URI.host 帶方括號，iOS URL.host 不帶，確認框裡的 IPv6 主機沒有方括號；③ iOS 的「重試」在頁面沒失敗時是重新載入目前頁面（網頁載入失敗時才從記下的網址重開），Play 的 retry 細節沒逐行比。測試：BotServiceBrowserOptionTests（網址條件、顯示條件、開啟與失敗改成驗「無法載入服務」那行並互相取代、主機加埠）、BotWebExternalLifecycleTests 兩支改驗同一行，AppEditionIdentityIntegrationTests 釘 10 個鍵；沒有 UI 測試（需要有登入表單的測試網站），等 runner 跑 |
| G11 | 「外部連結暫停／重新載入網頁」提示列 | 沒有 | BotWebSession.swift:1078-1092 | differs（保留） | 否 | owner 12/27 透過 cluster1 轉達採用「(c)3 全照建議」：保留，算第 4 題的例外（防丟草稿的保護），程式不改 |
| G12 | 服務管理：掃 QR、重新載入、分享網址、中斷、登出、移除 | BotServiceActivity.kt:380-470 | BotWorkspaceSheets.swift:255-330 | same | 否 | — |
| G13 | 原生連線 | 正式版只留「復原專用」（woowtech/…/BotNativeActivity.kt:79,107） | 只在除錯版模擬器（BotWorkspaceSheets.swift:120-141） | differs | 否 | iOS 沒上架過原生配對，不需要復原入口 |
| G14 | 從別的 App 分享進來 | 沒有（manifest 沒有 ACTION_SEND） | 沒有（只有通知擴充元件，project.yml:172-186） | same（兩邊都還沒做） | 是 | iOS 先建骨架，見 signing-and-share-extension.md |
| G15 | woowtechbot 使用手機 | 不行 | 不行 | same | 否 | 維持 |

## 八、通知

| # | 項目 | Play | iOS | 分類 | 等 Android | 怎麼處理 |
|---|---|---|---|---|---|---|
| H1 | 任務通知（本機） | NotificationsScreen（SettingsScreen.kt:202） | TaskNotificationSettingsView.swift | same | 否 | — |
| H2 | woowtechbot 遠端推播 | woowtech/…/push/*；playbot/…/BotFirebaseMessagingService.kt | 程式在，開關關（BotPushController.swift:144,352），Firebase 沒設定（project.yml:22-23）；BotNotificationService 已有 | play_only_doable | 否 | owner 建 APNs 金鑰，網站線做伺服器端 |
| H3 | 推播設定頁 | BotPushSettingsActivity.kt | BotNotificationsSheet，被開關關住（BotWebSession.swift:1158；BotWorkspacePresentation.swift:8） | play_only_doable | 否 | 跟 H2 一起開 |

## 九、系統層

| # | 項目 | Play | iOS | 分類 | 等 Android | 怎麼處理 |
|---|---|---|---|---|---|---|
| I1 | 建好的檔案放哪 | 「下載／渥屋助理」 | 「檔案」App 看得到 App 文件夾（Info-Release.plist:15-16,36-37） | differs | 否 | 平台不同，維持 |
| I2 | 沒有無障礙、沙盒、OCR | Android 線事實檔 arch-facts-20261225.md:31（本機交接資料，不在 repo） | 本來就沒有 | same | 否 | — |

## 十、開關表（12/27 更新）

開關機制：`ios/Sources/App/AppEditionFeatures.swift` 讀 Info.plist 的 `WoowFeature*`。`flag()` 在鍵不存在時回傳 **true**，所以每個開關都寫進 Info-Release、Info-Debug、Info-WoowtechBot 三份 plist，不然會預設打開。慣例：Debug 跟 Release 一樣（上架版的值）；WoowtechBot（非上架版）維持原本的行為（開）。

**注意：Info-WoowtechBot.plist 目前沒有任何建置在用。** 12/01 合成單一 App 之後，project.yml 的 App 目標只用 Info-Release／Info-Debug，project-woowtechbot.yml 只是 include project.yml；`git grep Info-WoowtechBot` 只在文件裡出現。所以「Bot 版維持開」只是把那份 plist 寫齊，沒有任何建置或測試驗證過；`AppEditionIdentityIntegrationTests` 裡 `io.woowtech.assistant.bot` 那個分支也走不到。這是 12/27 以前就有的狀況，不是這次造成的。

決定：owner 12/27 透過 cluster1 轉達採用「(c)3 全照建議」。下表「上架版」一欄是本機分支 plist 裡的值（`plutil -p` 讀出），**還沒編譯、沒在打包好的 App 裡驗證**。

原有的開關：

| 開關 | 上架版（Release／Debug） | Bot 版 | 對應的列 | 狀態 |
|---|---|---|---|---|
| WoowFeatureProviderSpeech | false | true | C6（Play 有） | 沒動；隱私頁寫進去之後改 true |
| WoowFeatureAskThisPage | false | true | F2（Play 有） | 沒動；隱私頁寫進去之後改 true |
| WoowFeatureBotPush | false | true | A2、H2、H3（Play 有） | 沒動；APNs 和伺服器好了之後改 true |
| WoowFeatureDenyPageMedia | **true**（原本 false） | true | F4 | 照 Play 改（ebd3bf4a3）。相機／麥克風權限說明已跟著改（本機、未建置），見 F4 |

新開關（上架版 false、Bot 版 true；每個都有一個 `-UITest…` 參數，只在 Debug 加 `-UITestMode` 時能打開，給 UI 測試用）：

| 新開關 | 對應的列 | commit | 上架版關掉後 |
|---|---|---|---|
| WoowFeatureOfficeFiles | D9 | ebd3bf4a3、21b86d25c | file_create 只做 PDF；D8 之後是 PDF、HTML、CSV（7db2761c6）；d3608dc6e 起建檔工具改成 Play 的 create_document（開著時 Bot 版仍是 file_create） |
| WoowFeatureReplyExport | D5 | 同上 | 訊息選單沒有「產生文件」 |
| WoowFeatureLocalAudio | C7、D3 | 同上 | 沒有「中文朗讀」、「本機音訊混音」 |
| WoowFeatureSearchEngineChoice | F3 | 同上 | 一律 Google |
| WoowFeatureLANModelHTTP | C3 | ebd3bf4a3、bd4261d96 | 模型／MCP 的 HTTP 只能連 127.0.0.1、localhost |
| WoowFeatureShareIn | G14 | — | **這次不做**（分享擴充還在骨架階段） |

G10 另加一個方向相反的開關（Play 只有上架版有的功能）：

| 開關 | 上架版（Release／Debug） | Bot 版 | 對應的列 | 說明 |
|---|---|---|---|---|
| WoowFeatureServiceBrowserOption | true | false | G10 | woowtechbot 服務頁的「在瀏覽器開啟服務網站」和登入提示。上面說過 Info-WoowtechBot.plist 沒有建置在用，所以實際上目前所有建置都是開 |

B4e「允許助手改自己的設定」不是版本開關，是使用者在「設定 › 任務執行」裡的開關，兩個版本都有、預設都關（b38f56a82、a50b48969）。

`Tests/AssistantBrowserIntegrationTests/AppEditionIdentityIntegrationTests.swift` 現在釘 10 個鍵：上架版 `[false, false, false, true, false, false, false, false, false, true]`，Bot 版前 9 個 true、最後的 ServiceBrowserOption false；另外檢查 App 啟動後 `ModelTransportPolicy.allowsLocalNetworkHTTP` 跟 `AppEditionFeatures.lanModelHTTP` 一樣。要在打包好的 App 裡跑才驗得到。

F5（一般瀏覽器網頁要位置）12/27 照 Play 一律拒絕（7fd47eac4），兩個版本都一樣，沒有加開關；G5 也不分版本。

## 十一、還沒查、還沒做或要等 runner 的

- 只讀原始碼，沒有畫面實測。「same（沒逐項比）」的列要在模擬器上逐頁核對。
- B4d：12/27 查過，Play 上架版預設不顯示（只在開發者選項的實驗開關打開時才出現，release 沒有開發者選項），改成 same，不做。
- G5 降低位置精度的 Info.plist 鍵名 NSLocationDefaultAccuracyReduced：離線只對到 CoreLocation.tbd 的 `_kCLCommonLocationDefaultAccuracyReducedKey`，沒上網對 Apple 文件；實際的粗略位置由 kCLLocationAccuracyReduced 保證（見 G5 列）。
- Android 線事實檔 arch-facts-20261225.md（本機交接資料，不在 repo；已讀）。
- B4e、F4、D1、G11 已由 owner 12/27 定（透過 cluster1 轉達，(c)3 全照建議），不再待決。
- 12/27 的程式改動都**沒有型別檢查、編譯、單元測試、UI 測試、模擬器實測**，全部要等推到 GitHub 後由 runner 跑。這台只做了 `xcrun swiftc -parse`、`plutil -lint` 和幾支單獨的 Python 檢查。各 commit 訊息裡列了做過的檢查。
- B4b、B4c（52b017f4c）要等 runner：SelfConfigurationTests 新增兩項、MCPConversationChecks.budgetsAndRepeatedCalls 多 6 條、MCPConversationChecks.errorsAndBounds 的上限檢查改成 501、新檔 TaskRunSettingsTests、SelfConfigurationUITests.testKeepScreenOnAndStepLimitFollowPlay；驗收補的 ChatWebTaskChecks.runner 網頁工作步數上限 4 條、PlayParityHostToolsTests 改掉區域常數蓋住 store() 的寫法；scripts/SelfConfigurationChecks.sh 會用 swiftc 編譯，照規則沒跑。螢幕真的不會自動鎖定要在實機上看（模擬器沒有自動鎖定）。
- B4e 的範圍問題（runner 測試時順便看）：一般聊天只有在 skillIndex 不是 nil 時才提供設定工具。查過：send() 一律傳 `.some(chatSkillCatalog().index())`，只有記憶流程失敗後「請直接回答」那一次（answerWithoutCommands，holdsCommand）傳 nil，那次 file_create 也不提供、本來就不給任何指令，所以不算缺口。
- 要等 runner 才知道的重點：ChatFileCreation 的 PDF 專用路徑（12/27 修正輪新增 App 內嵌測試 PlayParityHostToolsTests）、ChatStreamingChecks.settingsToolsFollowTheSwitch（一般聊天開關關／開兩種情況的設定工具路由）、ModelTransportPolicyTests.testTheModelListFollowsTheSwitch、BrowserWorkspace 的搜尋設定、ModelTransportPolicy 的全域開關與兩支新單元測試檔（ModelTransportPolicyTests、MCPTransportPolicyTests）、MCPSettingsChecks 的兩種模式、SelfConfigurationTests 與 SelfConfigurationUITests、ChatSession 裡設定工具的路由、App 內嵌的 BrowserSearchIntegrationTests（斷言數會多 1 條）。
- Debug 版的新開關預設是關，UI 測試靠 `-UITest…` 參數打開；有加參數的是 DocumentExportUITests、BrowserSearchUITests、AppLanguagePhase2UITests。漏加的 UI 測試會在 CI 失敗。
- D8 參數格式（d3608dc6e）要等 runner：PlayParityHostToolsTests 建檔段 7 個（create_document 的 Play 訊息、HTML 逐字比對、CSV、PDF 空白格與沒列的表格、提示、Bot 版 file_create）；check_document_creation.py 的 createDocumentParsing 與 4 個新樣本（validate_created_files.py 用 html.parser／csv／pypdf 開）；PDF 的零寬空白補字有沒有讓 iOS 繪製器正常出圖要看這兩支的結果。
- 這幾支會在本機呼叫 swiftc 編譯的 Python 檢查沒跑，照規則留給 runner：test_chat_branch_title.py、check_document_creation.py、check_browser_search_app.py、check_profile_chat_app.py。
- D10（0b8582c43）要等 runner：新檔 RunTimelineTests、ChatStreamingChecks.runRecordsFollowTheTurn（6 條）、ChatWebTaskChecks.runner 步驟耗時 5 條與 handovers 1 條、ChatWebTaskUITests 兩支加了來源頁／執行過程頁的檢查。ChatSession 現在用到 RunTimeline.swift，已加進 check_task_notifications.py 的 APPS 和 check_profile_chat_app.py 的 APP_SOURCES（沒跑）。
- D10 補差異（a3418dcc2）也要等 runner：RunTimelineTests 加 3 支（進行中、運行小結與用量記錄、分支）、ChatStreamingChecks.runRecordsWhileRunningAndInBranches（6 條）、ChatFollowUpUITests.testTraceOpensWhileAReplyRuns；ChatWebTaskUITests 的結束後檢查改成看運行小結（不再有「用時」列）、匯出列、展開細目。RunTimelineViews 現在 import AssistantModels（TokenAmount）。
- 12/27 修正輪補：ChatSession 現在用到 ChatSelfConfigurationTools，所以 Mac 上的 App 檢查（check_task_notifications.py 的 APPS、check_profile_chat_app.py 的 APP_SOURCES，連帶 check_chat_streaming_app.py、check_conversation_archive_app.py 等）都要把它加進檔案清單，已加；這些不在 CI 裡，沒跑。
- 12/27 第四輪（隱私清單與上架資料，本機、未建置）：① 位置權限說明改成只講 woowtechbot 網站和大略位置（見 G5 列）；② 三個 framework 本來就用到 required-reason API 卻沒有自己的隱私清單，補上 Sources/AssistantBrowser（FileTimestamp C617.1；SystemBootTime 35F9.1，D10 每步耗時用 DispatchTime 的 uptime）、Sources/AssistantDocuments（FileTimestamp C617.1、3B52.1；DiskSpace E174.1）、Sources/AssistantPersistence（FileTimestamp C617.1；SystemBootTime 35F9.1）的 PrivacyInfo.xcprivacy，release_ios.py 的打包檢查一起驗這三份，test_release_ios.py 新增原始碼掃描（每個模組用到的類別都要宣告）；新功能（CoreLocation、網路代理 ProxyConfiguration、螢幕常亮、create_document）本身沒有用到新的 required-reason 類別，App 的 UserDefaults／SystemBootTime／FileTimestamp／DiskSpace 原本就有宣告；③ store-materials-draft.md 的審查備註、App Privacy（2.1a）、隱私頁待改清單（3.3）補粗略位置、網路代理、建檔 CSV。xcodegen 會把資料夾裡的 .xcprivacy 當資源打包（跟 AssistantModels 一樣），實際有沒有進 framework 要等 runner 的打包檢查。
- 已改（本機、未建置、未實測）：相機和麥克風的權限說明（F4）。查過程式：上架版一般瀏覽器（BrowserSession）和聊天裡的網頁工作分頁（ChatWebTaskTab）一律拒絕；woowtechbot 服務頁（BotWebSession）相機、麥克風都可以用，但要先在 App 裡經使用者同意、再過系統權限。所以說明改成只講「你所選 woowtechbot 服務的網站」。還沒做：隱私頁對應段落（見 store-materials-draft.md 第 3.3 節；隱私頁源碼在另一條本機分支 relay/ios-privacy-on-play-20261207）。

## 十二、這次分支對開關做了什麼

12/25～12/27 上午：什麼都沒改（當時 F4 和舊決定衝突、新開關要改程式，照任務規則只記錄）。

12/27 下午，依 owner 12/27 透過 cluster1 轉達採用的「(c)3 全照建議」，在本機分支 `ios/play-parity-groundwork-20261227` 做了 5 個 commit，之後依驗證意見再加 1 個修正 commit（都沒推送）：

| commit | 內容 |
|---|---|
| ebd3bf4a3 | 加 5 個新開關、三份 plist 都寫；DenyPageMedia 上架版改 true；identity 測試改釘新值 |
| 21b86d25c | OfficeFiles、ReplyExport、LocalAudio、SearchEngineChoice 在 App 端的關閉點，和相關測試 |
| bd4261d96 | LANModelHTTP 接上模型和 MCP（ModelTransportPolicy），錯誤文案、區網權限說明、測試 |
| b38f56a82 | B4e：settings_list、settings_set 和使用者開關（預設關） |
| a50b48969 | B4e：聊天提供設定工具、「設定 › 任務執行」頁、UI 測試、ANDROID_PARITY_WORKLIST |
| 7fffbc49f（修正輪） | 驗證意見：AssistantModels 全域變數加 nonisolated(unsafe)；模型清單也照 C3 擋；C3 錯誤文案與 MCP 勾選框文字；PDF 專用路徑和設定工具路由的測試；settings_set 說明改回 Play 的意思；Mac 檢查的檔案清單；本文件與 ANDROID_PARITY_WORKLIST 的寫法 |
| 52b017f4c（B4b、B4c） | 螢幕保持常亮（TaskScreenAwake）、每個任務的步數上限（MCP 步驟與技能工具步驟的上限）、settings_list／settings_set 加 keep_screen_on、首頁副標、測試 |
| 驗收修正（B4c、D8） | 網頁工作也受每個任務的步數上限（ChatWebTaskRunner.Settings.stepLimit，停下時顯示「已達到 N 步上限，任務沒有完成。」）、在網頁上問的問題開始時也讀上限、PlayParityHostToolsTests 區域常數改名 |
| b261a5bb5（B7） | 「設定 › 進階與其他 › 網路代理」列與 sheet、鑰匙圈存放、模型／帳號登入／語音／MCP 的 URLSession 走代理（NetworkProxy）、瀏覽器與 woowtechbot 網頁的 WKWebsiteDataStore 代理、首頁副標、單元與 UI 測試 |
| d3608dc6e（D8 參數格式）、963d11e18（文件） | 上架版建檔工具改成 Play 的 create_document（document.sections、用 title 當檔名、HTML／CSV 照 Play 逐字、PDF 不畫標記、200 頁）；Bot 版 file_create 不變；路由認兩個名字；PlayParityHostToolsTests、CheckDocumentCreation、validate_created_files.py |
| 0b8582c43（D10） | 執行過程頁、來源頁：本機執行記錄（最新 30 筆）、「查看執行過程」連結、「來源」膠囊、網頁工作每步耗時、檢視過程改用同一頁、測試 |
| df89f468a（B4a） | 「設定 › 任務執行 › 自主模式」（預設關，付款仍會先問）、網頁工作接上 ChatWebApproval、字串、單元與 UI 測試 |
| 3e7a3ec7c（B4e 技能） | 內建技能加回 configure-mika（原文與 Play e1606772 相同、iOS 說明只涵蓋外觀與螢幕常亮）、技能索引、測試 |
| c990a9d99（B4d） | 文件：B4d 改成 same（Play 上架版不顯示同時任務數） |
| 59a6dca8b（B5） | 「我的資料 › 記憶與資料」副標改成 Play 的「記憶、技能與網站登入」、測試 |
| ec71190e8（B6） | 隱私權政策搬到「設定 › 我的資料」、關於頁拿掉、UI 測試 |
| 7fd47eac4（G5、F5）、f6e0b8fa5（文件） | woowtechbot 網頁要位置先在 App 裡問、再問系統、只給粗略位置（kCLLocationAccuracyReduced＋上架版 plist 的 NSLocationDefaultAccuracyReduced）；瀏覽器和網頁工作一律拒絕；整合與 UI 測試、audit 測試數 |
| 368361025（B7 錯誤）、510f7159e（G10） | 走代理失敗分「連不上網路代理」「代理拒絕帳號或密碼（407）」（模型、模型清單、測試呼叫、語音試轉、MCP 步驟的模型呼叫、網站研究）、連不上代理才重試；woowtechbot 系統瀏覽器開不起來改顯示「無法載入服務…」、網頁外部連結確認框（上架版）加埠和登入狀態說明；字串 2 個、單元測試 |
| a3418dcc2（D10 補差異） | 進行中的「查看執行過程」、分支的回覆打開原記錄、運行小結、匯出用量記錄、字串、單元與 UI 測試 |
| 整合驗收修正（B7、D8） | 12/27 晚把四條暫存分支挑進本分支（上面 59a6dca8b～963d11e18 都是挑進來後的 hash）後的驗收：scripts/LiveMCPLearningAppSmoke.swift、LiveModelSmoke.swift 對 HTTPChatModelError 的窮舉 switch 補 `.proxy`（LiveModelSmoke 原本也漏 `.truncatedResponse`，一併補）；D8 已知差異補 PDF 表格上限；B7 已知差異重新編號 |
| 隱私清單與上架資料（本分支下一個 commit） | 位置權限說明照 Play（G5）；AssistantBrowser／AssistantDocuments／AssistantPersistence 補隱私清單、發行檢查與原始碼掃描測試；App 隱私清單註明位置、代理、建檔為何不申報；store-materials-draft.md 審查備註、App Privacy 2.1a、隱私頁 3.3 |

D1（空對話範例）和 G11（提示列）照決定不改程式。ShareIn 這次不做。

**這些都是本機實作、沒編譯、沒實測。** 要等推送分支（owner 12/27 (c)1，同樣經 cluster1 轉達）並在 GitHub runner 跑 ios-app.yml（(c)2）之後，才能把對應的列寫成「已一致」。

附帶：`Localization/Coverage.json` 記了 Sources/App 每個檔的雜湊，在 ae94b6dc 就已經回「ledger is stale」，CI 沒有呼叫這支腳本，所以不是閘門；這次也沒重產。
