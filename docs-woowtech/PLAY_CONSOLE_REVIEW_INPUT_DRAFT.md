# Google Play Console 審查資料草稿

## 2026-12-06 當前使用界線

本次候選為 `io.woowtech.assistant` / `0.1.37-play.10`，**尚未提交、尚無最終 Play 安裝驗收**。請先核對 [當前送審狀態](PLAY_SUBMISSION_STATUS_2026-11-12.md)、[網站工作區驗收表](PLAY_INTERNAL_TEST_CHECKLIST_2026-11-13.md) 及 [Data safety 工作表](PLAY_DATA_SAFETY_WORKSHEET_2026-11-12.md)。下方舊 App access 英文步驟、官方三家供應商限制、舊影片與截圖不得直接貼作本次說明。

網站工作區的審查流程必須使用最終 Play 安裝確認：新增測試服務 → 確認網站目標 → 完成網站提供的登入 → 可見的測試對話與回覆 → 附件／工具及登出。確切按鈕名稱與是否採 Email 或配對網址，以該測試網站的實際介面為準；不能寫成 App 已自行實作所有網站的登入方式。模型帳號登入、原生模型設定與網站工作區是不同流程，應分別提供可重現步驟。

審查用服務與帳號須可持續使用並有受限測試資料；不要使用一次性、已過期或依賴 owner 現場確認的網址作唯一存取方式。私人登入資料只進既有受限欄位，不放來源或公開頁。既有 Play Firebase client 的官方來源已核對、Console 已正常存取；`.9` 草稿收件紀錄保留，修正直向裝置篩選的 `.10` 已重新簽章、核對產物並更新內測草稿；實際通知送達、新政策部署及尚未完成的手機功能仍分開列待驗。本文件不表示已提交審查、發布 `.10` 或取得新的審查帳號。

## 2026-11-13 歷史草稿

> **2026-11-13 已過時**：owner 11/13 決定商店版恢復全部「填 API Key」服務商與自訂網址（commit b3197afa），審查員改用 owner 提供的測試模型服務。本檔關於「只有三家官方 API、沒有自訂網址」與審查員存取的內容不再適用；實際送審輸入以送審資料夾的 STATUS.md 與 text/ 為準（不在 repo 內）。

狀態：**待完成、未提交**。正式收件端與 POCO Debug 版的送達、管理員讀取及使用者刪除已實測；`play.3` Debug 版又完成真實 ChatGPT 短對話、HA MCP 列表、公開隱私頁和橫向導覽補驗。最終簽署版本的 Play 軌道安裝仍待驗收。POCO 目前有同套件 Debug 版；若 Play 分發憑證不同，不可直接覆蓋，也不可直接解除安裝清除既有資料。此檔不應包含 API Key、密碼、一次性驗證碼或完整私人端點。

## 建立 App 表單的候選值

這些值依目前產品決策準備；正式確認政策符合及出口聲明前，不代公司勾選或提交。

| 欄位 | 候選值 |
| --- | --- |
| 名稱 | 渥屋助理 |
| 套件名稱 | `io.woowtech.assistant`；須由 Console 驗證可用 |
| 預設語言 | 繁體中文 `zh-TW` |
| 類型 | 應用程式 |
| 是否收費 | 免費；發布後不能直接從免費改為付費 |

## App access 英文說明草稿

Only submit these instructions after a test provider has been provisioned and a reviewer can complete the steps from a clean Play installation. Supply credentials through the appropriate restricted Play Console field, not in source control or the public store listing.

> The app is free and the reviewer can open the app without creating a WoowTech account. AI responses require the test model service listed in the accompanying restricted credentials.
>
> 1. Open the app and complete the welcome screens.
> 2. Open model setup. Select the supplied official OpenAI, Anthropic, or Gemini provider, enter its model name and dedicated test API key, test and save it, then select it as the main model. Custom model base URLs are unavailable in this Play edition.
> 3. Start a new conversation, enter “Please reply with OK”, and send it. A successful response demonstrates the core AI chat.
> 4. To review reporting, long-press an AI response and select the report action. Select a reason and submit a clearly identified test report. Verify the reporter confirms delivery.
> 5. Memory, external MCP servers, voice input, and the in-app browser can be reached from the app’s navigation and settings. An external MCP endpoint is optional for the basic chat review; if its review is required, use the separately provided read-only test endpoint and instructions.

