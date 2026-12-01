# App Store 版 0.3.0：woowtechbot 功能上架草稿

老闆 2026-11-29 決定（「對的要全面完整的補充上」「都照建議」）：App Store 版（`io.woowtech.assistant`）也是
woowtechbot App，介面與服務和 Bot 版相同（收件匣、泡泡頭盔、右側面板、⇄ 服務、配對、下載）。🔔 推播在推播中繼上線前隱藏
（`WoowFeatureBotPush` = false）；內建瀏覽器維持現在的網站相機／麥克風行為；問這一頁與語音服務商在隱私權政策更新前關閉。
Bot 版（`io.woowtech.assistant.bot`）規劃供 TestFlight 內部測試；目前分發與審查狀態須在發行前核對，不預斷 Apple 審核結果。

**本文件全部是草稿。** 本輪未查核或變更 App Store Connect、Apple 開發者網站、Firebase 或網站；歷史發布與審查狀態
均須在發行前重新核對，下列各項由老闆或整合者確認後才做。

## 兩個 App 的身分（project.yml／project-woowtechbot.yml）

| | App Store 版 | Bot 版 |
| --- | --- | --- |
| App／擴充功能 | `io.woowtech.assistant`／`io.woowtech.assistant.NotificationService` | `io.woowtech.assistant.bot`／`…bot.NotificationService` |
| 名稱 | 渥屋助理／woowtech agent | 渥屋助理 Bot／WOOW Assistant Bot |
| keychain 群組 | `$(AppIdentifierPrefix)io.woowtech.assistant`（第一個，供舊版金鑰相容）＋`…io.woowtech.assistant.push-preview` | `…io.woowtech.assistant.bot`＋`…io.woowtech.assistant.bot.push-preview` |
| Firebase iOS App（`WOOW_FIREBASE_APP_ID`） | 尚無（Firebase 不會啟動） | `1:795023111689:ios:289442214db27c7f442ad8` |
| Firebase 設定檔 | `Configuration/Private/Store/GoogleService-Info.plist`（尚無） | `Configuration/Private/GoogleService-Info.plist` |
| 版本 | 0.3.0（296 起；上傳時的建置號在發行時定） | 0.3.0（297） |
| AppEditionFeatures | 語音服務商、問這一頁、推播：關；網站媒體拒絕：關 | 全開 |

兩個 App 不能共用 push-preview 群組：同團隊的 App 都讀得到，Bot 版關推播時的 `deleteAll()` 也會刪到另一個 App 的。

`WoowFeatureBotPush` 為 false 時：收件匣沒有 🔔、服務網頁側欄只注入 ⇄（不注入 🔔）、網頁自己的 `woowtech-ui://notifications`
連結無作用、`BotPushController` 不檢查也不註冊推播、點機器人通知不開頁。通知服務擴充功能仍內嵌，但沒有註冊就收不到推播。
`WoowFeatureDenyPageMedia` 為 false 時，內建瀏覽器的網站仍可詢問相機／麥克風（和 293 一樣）；woowtechbot 服務網頁在兩個 App
都照 Q2 一律拒絕。

## 發行時要做的事（未做）

`release_ios.py`、`release_testflight.py` 與 `release_device_artifact.py` 的 `--variant` 均可選 `store` 或 `bot`，預設
`store`；Bot 請明確指定 `--variant bot`。簽章前置與封存、IPA 上傳檢查、加密裝置包必須使用同一 variant。
報告與交付 manifest 固定記錄 variant、主 App 及擴充 bundle；缺少新版身分欄位的舊報告不被上傳或裝置包流程接受，需重新產生並驗證。
CI 的 Bot profile 使用 `IOS_BOT_PROVISION_PROFILE_BASE64` 及 `IOS_BOT_EXTENSION_PROVISION_PROFILE_BASE64`；Store 沿用原名稱。
兩版 App 發行 profile 均須有 production `aps-environment`；通知擴充不需要該 entitlement。profile 檢查通過不等於實際封存或上傳通過。
簽章封存、Ad Hoc 交付與 TestFlight 上傳必須明確提供 1 至 18 位正整數 `build_number`，格式通過不代表該編號在 App Store Connect
可用或唯一；發行前須先核對所選 App 的最新狀態。未簽章裝置建置可在未輸入時使用 workflow run number。
現有 iOS 17 驗證只使用 Store 專案，不可視為 Bot 版測試。

1. Apple 開發者網站：`io.woowtech.assistant` 開 Push Notifications；新增 App ID `io.woowtech.assistant.NotificationService`；
   兩者的 App Store 描述檔（自動簽章時 Xcode 會建立）。`release_ios.py` 走 CI 時另需 secret
   `IOS_EXTENSION_PROVISION_PROFILE_BASE64`。匯出後用 `codesign -d --entitlements` 確認 `aps-environment` 是 production。
