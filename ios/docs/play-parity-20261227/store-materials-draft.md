# 渥屋助理 iOS 下一版（對齊 Play）上架資料草稿與缺口清單（12/27）

全程只讀產生。沒有推送、沒有建置、沒有碰裝置或帳號。
畫面上的按鈕名稱都要等新版畫面定稿（N08）後，在模擬器上重新核對。
這份是公開 repo 裡的草稿：**不放金鑰、配對碼、帳號、email**；要填的地方一律用 `[[...]]`。

## 0. 前提（owner 12/25 決定）
- iOS 跟 Play 一模一樣，只差平台；308 不送審（decisions-20261225.md「iOS 平台題」第 1 題）。
- iOS 有、Play 沒有的先關掉；Play 有、iOS 做不到的不做，記進平台差異表（第 4、5 題）。
- iOS 推播要做（第 3 題）。分享擴充先建骨架（第 7 題）。版號兩邊各自，在約定文件維護對照表（第 8 題）。
- App Privacy 照 S1：渥屋不替一般使用者代管 woowtechbot（交接報告 frag/60-bot.html:66；12/06 的上架事實整理檔:111-114。兩份都是本機交接資料，不在 repo）。

## 1. 審查備註草稿

規則：
- 上限 4,000 字元。291 的備註是 3,983 字元（11/23 的本機交接紀錄，不在 repo）。
- 附件只能一張（第二張會回 409）。291 用的是標好 **1～5 步**的 Custom 設定圖（同一份紀錄）。新備註的 A 段只有 1～3 步，要另做一張標好 1～3 步的圖（**待辦**，還不存在）。
- 291 被退 2.1(a) 的原因：審查員停在預設的 OpenRouter 分頁，沒點最後的 Custom（同一份紀錄）。所以 A 段特別強調「最後一個 Custom」。
- 推播段、分享段只有在當版真的開了才放（2.5.19／2.3.1：備註要寫到每個功能，但不能寫沒有的功能）。
- 錯誤頁的「Use Mika on this device」要等 N09 做完才能寫。現在 iOS 連不上時只顯示一行錯誤加「重試」（platform-diff.md G9；BotWebSession.swift:1051），所以英文備註裡那句也標成條件段。

