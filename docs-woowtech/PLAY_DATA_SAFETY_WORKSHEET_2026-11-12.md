# Google Play Data safety 填答依據：渥屋助理商店版

更新：2026-11-12。適用套件 `io.woowtech.assistant`。這是供 Play Console 逐題核對的工作表，**尚未提交的答案**；Console 顯示的題目與最終 AAB 應優先。

Google 將從 App 傳出手機的資料視為「收集」，即使接收方是第三方 SDK 或使用者選擇的供應商。公開網頁瀏覽器的網站資料有特定例外；短暫處理、使用者主動分享、服務供應商等例外須依各題定義判斷，不能直接寫成「完全不收集」。[Google Data safety 說明](https://support.google.com/googleplay/android-developer/answer/10787469?hl=en)。

| 資料流 | 候選資料類別與用途 | 觸發與接收者 | 證據／填答注意 |
| --- | --- | --- | --- |
| AI 對話、上下文、選用記憶和工具內容 | App 內訊息／其他使用者產生的內容；提供 App 功能 | 使用者送出對話時，到其選擇的模型供應商 | `ProviderStore.kt`、模型呼叫與對話儲存；本機保存不等於沒有對外傳輸。供應商的保存期限與再利用須按其條款確認。 |
| 模型或 MCP 的帳號憑證、API Key | 可能涉及使用者 ID／個人資訊；帳號管理與 App 功能 | 使用者設定、登入或呼叫供應商時，到所選服務 | 憑證在手機加密保存，呼叫時用於驗證；依 Console 資料類別定義與實際供應商帳號資料填答，勿把 API Key 寫在公開欄位。 |
| 使用者選取的照片／檔案 | 照片、檔案與文件；提供 App 功能 | 使用者加入請求時，到所選模型，或作為其允許的 MCP 工具參數 | Android 選取器及對話附件；不宣稱所有照片都會傳送。 |
| 語音輸入 | 語音錄音／衍生文字；提供 App 功能 | 使用者按住語音時，由 Android 語音辨識服務或所選轉寫服務處理 | `VoiceInput.kt`、`SystemSpeech.kt`、`Transcriber.kt`。系統服務是否在手機內處理依裝置與模式而定；不能一概宣稱音訊不離機。 |
| 外部 MCP 呼叫 | 工具參數、回傳內容中的使用者內容；提供 App 功能 | 使用者設定伺服器並允許工具後，到該 MCP 伺服器；結果可能送給模型 | 商店版僅允許手機以外的 HTTPS MCP。第三方伺服器政策由其經營者決定。 |
| AI 回覆檢舉 | 選定回覆、原因與選填說明屬使用者產生的內容；安全審查 | 使用者按「檢舉」後，送往渥屋科技 Cloudflare 收件服務 | `AiResponseReportDelivery.kt` 與 `tools/woowtech-relay-worker/src/reports.ts`。伺服器收下後 30 天停止管理員讀取，一小時內清除；IP 雜湊用於一小時計數並於下一小時內清理。使用者可用 App 刪除有回執的報告。 |
| 主動傳送診斷紀錄 | App 資訊與效能／診斷；提供支援與除錯 | 使用者按「傳送」後，到其輸入的接收地址 | `OtlpSender.kt` 傳送選定任務的 OTLP metadata，不帶完整請求／回覆內容；商店版遠端地址須 HTTPS。接收者不是預設的渥屋科技服務。 |
| 內建瀏覽器 | 網站請求、Cookie 與網站資料 | 使用者開啟公開網站時，到該網站 | 依 Google 對使用者瀏覽公開網頁的 WebView 例外逐題處理；本機歷史／書籤若未傳出不算網路收集。 |

## 跨欄位檢查

- **資料有傳出裝置：是。** 對話、附件、語音、MCP、檢舉和選用診斷如上；多數由使用者啟用，AI 對話本身需要模型服務。
- **傳輸加密：** 商店版模型只連官方 HTTPS API；手機以外的 MCP 與診斷接收端也要求 HTTPS。Android 網路安全設定禁止其他明文連線，只允許同機 `localhost` 與 `127.0.0.1`。填 Console「所有資料傳輸都加密」前，還要核對 Android 語音服務、第三方登入及最終 AAB。
- **模型範圍：** 商店版提供 OpenAI、Anthropic、Gemini 官方 API 及 ChatGPT 帳號登入；既有自訂或聚合端點設定會保留供辨識與移除，但不能再用於模型或語音請求。供應商安全措施不能代替 App 的檢舉營運與政策審查。
- **刪除：** 使用者能刪除本機對話、記憶、技能及已收且有刪除回執的檢舉；無回執的檢舉或外部模型／網站持有的資料，依政策上的聯絡與第三方程序處理。不可宣稱在 App 刪除本機資料就能刪除第三方資料。
- **分享：** 模型、MCP、語音供應商和使用者指定的診斷接收者與渥屋科技不同。是否套用使用者主動轉移或服務供應商例外，需依 Console 現場題目逐項核對；不應直接回答「沒有分享」。
- **廣告／帳號：** 此版未發現廣告 SDK；App 不建立渥屋科技帳號，第三方模型帳號由第三方管理。正式填答須以最終依賴與實際登入頁為準。
- **SDK：** 此版已將跨 App OCR 專用的 ML Kit 依賴移出商店變體，並移出沙箱執行檔與根檔案系統。最終 AAB 仍需掃描依賴、manifest、assets 和 native libs，以確認沒有遺留的第三方資料流。[Google ML Kit 資料揭露說明](https://developers.google.com/ml-kit/android-data-disclosure)。

公開雙語政策：<https://assistant-relay.woowtech.io/privacy/play>。填答與政策、商店文案和審查員指引應一致。

## 2026-12-05 網站定位候選增量（尚未提交）

`io.woowtech.assistant` 新候選加入 `ACCESS_COARSE_LOCATION`，未加入精確或背景位置權限。
使用者必須先同意所選 HTTPS 網站，再通過 Android 權限畫面，該頁面才會取得大略位置。
位置交給使用者選中的網站；網站可能將它傳至其伺服器，不能因 App 沒有另建位置資料庫就宣稱沒有傳輸。
原生接線不寫入座標日誌；頁面離開或服務切換後會停止已授權的 WebView。
外部網站的後續保存／使用方式仍須依實際網站核對。

來源為 [位置控制器](../app/src/main/java/com/wangzan101/mika/woowbot/BotWebGeolocationPermissions.kt)、
[Android 權限接線](../app/src/main/java/com/wangzan101/mika/woowbot/BotWebGeolocationAndroid.kt) 與
[網站 Activity](../app/src/main/java/com/wangzan101/mika/woowbot/BotServiceActivity.kt)。
此增量只描述候選資料流，不替 Console 決定收集／分享例外，也不表示已更新公開政策。
正式提交前需核對最終 AAB、實際網站資料流、公開政策及 Console 答案的一致性；測試範圍見
[定位候選驗證說明](../tools/web-geolocation-test/README.md)。

## 2026-12-05 網站影音、分享與政策來源增量（尚未部署／提交）

候選公開政策來源 [privacy-play.ts](../tools/woowtech-relay-worker/src/privacy-play.ts) 已補中英文：
網站相機／麥克風的站點及 Android 同意、大略位置接收者、網站可能對外傳輸、頁面離開後重新載入及草稿限制，
以及照片／文件上傳、分享接收 App、私有暫存與短期讀取授權。來源修改不表示公開網址或 Play Console 已更新。
目前 Worker 的最新部署來源及管理 ownership 尚未確認；整合時僅移植這個政策檔與對應 smoke assertions，
不得將本分支的整份舊 Worker 覆蓋現行服務，也不能因此宣稱商店審查通過。

實作核對來源：
[影音權限](../app/src/main/java/com/wangzan101/mika/woowbot/BotWebMediaPermissions.kt)、
[Activity 生命週期](../app/src/main/java/com/wangzan101/mika/woowbot/BotServiceActivity.kt)、
[分享接線](../app/src/main/java/com/wangzan101/mika/woowbot/BotWebShareBridge.kt)、
[暫存清理](../app/src/main/java/com/wangzan101/mika/woowbot/BotWebShareStore.kt)。
此文字描述候選行為，不將模擬器權限、分享及清理案例當作實機影音或完整第三方登入驗收。