**Required before use:** confirm onboarding and labels against the final Play build; supply a working, rate-limited and renewable reviewer credential for one of the three official APIs, its model name, any locale or network requirements, support contact and expiry handling. Confirm that reporting actually delivers to an operated inbox, and provide test MCP credentials if the review requires that capability. Do not promise that a third-party sign-in or API key will be accepted by Play reviewers before verifying the process.

## 前景服務申報素材草稿

候選 AAB 的 merged manifest 顯示兩個 `specialUse` 服務；最終 AAB 仍須再核對。下列為準備影片與說明的提綱，不是 Google 已接受的用途。

| 功能 | 需要展示 | 待核對 |
| --- | --- | --- |
| 使用者啟動的 AI 任務 `TaskService` | 從 App 送出任務、顯示進度與通知、使用者停止、完成或中斷後的狀態。 | 前景服務何時啟動／停止、延後或中斷對使用者的影響；最終服務類型是否適合。 |
| 模型登入 `ChatGptSignInService` | 在 App 主動開始登入、切到登入畫面、回到 App、完成或取消，及服務通知。 | 是否有必要使用前景服務、實際可停止方式、延誤與中斷影響。 |

### 可貼入 Console 的英文用途說明候選稿

以下兩項使用 `specialUse`。需依 Console 當時顯示的用途選項選擇相符項目；若沒有，使用自訂用途並保留具體說明。最終接受與否由 Google 決定。

**User-started AI task (`TaskService`)**

- Function: A foreground service keeps a conversation or an in-app browser task started by the user running while the app is in the background. It shows a persistent progress notification with a Stop action. An in-app browser page intentionally kept open has a Close action; the service ends when no active task or kept page remains.
- If deferred: The requested answer or browser task does not start promptly, so the user must wait or retry.
- If interrupted: The current task may stop before delivering a complete answer. The app records its interrupted state; the user can inspect the conversation and retry.
- Video: `https://raw.githubusercontent.com/WOOWTECH/woowtech_mika_smart_app/playstore/woowtech-compliant-20261111/docs-woowtech/play-assets/fgs-task-demo-redacted.mp4` (publicly reachable; verify Console accepts this URL).

**User-started ChatGPT sign-in (`ChatGptSignInService`)**

- Function: A foreground service keeps the user-initiated ChatGPT sign-in session alive while the user completes authentication in the external browser or while the app waits for a device-code response. A persistent notification offers Cancel. The service ends when sign-in finishes or is canceled.
- If deferred: Sign-in may not begin promptly and the user may need to start it again.
- If interrupted: The current authentication may fail to complete; the user can return to model settings and retry. The app does not silently sign in on the user's behalf.
- Video: `https://raw.githubusercontent.com/WOOWTECH/woowtech_mika_smart_app/playstore/woowtech-compliant-20261111/docs-woowtech/play-assets/fgs-chatgpt-signin-demo.mp4` (publicly reachable; verify Console accepts this URL).

影片應使用最終候選版及測試帳號，遮蔽個資與憑證；先確認功能實際存在再錄製。Google 要求對申報的前景服務類型說明功能與延遲／中斷影響，並提供示範影片。[Google 前景服務說明](https://support.google.com/googleplay/android-developer/answer/13392821?hl=en)

## 其他 Console 欄位

- 隱私政策：雙語頁 `https://assistant-relay.woowtech.io/privacy/play` 已公開並有 App 內入口；在 Console 填入前核對最終 AAB 的資料流。
- Data safety：依 `PLAY_DATA_SAFETY_WORKSHEET_2026-11-12.md` 及最終模型、語音、附件、外部 MCP、檢舉與 SDK 的實際行為逐題填答。
- 內容分級、目標對象、廣告、AI 內容與其他聲明：依最終版本和 Console 題目逐項核實，不推測答案。
- 內部測試：待確定上傳簽章、版本碼及測試人員後準備；由 Play 安裝驗證不等於正式審核通過。