2. 推播要上線時（中繼 bot-mode 部署後）：
   - `scripts/bot_firebase_app.py --bundle io.woowtech.assistant --apply --output Configuration/Private/Store/GoogleService-Info.plist`
     （woowtech-assistant 專案新增 iOS App）；
   - 新建一對限定 topic `io.woowtech.assistant` 的 APNs 金鑰（正式＋沙盒），上傳到這個 Firebase iOS App（Bot 的兩把限 .bot，不能用；
     注意帳號金鑰數上限）；
   - project.yml 的 `WOOW_FIREBASE_APP_ID` 填新 App ID，Info-Release／Info-Debug 的 `WoowFeatureBotPush` 改 true；
   - 中繼：登記內容不帶 bundle（`{v, platform, serviceId, token, locale}`），FCM 依權杖決定 APNs topic，同一 Firebase 專案時原則上
     不用改；要確認 bot-mode 沒有寫死 topic 或 Firebase App ID。三個後端（PaaS／HA／Podman）仍要實作 `woowtechIOSPush`。
   - App 隱私、隱私權政策、審查備註再加推播那幾段（下方標「推播上線時」）。
3. 291（0.1.0）的審查、發佈及撤下情況是歷史紀錄，本輪未查 App Store Connect；發行前須重新核對目前狀態與 0.3.0
   的版本、送審及 TestFlight 條件，不將舊狀態當成已確認的目前阻塞。

## PrivacyInfo.xcprivacy（草稿，未改檔）

- 0.3.0（推播關閉）：須依實際 App、所選服務及 SDK 資料流重新盤點隱私聲明。Firebase SDK 有連結；封存後用 Xcode 的
  Privacy Report 核對 SDK 自帶 manifest 宣告的項目與實際啟動設定。
- 推播上線時，在 `NSPrivacyCollectedDataTypes` 加：
  `NSPrivacyCollectedDataTypeDeviceID`，Linked = true（服務端把權杖綁到該服務的登入身分），Tracking = false，
  Purposes = `NSPrivacyCollectedDataTypePurposeAppFunctionality`。

## App Store Connect「App 隱私」答案（草稿，要老闆核准）

先前紀錄的「其他使用者內容／App 功能／不與身分連結」屬歷史資料；本輪未查 App Store Connect，發行前須重新核對。

- 0.3.0：原生連線會在裝置與使用者選擇的服務 origin 之間傳送配對及聊天請求。對話、附件與其他資料由所選服務如何處理，
  包含代管 PaaS 與自架服務是否構成資料蒐集，須依實際後端與政策核對後由老闆決定申報；此處不預設結論。
- 推播上線時加：識別碼 › 裝置 ID（推播權杖）＝App 功能、與身分連結、不追蹤。

## 隱私權政策 /privacy/ios 要加的段落（草稿）

**woowtechbot 服務**
- 新增原生連線的服務名稱、網址等 metadata 存於裝置的加密工作區；經驗證的 Bearer token 與 session／環境識別存於 Keychain。
  配對及原生聊天由裝置直接連到使用者選擇的服務 origin；不使用瀏覽器 Cookie 兌換或作為原生聊天憑證。服務端資料處理方式
  須依實際服務條款與政策另行核對。
- 既有網站服務紀錄可能仍保留原本獨立的網站資料，包括 Cookie 與網站儲存資料；這是舊紀錄相容範圍，並非現行新增原生連線方式。
  登出或移除會啟動本機清理與遠端撤銷；失敗時可能需要重試，不能保證遠端撤銷一定完成。
- 原生配對 QR 在裝置上解碼；掃描、貼上連結或手動輸入後先顯示伺服器，使用者確認才向該服務兌換配對碼並安全保存憑證。
- 原生音訊播放／分享會使用 App 私有、受保護的暫存檔；使用結束後嘗試清除，異常殘留於後續啟動時有限度重試。
  其他原生附件可透過系統分享介面交付；目的地與是否保存由使用者及所選 App 決定，可能離開裝置。既有網站下載另有自己的
  「檔案」App Documents 路徑，不代表所有原生附件都會存到該處。

**機器人通知（推播上線時）**
- 只有你開啟機器人通知後，App 才向 Apple 取得裝置的推播權杖，並經 Google Firebase Cloud Messaging 換成推播權杖。
- 這個權杖、服務識別碼與介面語言會交給你配對的服務登記；機器人完成、需要你處理或未能完成時，服務經渥屋科技的推播中繼，
  透過 Google FCM 與 Apple APNs 送出固定文字的通知。通知只帶服務、機器人、對話與事件的編號和原因，不帶對話內容。
  （中繼每個權杖每分鐘最多 10 則、每天 500 則；保存期間待補。）
- 通知裡的機器人名稱與回覆開頭，由這台裝置用你已登入的該服務身分直接向服務讀取，只顯示在這台裝置，不經渥屋科技、
  Google 或 Apple。
- 關閉通知、登出或移除服務時，App 會請服務撤銷登記並刪除權杖。
- 第三方：Google Firebase（推播傳遞）。