### 1.1 英文（貼 ASC 用）
```
IMPORTANT: The app works on its own, with no account. To get AI replies it needs a model service. Please use this App Review test service.

A. Local assistant (no server needed, about 2 minutes)
Test service (OpenAI-compatible, HTTPS)
API URL: [[REVIEW_API_URL]]
Model name: [[REVIEW_MODEL]]
API key: [[REVIEW_API_KEY]]
1. First launch: tap "[[BTN_GET_STARTED]]", then "Add provider". Scroll the provider tabs to the LAST one, "Custom". Do not use the default OpenRouter tab: our test key does not work there. (Skipped setup? Menu > Settings > Model.)
2. Enter the API URL as Base URL, the API key and the model name. Tap "Test and save", read the consent screen, tap "Agree and continue".
3. Type "Reply with OK" and tap Send. The reply streams in.
The attached image shows steps 1-3.

B. woowtechbot web workspace (optional, needs our review service)
woowtechbot is a self-hosted AI bot server. The app shows the chosen server's own website in a separate website profile and adds phone features to it (file upload, camera and microphone when the site asks, downloads, share, QR pairing[, notifications]). The website cannot control the phone.
Review service address: [[REVIEW_SERVICE_URL]]
Review sign-in: [[REVIEW_SIGNIN_METHOD_AND_CODE]] (reusable, does not expire during review)
4. Menu > "[[BTN_ADD_SERVICE]]" > "Enter address". Enter the address and the review code, check the address shown, tap "Open website".
5. Open the bot "[[REVIEW_BOT_NAME]]", send "Hello". A reply appears in the website.
6. Close and reopen the app: it returns to the same service and conversation.
[only if N09 is done] If the service is unreachable, the app shows its own error page with "Retry" and "Use Mika on this device".
[only if push is enabled] 7. Notifications: in the workspace tap the bell and allow notifications. Ask the bot something, then lock the device. A notification from the bot arrives (generic "WOOWTECH Bot" text if previews are off); tapping it opens that conversation. The push carries only IDs; the device reads the text from the service.
[only if share-in is enabled] 8. Share into the app: in Photos or Safari tap Share > woowtech agent, then choose "Mika on this device" or the review service.

Other features
- Sign in with ChatGPT or OpenRouter (Settings > Model > Sign in with account) is optional and uses the user's own account.
- Attachments: + next to the message box > Camera, Photos or Files.
- Voice: hold the voice button; on-device recognition fills the box; nothing is sent until Send.
- Browser: Menu > Browser. Web tasks ask the user before any payment step; the app never pays.
- Press and hold an AI reply > "Report AI response" > choose a reason > "Submit report". "Delete report" removes it.
- Settings > Memory & Data: view, delete or turn off memory.
- MCP (optional, needs your own server): Settings > Advanced.

Content safety
- Every reply request includes fixed safety rules with no user data.
- Any AI reply can be reported (see above); reports go to our inbox.
- There is no user-to-user content in the local assistant.

Permissions (asked only when used)
Camera (photo attachments, QR pairing, a website you allow), Photos add-only (Save Image), Microphone and Speech Recognition (on-device voice input, or a website you allow), Location (only a website you allow; the app itself does not track location), Local network (only addresses you enter), Notifications (optional). No tracking, no advertising identifier.

About the app
- No WOOWTECH account, no in-app purchases, no subscriptions, no ads.
- Users bring their own AI service and key; requests go from the device to that service over HTTPS (HTTP only to on-device or local network addresses the user enters). Keys stay in the iOS Keychain.
- WOOWTECH servers contacted: the report inbox (assistant-relay.woowtech.io)[ and the push relay (botpush.woowtech.io), which gets only a push token and IDs]. woowtechbot servers are chosen and run by the user or their organization, not by WOOWTECH.
- Version map: this iOS version matches Google Play version [[PLAY_VERSION]].
```
12/27 第二輪修正後實測：上面整段（含 `[[...]]` 佔位和 `[only if ...]` 標記）4,067 字元，拿掉 `[only if ...]` 標記（也就是所有條件段都放進去）是 3,989 字元，只差 11 字元就到上限。佔位換成真值後長度會再變，貼上前一定要重算。超過時依序刪：「Other features」的 MCP 和 Voice 兩行、沒開的功能段（推播、分享、N09 錯誤頁）。
「Local network」和 About 段括號裡的 HTTP 說明：如果 N10 決定照 Play 關掉區網 HTTP，就要改（照 Play，只剩這台裝置的 localhost 可以用 HTTP；e1606772 PlayTransportPolicy.kt:22）。出處：LocalNetworkAddress.swift:22-29 允許 http 連本機或區網。

### 1.2 中文對照（給 owner 看，不貼 ASC）
- 開頭：App 不用帳號就能用；要有 AI 回覆，需要一個模型服務，請用審查專用的測試服務。
- A 本機助理：第一次開啟按「開始」→「新增服務商」→ 分頁滑到**最後一個「Custom」**（不要用預設的 OpenRouter）→ 填網址、金鑰、模型 →「測試並儲存」→ 同意 → 送出「Reply with OK」，看到回覆串流出來。
- B 網站工作區（選做）：woowtechbot 是使用者自架的 AI 機器人伺服器。App 用獨立的網站設定檔顯示那個網站本身，再補上手機功能；網站不能操作手機。流程：選單 → 新增服務 → 輸入網址 → 填審查網址和審查碼 → 核對網址 → 開啟網站 → 打開示範機器人、送出 Hello → 關掉 App 再開，會回到同一個服務、同一段對話。（N09 做完才寫）連不上時出現 App 自己的錯誤頁，有「重試」和「改用這台裝置的 Mika」。
- 推播（有開才寫）：按鈴鐺 → 允許通知 → 問機器人 → 鎖定畫面 → 收到機器人的通知，點下去開到那段對話。中繼只放固定的「WOOWTECH Bot」提示文字；通知擴充元件讀得到資料時，標題會換成機器人名稱和回覆開頭（woowtechbot-ios-push-contract.md:116、:140-151），所以審查員看到的不一定是「WOOWTECH Bot」。推播只帶代號，文字是裝置自己向服務讀的。
- 分享進來（有開才寫）：在「照片」或 Safari 按分享 → 渥屋助理 → 選「這台裝置的 Mika」或審查服務。
- 其他：ChatGPT／OpenRouter 帳號登入（選用）、附件、語音、瀏覽器（付款步驟一定先問）、檢舉 AI 回覆、記憶與資料、MCP。
- 權限：只在用到時才問；不追蹤、不用廣告識別碼。
- 關於：沒有渥屋帳號、沒有內購和廣告；金鑰放在鑰匙圈。渥屋的伺服器只有檢舉收件（推播上線後再加推播中繼）。最後附 iOS 對應 Play 的版號。