English (same structure, for the en page):
- Native woowtechbot connections store service metadata, including name and address, in the device's encrypted workspace;
  verified Bearer credentials and session/environment identifiers are stored in Keychain. Pairing and native chat connect
  directly from the device to the selected service origin, without using browser cookies as native credentials. The app
  decodes pairing QR codes locally and shows the server before exchanging a code after confirmation. Service-side handling
  depends on the selected service and remains subject to policy review.
- Retained legacy website records may have separate cookies and site storage; they are not the current flow for adding native
  connections. Sign-out or removal initiates local cleanup and remote revocation; failures may require retry.
- Native audio for playback or sharing uses protected private temporary files, with cleanup attempted after use and bounded
  retry at later launches. Other native attachments can be handed to the system share sheet; the user and destination app
  determine where copies are saved or sent, including outside the device. Existing website downloads have a separate Files
  Documents path; not all native attachments are saved there.
- Bot notifications (when push is live): only after you turn them on, the app gets this device's push token from Apple and an
  FCM token from Google Firebase Cloud Messaging, and registers it with your service with the service ID and app language.
  When a bot finishes, needs you or fails, the service sends a fixed-text notification through WOOW TECH's push relay, Google
  FCM and Apple APNs, carrying IDs and the reason only, never conversation content. The bot's name and the start of its reply
  are read by this device directly from your service. Turning notifications off, signing out or removing the service revokes
  the registration and deletes the token.

About 頁的資料說明句（MikaAboutInfo `dataNote`）可考慮補充：「原生連線時，配對與聊天請求由裝置直接送至你選擇的
woowtechbot 服務。」文字仍是草稿，改 App 文字前要老闆確認。

## 審查備註（英文草稿；示範服務與帳號放私密欄位，不進 repo）

```text
woowtech agent 0.3.0 adds woowtechbot, WOOW TECH's own bot service, next to the on-device assistant.

To review the woowtechbot part (a demo service and account are in the private review fields):
1. On the inbox screen, tap ＋ › "Add woowtechbot service" (or ⇄ › "Add woowtechbot service"), then choose
   "Scan pairing QR" or "Enter server and pairing code".
2. In the native pairing flow, scan a QR, paste a pairing link, or enter the HTTPS server and code. Review the displayed
   server and tap "Connect" to exchange the code. Cancelling the confirmation does not exchange it.
3. On the paired card tap "Continue". Choose "Demo bot" in the bot list and send a message.
4. Ask the demo bot for a supported sample attachment, then tap "Get and share" and choose a destination in the system sheet.
5. ⇄ switches between the on-device assistant and the service; "…" › "Log out of service" or "Remove service" ends it.

Notes: push notifications are not part of this version. The native flow connects to the selected service and presents its
bot list and chat in the app. The camera is used to scan a pairing QR or attach a photo in chat.
The on-device assistant is reviewed as before with the AI service in the private notes.
```

示範服務的條件：公開 HTTPS、24 小時開著、美國連得到（不能放在 Cloudflare Access 或 VPN 後面）；可重複使用的示範帳號或多組
配對連結（一次性配對碼不夠，審查員可能換裝置重測）；示範機器人的模型額度撐過整個審查期（291 曾因審查員沒選到審查用的服務
設定被退 2.1(a)，此為歷史紀錄，發行前需核對）；不放真實客戶資料。

原生真相機、確認前取消零兌換、有效碼與重啟保存、聊天串流的實機聯合驗收尚未完成；本草稿不是實機通過證據。

## 審查風險檢查表

- 2.1：示範服務離線、配對碼失效或服務尚未就緒可能影響審查；發行前要重新核對示範流程。
- 4.2：審查備註應清楚說明原生助理、服務切換、原生配對、聊天與附件分享；舊網站紀錄是另外的相容範圍。
- 4.7.2：需重新核對舊網站功能與原生功能的實際界線及適用要求，不以草稿斷定審查結果。
- 4.8：要查 woowtechbot 網站的登入方式；若有 Google 等第三方登入，可能被要求 Sign in with Apple，而且 Google 擋 WKWebView 內登入。
- 5.1.1(v)：若在 App 內能註冊服務帳號，就要能在 App 內刪帳號（或連到網站的刪除頁）。
- 3.1.1：服務網站若有付費方案或儲值頁，在 App 內出現會被要求改用 App 內購買。
- 4.3：既定方向是 Bot 版供 TestFlight 內部測試；實際分發及審查狀態發行前須核對，不預斷重複性審查結果。
- 截圖：發行前核對當時的尺寸要求及實際畫面，涵蓋收件匣、服務切換、原生配對、聊天與附件分享。

## 要老闆決定

1. App 隱私：依實際服務資料流與政策，確認代管及自架服務的資料如何歸類與申報。
2. 示範服務用哪個部署、誰維護、示範帳號怎麼給。
3. 政策與 About 頁新句子的最後文字。
4. 推播上線的時間（中繼部署、三個後端、APNs 金鑰）。
5. App Store 版的 woowtechbot 服務網頁要不要也能用相機／麥克風（現在照 Q2 拒絕；老闆 11/29 只說內建瀏覽器維持原樣）。