### 1.3 待填欄位
| 欄位 | 誰提供 | 狀態 |
|---|---|---|
| REVIEW_API_URL／MODEL／KEY | owner 私下提供（審查專用閘道金鑰） | 沒查到新的一把；291 那把的狀態沒查 |
| REVIEW_SERVICE_URL | PaaS 審查實例 | 還沒開（12/26 建議送審前一週再開） |
| REVIEW_SIGNIN_METHOD_AND_CODE | HA／網站線的 0035 | 還沒開工，要 owner 本人授權 |
| REVIEW_BOT_NAME | PaaS 線建示範機器人 | 沒有 |
| BTN_*（按鈕名稱） | 新版畫面定稿後在模擬器核對 | 要模擬器 |
| PLAY_VERSION | Android 線驗收後決定 | 沒有 |
| 審查聯絡人 | ASC 上已經有的，不寫進文件 | 沒查（ASC 登出） |

## 2. App Privacy 答案（照 S1）

### 2.1 現在（推播、分享擴充都還沒上）
| 資料類型 | 誰收到 | 連結身分 | 追蹤 | 用途 | 出處 |
|---|---|---|---|---|---|
| 其他使用者內容（AI 回覆檢舉） | 渥屋 Worker，保存 30 天 | 否 | 否 | App 功能 | Sources/App/PrivacyInfo.xcprivacy:5-11；交接報告 frag/55-privacy.html:25、:34 |

- 不用申報的：對話送到使用者自選的模型服務；woowtechbot 網站由使用者自選的維運者處理（S1）；QR 用 Apple VisionKit 在裝置上辨識（BotWebConnectView.swift:212），沒有 Google 掃碼 SDK（和 Play 不同）。
- ASC 上現在填的內容不知道：12/05 稽核記著「沒更新過」，ASC 是登出狀態（12/06 的上架事實整理檔:115，本機交接資料，不在 repo）。
- Firebase 停用設定不等於實際沒蒐集。最終 archive 出來要重新核對（T11）。

### 2.2 推播（Firebase Messaging）上線後要新增的
資料流（ios/docs/woowtechbot-ios-push-contract.md:48-124）：
- App 把 FCM token 註冊到使用者登入的服務。
- 服務把 token、locale、serviceId、botId、threadId、eventId 送給渥屋推播中繼 botpush.woowtech.io。
- 中繼對每個 token 限制發送次數（每分鐘 10 次、每天 500 次，:94），經 FCM 和 APNs 送出固定文字，不含對話內容。
- 通知擴充元件用該服務的登入狀態，讀機器人名稱和回覆開頭（:139-152）。

| 新增項目 | 建議答案 | 根據 | 還缺什麼 |
|---|---|---|---|
| 識別碼 > 裝置 ID（推播 token、Firebase 安裝 ID） | 申報；不連結身分、不追蹤、App 功能 | 中繼為了限速會保存 token（至少一天）；FirebaseMessaging 宣告 DeviceID／App 功能（ios/docs/evidence/packaged-app308-privacy-20261205.json privacy_manifests[3]） | 中繼的保存期和欄位（推播中繼線提供） |
| 診斷 > 其他診斷資料 | 建議申報；不連結身分、不追蹤 | 同一檔 privacy_manifests[2],[3],[6] | Google 官方 iOS 申報對照，送審前核對（沒上網查） |
| 其他資料類型（Messaging 宣告、用途分析） | 等核對 | privacy_manifests[3] | 同上 |
| 服務端讀機器人名稱和回覆摘要 | 不新增（裝置上處理；服務是使用者自選，S1） | push-contract:139-152 | 改走 S2 就要申報 |

連帶要改：
- Sources/App/PrivacyInfo.xcprivacy 加 NSPrivacyCollectedDataTypeDeviceID（中繼確定會保存時）。
- Info-Release.plist：WoowFeatureBotPush 改 true（:53），WoowFirebaseAppID 填正式版的（:59、project.yml:23）。
- 推播約定改寫成正式版：現在 topic 是 io.woowtech.assistant.bot（push-contract:126-130）。
- 沒查到 UIBackgroundModes：一般提醒加 mutable-content 通常不需要，實機驗收時確認。

### 2.3 分享擴充上線後
- 照 S1 不新增類別：分享進來的內容要嘛留在裝置、等使用者按送出才給自選的模型；要嘛交給自選的 woowtechbot 網站。
- 擴充元件是另一個 bundle，要有自己的 PrivacyInfo.xcprivacy（本分支骨架已加：FileTimestamp C617.1、DiskSpace E174.1）。現在的 BotNotificationService 沒有自己的宣告（Sources/BotNotificationService 只有 NotificationService.swift）。
- Play 沒有分享進來（arch-facts-20261225.md:30），所以 iOS 先關著；這段揭露要等兩邊都開了才放。

### 2.4 S2 的提醒
- 如果 puhsu、evergreen 這類渥屋代管的服務會被 App 使用者連到，就要改走 S2。
- S2 至少要加申報：電子信箱、使用者 ID、對話／照片／音訊內容（開定位再加位置），而且都連結身分（frag/60-bot.html:70）。

## 3. 隱私頁要改的段落（只寫草稿，沒改檔）

檔案：隱私頁源碼的 `tools/woowtech-relay-worker/src/privacy-ios.ts`（HEAD 4b9e356b＝線上 Worker 4d5a6d56）。這份源碼目前只在本機分支，還沒推上 GitHub（推送要 owner 同意）。
改之前確認線上最後一次部署仍是 4d5a6d56（frag/55-privacy.html:57）；改完同步更新 test/smoke.mjs 釘住的句子。部署要 owner 同意。

### 3.0 現在就缺：OpenRouter 帳號登入
iOS 上架版從 f14d1780（11/30）起有 OpenRouter 帳號登入（ios/Sources/App/ModelAccountViews.swift:89-95），但 privacy-ios.ts 一次都沒提到 OpenRouter（grep 0 次）。寫法參考 privacy-play.ts:23：回呼只在 127.0.0.1、換到的 Key 加密存在裝置上、在 OpenRouter 的 Keys 頁停用。

### 3.1 推播：改 :34（中）、:75（英）的「通知」段，和 :42、:83 的 Firebase 那句
smoke.mjs:97-98 釘了「沒有設定 Firebase 專案，不會啟動」和「不含 Firebase Analytics」，要換成新句子。

中文草稿（接在本機通知那句後面）：
> woowtechbot 通知：當您在服務中開啟通知、允許 iOS 通知權限，而且所選服務支援時，App 會用 Google Firebase Cloud Messaging（FCM）經 Apple 推播服務取得這次安裝的推播 token，並向您已登入的服務註冊。服務會把通知交給渥屋科技的推播中繼（botpush.woowtech.io）。中繼只會收到推播 token、介面語言，以及服務、機器人、對話與事件的識別碼，用來產生固定的提示文字、限制每個 token 的發送次數〔保存期待填〕；中繼不會收到對話內容。通知顯示時，App 的通知擴充元件會用您在該服務的登入狀態，向該服務讀取機器人名稱和最新回覆的開頭，放進通知裡；這些內容可能出現在鎖定畫面（可在 iOS 設定的「顯示預覽」調整）。您可以在 App 關閉通知、移除服務或登出，或在 iOS 設定關閉通知權限；App 會嘗試向服務撤銷註冊並刪除推播 token，網路失敗時可能要重試。刪除 token 不等於刪除 Google 保存的全部安裝資料，也不等於刪除服務已保存的對話。Firebase 元件也可能處理安裝識別碼和診斷資料，詳見 Firebase 的資料揭露。

:42 改成：
> 此版內含 Google Firebase 推播元件，只在您開啟 woowtechbot 通知時啟動；不含 Firebase Analytics。

English draft:
> woowtechbot notifications: when you turn on notifications for a service, allow iOS notifications, and the service supports them, the app uses Google Firebase Cloud Messaging (FCM) through Apple's push service to get a push token for this installation and registers it with the service you are signed in to. The service hands each notification to WOOWTECH's push relay (botpush.woowtech.io), which receives only the push token, the interface language and identifiers of the service, bot, conversation and event, to write a fixed alert text and limit how often each token is used [retention to be filled]; it does not receive conversation content. When a notification is shown, the app's notification extension uses your sign-in to that service to read the bot's name and the start of its latest reply for the notification; these may appear on the lock screen (see Show Previews in iOS Settings). You can turn notifications off in the app, remove or sign out of the service, or turn off notifications in iOS Settings; the app tries to revoke the registration and delete the push token, and may need to retry if the network fails. Deleting the token does not delete all installation data Google keeps or conversations the service keeps. The Firebase component may also process an installation identifier and diagnostics; see Firebase's data disclosure.

:83 改成：
> This build includes Google's Firebase messaging component, which starts only when you turn on woowtechbot notifications; it does not include Firebase Analytics.

「刪除資料」:45／:86 補一句：關閉通知或移除服務時，會撤銷推播註冊。

### 3.2 分享擴充：在 :40／:81「其他由您啟動的傳送」後面加一段
smoke.mjs 要加釘住句。〔〕裡的數字等實作定了再填。

中文：
> 從其他 App 分享進來：您在其他 App 的分享選單選渥屋助理時，分享擴充元件會把您選的文字、網址、照片或檔案暫存在本 App 的共用暫存區，並請您選擇送到「這台裝置的 Mika」或某個 woowtechbot 服務。選 Mika 時，內容會成為新對話的草稿或附件，要等您按送出才會依上方「您選擇的外部服務」的說明傳給模型服務；選 woowtechbot 服務時，App 會開啟該網站並把內容交給它，由該服務依其政策處理。暫存會在〔交出後／N 分鐘內〕刪除；取消分享時立即刪除。

English:
> Sharing into the app: when you pick woowtech agent in another app's share sheet, its share extension keeps the text, links, photos or files you chose in this app's shared temporary area and asks whether to send them to "Mika on this device" or a woowtechbot service. For Mika they become a draft or attachments of a new chat and go to your model service only when you tap Send, as described under "Services you choose"; for a woowtechbot service the app opens that website and hands them to it, and the service handles them under its policy. The temporary copy is deleted [after hand-off / within N minutes], or at once if you cancel.

「裝置上的資料」:12／:53 也補一項：分享進來、還沒送出的暫存。

### 3.3 跟 Play 對齊後要跟著改的
- 區網 HTTP：照 Play 關掉的話，刪相關段落和 smoke.mjs 釘住的「允許本機／區域網路 HTTP」（約 :87-88、:140-146）。
- 位置：Play 只給粗略位置（privacy-play.ts:16）。iOS 精度沒查；N09 改成粗略位置時，NSLocationWhenInUseUsageDescription 和隱私頁定位句都要改。
- 「連接電腦（遠端閘道）」是 Play 才有（privacy-play.ts:24）。iOS 沒做就不寫，記進平台差異表。
- xAI：iOS 上架版不開（App Review 5.2.2，ModelAccountViews.swift:85-95；smoke.mjs:148 禁止出現），維持。
- 生效日期：部署當天用 set-effective-date.py 改（frag/55-privacy.html:16）。

## 4. 截圖清單（全部要模擬器，這台不能跑）
| 尺寸 | 建議模擬器 | 像素（直向） | 出處 |
|---|---|---|---|
| iPhone 6.9 吋 | iPhone 17 Pro Max | 1320×2868（或 1290×2796） | repo 裡沒查到，送審前查 Apple 規格頁 |
| iPhone 6.3 吋 | iPhone 17 Pro | 1179×2556 或 1206×2622 | ios/docs/appstore-release-readiness-20261204.json screenshot_plan（1179×2556） |
| iPad 13 吋 | iPad Pro 13 吋 | 2064×2752 或 2048×2732 | 同一檔 |

每個尺寸拍中文（zh-Hant）和英文（en-US），每組 6 到 8 張：
1. 首頁和服務切換（Mika 與 woowtechbot 並存）
2. 本機 Mika 對話（合成內容）
3. 模型設定（Custom 和「用帳號登入」）
4. 新增服務時的「確認網址」畫面
5. woowtechbot 網站工作區：審查機器人加上看得到的回覆（要等 0035 和審查實例）
6. 記憶與資料
7. 〔推播上線才拍〕通知；模擬器只能用 simctl 注入，不算真推播驗收
8. 〔分享擴充上線才拍〕分享進來時選目的地

規則（readiness json 的 rules）：必須是當版真畫面、不能放大舊截圖；不能露出配對碼、帳號、金鑰；不能用 293／297、Android 或 Safari 的截圖。
其他：建置用哪個 Xcode 照 ios-release.yml（目前 DEVELOPER_DIR 指 Xcode 26.2，.github/workflows/ios-release.yml:80），送審前再確認；畫面要跟 Play 那一版的商店截圖一致（Play .10 的截圖清單沒查到）；沒有能產生商店截圖的工作流程（見 ci-runner.md）。

## 5. 版號建議
- 已知：Play .10 是 versionName 0.1.37-play.10、versionCode 10（e1606772:app/build.gradle.kts:228-229）；iOS 工作樹是 0.3.0／308（project.yml:14-15）；ASC 上有 0.1.0(291)，12/27 狀態沒查。
- 建議：iOS 下一版用 **0.4.0**，避開「0.3.0＝沒送審的 308」；build 從 **309** 起跳往上加。主 App、NotificationService 和分享擴充用同一組號碼（project.yml:13）。
- owner 登入 ASC 後如果看到已有「0.3.0、準備送審」的版本紀錄，也可以沿用 0.3.0，但 build 一定要大於 308。
- **這次沒改版號**：要等 ASC 查詢（T02）和 owner 決定。
- 對照表放進 N02「App 跟網站的約定」文件（現在還不存在，main 00703457 沒查到）。欄位草稿：

| iOS 版本(build) | iOS commit | 對應 Play versionName(versionCode) | Play commit | 網站快照（woowtechbot rc） | 對齊日期 | 差異表版本 | 備註 |
|---|---|---|---|---|---|---|---|
| 0.4.0(309～) | 待定 | 0.1.37-play.〔Android 驗收的那版〕 | 待定 | v0.1.169＋補丁（rc.32） | 待定 | N01 v1 | 308 不送審 |

## 6. 卡點
| 事 | 誰 |
|---|---|
| 0035 審查專用登入（可重複使用） | HA／網站線；開工要 owner 本人在該線對話授權；補丁編號可能和 PaaS 的 0035 撞號，要先約定 |
| PaaS 審查實例 | PaaS 線；送審日定了、提前一週再開；要 owner 本人授權 |
| 推播中繼 token 計數的保存期、欄位 | 推播中繼（WOOWTECH/woowtech-push-relay） |
| iOS 推播伺服器端（正式版 topic io.woowtech.assistant） | 網站線 |
| Play 對照版號、Play 截圖畫面 | Android 線 |
| APNs 金鑰、Firebase iOS App | owner |
| App Group 能力、描述檔 | owner |
| ASC 唯讀查詢（App Privacy、291 狀態、0.3.0 紀錄、最高 build） | owner 登入 |
| S1 前提重確認（puhsu、evergreen 會不會被連到） | owner |
| 截圖用的模擬器（GitHub runner 或這台例外） | owner |
| 隱私頁源碼推上 GitHub、改版後部署 | owner |

## 7. 出處
- decisions-20261225.md；交接報告 frag/12-arch.html、14-decisions.html、55-privacy.html、60-bot.html、70-todo.html（都是本機交接資料，不在 repo）
- ios/docs/appstore-woowtechbot-0.3.0.md；appstore-metadata-0.3.0.json；appstore-release-readiness-20261204.json；woowtechbot-ios-push-contract.md；evidence/packaged-app308-privacy-20261205.json
- 12/06 的上架事實整理檔、arch-facts-20261225.md（Android 線）：本機交接資料，不在 repo；Play e1606772（build.gradle.kts、PlayTransportPolicy.kt、PlayModelProviderPolicy.kt）
- privacy-ios.ts、privacy-play.ts、test/smoke.mjs（4b9e356b）
