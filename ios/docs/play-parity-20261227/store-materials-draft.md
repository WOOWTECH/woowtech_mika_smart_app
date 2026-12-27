# 渥屋助理 iOS 下一版（對齊 Play）上架資料草稿與缺口清單（12/27）

全程只讀產生。沒有推送、沒有建置、沒有碰裝置或帳號。
畫面上的按鈕名稱都要等新版畫面定稿（N08）後，在模擬器上重新核對。
這份是公開 repo 裡的草稿：**不放金鑰、配對碼、帳號、email**；要填的地方一律用 `[[...]]`。

## 0. 前提（owner 12/25 決定）
- iOS 跟 Play 一模一樣，只差平台；308 不送審（decisions-20261225.md「iOS 平台題」第 1 題）。
- iOS 有、Play 沒有的先關掉；Play 有、iOS 做不到的不做，記進平台差異表（第 4、5 題）。
- iOS 推播要做（第 3 題）。分享擴充先建骨架（第 7 題）。版號兩邊各自，在約定文件維護對照表（第 8 題）。
- App Privacy 照 S1：渥屋不替一般使用者代管 woowtechbot（交接報告 frag/60-bot.html:66；12/06 的上架事實整理檔:111-114。兩份都是本機交接資料，不在 repo）。
- 12/27 追加（owner 12/27 透過 cluster1 轉達採用「(c)3 全照建議」）：允許助手改自己的設定照 Play 加回（預設關、只有外觀）；一般瀏覽器網頁的相機麥克風一律拒絕；空對話範例維持家庭情境；Word／Excel／PowerPoint／ZIP／WAV、訊息「產生文件」、中文朗讀與本機音訊混音、搜尋引擎選擇、模型／MCP 走區網 HTTP 在上架版關掉；提示列保留。程式只在本機分支，**未編譯、未實測**，要等 GitHub runner。下面的備註和隱私頁草稿已照這些決定改寫。

## 1. 審查備註草稿

規則：
- 上限 4,000 字元。291 的備註是 3,983 字元（11/23 的本機交接紀錄，不在 repo）。
- 附件只能一張（第二張會回 409）。291 用的是標好 **1～5 步**的 Custom 設定圖（同一份紀錄）。新備註的 A 段只有 1～3 步，要另做一張標好 1～3 步的圖（**待辦**，還不存在）。
- 291 被退 2.1(a) 的原因：審查員停在預設的 OpenRouter 分頁，沒點最後的 Custom（同一份紀錄）。所以 A 段特別強調「最後一個 Custom」。
- 推播段、分享段只有在當版真的開了才放（2.5.19／2.3.1：備註要寫到每個功能，但不能寫沒有的功能）。
- 錯誤頁的「Use Mika on this device」要等 N09 做完才能寫。現在 iOS 連不上時只顯示一行錯誤加「重試」（platform-diff.md G9；BotWebSession.swift:1051），所以英文備註裡那句也標成條件段。

### 1.1 英文（貼 ASC 用）
```
IMPORTANT: No account is needed. AI replies need a model service; please use this App Review test service.

A. Local assistant (no server needed, ~2 minutes)
Test service (OpenAI-compatible, HTTPS)
API URL: [[REVIEW_API_URL]]
Model name: [[REVIEW_MODEL]]
API key: [[REVIEW_API_KEY]]
1. First launch: tap "[[BTN_GET_STARTED]]", then "Add provider". Scroll the provider tabs to the LAST one, "Custom". Not the default OpenRouter tab: the test key does not work there. (Skipped setup? Menu > Settings > Model.)
2. Enter the API URL as Base URL, the API key and the model name. Tap "Test and save", then "Agree and continue".
3. Type "Reply with OK" and tap Send. The reply streams in.
The attached image shows steps 1-3.

B. woowtechbot web workspace (optional, needs our review service)
woowtechbot is a self-hosted AI bot server. The app shows the chosen server's website and adds phone features (file upload, camera, microphone and approximate location when the site asks, downloads, share, QR pairing[, notifications]). The website cannot control the phone.
Review service address: [[REVIEW_SERVICE_URL]]
Review sign-in: [[REVIEW_SIGNIN_METHOD_AND_CODE]] (reusable during review)
4. Menu > "[[BTN_ADD_SERVICE]]" > "Enter address". Enter the address and the review code, check the address shown, tap "Open website".
5. Open the bot "[[REVIEW_BOT_NAME]]", send "Hello". A reply appears in the website.
6. Quit and reopen the app: same service and conversation.
[only if N09 is done] If the service is unreachable, the app shows its own error page with "Retry" and "Use Mika on this device".
[only if push is enabled] 7. Notifications: tap the bell in the workspace, allow, ask the bot something, lock the device. Its notification arrives; tapping it opens that conversation. Pushes carry only IDs; the device reads the text from the service.
[only if share-in is enabled] 8. Share into the app: in Photos or Safari tap Share > woowtech agent, then choose "Mika on this device" or the review service.

Other features
- Optional ChatGPT or OpenRouter sign-in: Settings > Model > Sign in with account.
- Attachments: + next to the message box > Camera, Photos or Files.
- Voice: hold the voice button; on-device recognition (or a provider speech model, Settings > Model > Speech to text) fills the box; nothing is sent until Send.
- Files: ask "Make a CSV of 3 fruits and prices"; the CSV (or HTML, PDF) is made on the device; tap its card to preview, save or share.
- Browser: Menu > Browser. Ask about a page in the bar under it. Web tasks ask before any payment; the app never pays.
- Hold an AI reply > "Report AI response" > a reason > "Submit report"; "Delete report" removes it.
- Settings > Memory & Data: view, delete or turn off memory.
- Settings > Advanced & other: optional network proxy (empty = direct) and MCP servers (your own).
- Settings > Task running: off by default; if on, the AI may change only the appearance.

Content safety
- Every reply request carries fixed safety rules.
- Any AI reply can be reported; reports go to our inbox.
- No user-to-user content in the local assistant.

Permissions (asked only when used)
Camera (photo attachments, QR pairing, a woowtechbot site you allow), Photos add-only (Save Image), Microphone and Speech Recognition (voice input, or a woowtechbot site you allow), Location (approximate, only for a woowtechbot site you allow; other pages are denied), Local network (only addresses you enter), Notifications (optional). No tracking, no advertising identifier.

About the app
- No WOOWTECH account, purchases, subscriptions or ads.
- Users bring their own AI service and key; requests go from the device to that service over HTTPS (HTTP only to this device), through the user's proxy if set. Keys stay in the Keychain.
- WOOWTECH servers contacted: the report inbox (assistant-relay.woowtech.io)[ and the push relay (botpush.woowtech.io), which gets only a push token and IDs]. woowtechbot servers are run by the user or their organization, not WOOWTECH.
- Version map: matches Google Play version [[PLAY_VERSION]].
```
12/27 第三輪（owner 12/27 透過 cluster1 轉達採用「(c)3 全照建議」）改了這幾處：
- 「Other features」加一行「Settings > Task running」：預設關，打開後 AI 只能改外觀（B4e）。按鈕名稱照本機分支的英文字串（settings.home.taskRun＝Task running），要在模擬器核對。
- Permissions：相機、麥克風的「a website you allow」改成「a woowtechbot site you allow」，因為上架版一般瀏覽器網頁一律拒絕相機麥克風（F4），只剩 woowtechbot 網站會問。位置那句沒改（F5 還沒在模擬器確認）。
- About：HTTP 說明改成「HTTP only to this device」，對應上架版只允許 127.0.0.1／localhost 的 HTTP（C3；Play e1606772 PlayTransportPolicy.kt:22）。「Local network (only addresses you enter)」保留：上架版仍會連區網上的 woowtechbot 服務和 HTTPS 模型服務。
- 被關掉的功能（Word 等格式、產生文件、中文朗讀、音訊混音、搜尋引擎選擇）原本就沒寫進備註，不用刪。
- 為了留在上限內，縮短了開頭 IMPORTANT 句、B 段第一句、Browser 行和 Version map 行，意思不變。

（第三輪當時的長度，已被下面第四輪取代）重算（python `len`）：整段含 `[[...]]` 佔位和 `[only if ...]` 標記 4,069 字元；拿掉 `[only if ...]` 標記（所有條件段都放進去）3,991 字元，在 4,000 內，只剩 9 字元。佔位換成真值後長度會再變，貼上前一定要重算。超過時依序刪：沒開的功能段（推播、分享、N09 錯誤頁），再刪「Other features」的 MCP 和 Voice 兩行。

12/27 第四輪（隱私清單與上架資料，照本機分支已做的 G5、B7、D8）改了這幾處：
- B 段的手機功能加「approximate location」：woowtechbot 網站要位置時，先在 App 裡問（「網站要求使用位置」），同意後才問系統，只給粗略位置（G5，7fd47eac4）。
- Permissions 的位置那句改成「approximate, only for a woowtechbot site you allow; other pages are denied」：一般瀏覽器和網頁工作一律拒絕（F5）。跟 App 的 NSLocationWhenInUseUsageDescription（第 2.1 節）同一個意思。
- Other features 加「Files」一行：上架版建檔工具是 Play 的 create_document（CSV、HTML、PDF，D8，d3608dc6e），檔案在裝置上產生、點卡片預覽／儲存／分享。範例句「Make a CSV of 3 fruits and prices」要在模擬器用審查模型實測，確認真的會產出 CSV 檔卡片。
- MCP 那行併成「Settings > Advanced & other: optional network proxy (empty = direct) and MCP servers (your own)」：網路代理（B7）在「設定 › 進階與其他 › 網路代理」，預設空＝直連。按鈕名稱照本機分支英文字串（settings.advanced.title＝Advanced & other、settings.netProxy.title＝Network proxy）。
- About 的連線說明加「through the user's proxy if set」。
- 為了留在上限內：開頭句、步驟 2（拿掉「read the consent screen」，畫面上仍會出現同意頁）、B 段第一句、推播段、帳號登入行、Content safety 兩行、About 兩行都縮短；拿掉推播段「previews are off 時顯示 WOOWTECH Bot」的括號（1.2 中文對照仍保留這個說明，審查員看到的標題可能是機器人名稱）。

重算（python `len`，第四輪）：整段含 `[[...]]` 佔位和 `[only if ...]` 標記 4,064 字元；拿掉 `[only if ...]` 標記（所有條件段都放進去）3,986 字元，在 4,000 內，剩 14 字元。佔位換成真值後長度會再變，貼上前一定要重算。超過時依序刪：沒開的功能段（推播、分享、N09 錯誤頁），再刪「Other features」的 Voice 行和 Files 行的範例句。

12/27 第五輪（C6 服務商語音、F2 問這一頁，上架版照 Play 打開；本機已改、未編譯）改了這幾處：
- Voice 行加「(or a provider speech model, Settings > Model > Speech to text)」：上架版的「語音轉文字」可以改選使用者自己服務商的語音模型（C6）；預設仍是裝置上辨識。審查用的測試服務多半沒有語音模型，所以只寫位置、不寫步驟。按鈕名稱照本機分支英文字串（voice.choice.title＝Speech to text），要在模擬器核對。
- Browser 行加「Ask about a page in the bar under it.」：網頁下面的「問問渥屋助理…」輸入列（F2，英文 browser.ask.hint＝Ask woowtech agent, or have it do something on this page…）；它取代原本網頁下方的「研究此網站」「操作」按鈕（Q12）。
- Permissions 的麥克風改成「voice input」（拿掉 on-device），因為選了服務商語音時錄音會送到使用者的服務商。
- 為了留在上限內：A 段標題「about 2 minutes」→「~2 minutes」、推播段縮短、檢舉行改成「Hold an AI reply > … > a reason > …」、帳號登入行改成「Optional ChatGPT or OpenRouter sign-in」、步驟 6 改成「Quit and reopen the app: same service and conversation.」、About 的「iOS Keychain」→「Keychain」。

重算（python `len`，第五輪）：整段含 `[[...]]` 佔位和 `[only if ...]` 標記 4,071 字元；拿掉 `[only if ...]` 標記（所有條件段都放進去）3,993 字元，在 4,000 內，只剩 7 字元。佔位換成真值後長度會再變，貼上前一定要重算。超過時依序刪：沒開的功能段（推播、分享、N09 錯誤頁），再刪 Voice 行括號裡的服務商語音說明、Files 行的範例句。

### 1.2 中文對照（給 owner 看，不貼 ASC）
- 開頭：App 不用帳號就能用；要有 AI 回覆，需要一個模型服務，請用審查專用的測試服務。
- A 本機助理：第一次開啟按「開始」→「新增服務商」→ 分頁滑到**最後一個「Custom」**（不要用預設的 OpenRouter）→ 填網址、金鑰、模型 →「測試並儲存」→ 同意 → 送出「Reply with OK」，看到回覆串流出來。
- B 網站工作區（選做）：woowtechbot 是使用者自架的 AI 機器人伺服器。App 用獨立的網站設定檔顯示那個網站本身，再補上手機功能（上傳、網站要求時的相機、麥克風和大略位置、下載、分享、QR 配對）；網站不能操作手機。流程：選單 → 新增服務 → 輸入網址 → 填審查網址和審查碼 → 核對網址 → 開啟網站 → 打開示範機器人、送出 Hello → 關掉 App 再開，會回到同一個服務、同一段對話。（N09 做完才寫）連不上時出現 App 自己的錯誤頁，有「重試」和「改用這台裝置的 Mika」。
- 推播（有開才寫）：按鈴鐺 → 允許通知 → 問機器人 → 鎖定畫面 → 收到機器人的通知，點下去開到那段對話。中繼只放固定的「WOOWTECH Bot」提示文字；通知擴充元件讀得到資料時，標題會換成機器人名稱和回覆開頭（woowtechbot-ios-push-contract.md:116、:140-151），所以審查員看到的不一定是「WOOWTECH Bot」。推播只帶代號，文字是裝置自己向服務讀的。
- 分享進來（有開才寫）：在「照片」或 Safari 按分享 → 渥屋助理 → 選「這台裝置的 Mika」或審查服務。
- 其他：ChatGPT／OpenRouter 帳號登入（選用）、附件、語音（預設裝置上辨識；也可在「設定 › 模型 › 語音轉文字」改選自己服務商的語音模型）、建檔（請助理「做一份 3 種水果和價格的 CSV」，CSV／HTML／PDF 都在裝置上產生，點檔案卡片預覽、儲存或分享）、瀏覽器（網頁下面的輸入列可以「問這一頁」；付款步驟一定先問）、檢舉 AI 回覆、記憶與資料、「設定 › 進階與其他」（網路代理選填、留空＝直連；MCP 伺服器要自備）、「設定 › 任務執行」（允許助手改自己的設定，預設關，打開也只能改外觀）。
- 權限：只在用到時才問；麥克風用在語音輸入（選了服務商語音時錄音會送到使用者的服務商）；相機、麥克風除了 App 自己用，只給使用者允許的 woowtechbot 網站（一般網頁一律拒絕）；位置只有大略位置、只給使用者在 App 裡允許的 woowtechbot 網站，一般網頁和網頁工作一律拒絕；不追蹤、不用廣告識別碼。
- 關於：沒有渥屋帳號、沒有內購和廣告；金鑰放在鑰匙圈；模型服務走 HTTPS，HTTP 只能連這台裝置自己；有設網路代理時經過使用者自己的代理。渥屋的伺服器只有檢舉收件（推播上線後再加推播中繼）。最後附 iOS 對應 Play 的版號。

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

### 2.1a 12/27 新功能（粗略位置、網路代理、建檔 CSV、服務商語音、問這一頁）：照 S1 都不新增類別

判斷依據（Apple「App 隱私權詳細資訊」頁的定義，https://developer.apple.com/app-store/app-privacy-details/ ；這台離線，沒上網重查原文，以下是該頁既有的定義）：
- 「收集」＝把資料傳出裝置，而且**你（開發者）或你的第三方合作夥伴**能在即時處理該請求所需的時間之後還存取得到。
- 「第三方合作夥伴」＝你加進 App 的分析工具、廣告網路、第三方 SDK 或其他外部廠商的程式碼。
- 「粗略位置」＝解析度低於小數點後三位經緯度的位置，例如 iOS 的「大略位置」；「精確位置」＝三位以上。

| 功能 | 資料去哪 | 照 Apple 定義 | 答案 | 出處 |
|---|---|---|---|---|
| woowtechbot 網站要位置（G5） | 只交給所選 woowtechbot 服務的網站：先在 App 裡問、同意後才問系統（使用 App 期間）；CoreLocation 用 kCLLocationAccuracyReduced 取一次（約 5 公里，等同沒開「精確位置」），所以就算給了也是「粗略位置」；一般瀏覽器和網頁工作一律拒絕（F5）。App 不存座標、不寫日誌、不送渥屋 | 收到位置的是該服務的維運者。照 S1，woowtechbot 服務由使用者或其組織架設、不是渥屋；它也不是「你加進 App 的程式碼」，所以不算開發者或第三方合作夥伴收集。跟同一個網站收到的對話、照片、相機麥克風內容一樣（2.1 已照 S1 不申報），位置要跟它們一起判斷，不能只單獨申報位置 | **不申報**。Sources/App/PrivacyInfo.xcprivacy 的 NSPrivacyCollectedDataTypes 不加位置（檔內註解寫了理由） | BotWebGeolocation.swift；WebGeolocationScripts.swift；platform-diff.md G5、F5；Play 政策句 privacy-play.ts:16（e1606772）「大略位置交給所選網站，網站可能傳送或保存它」 |
| 網路代理（B7） | 模型、模型清單、帳號登入、語音轉文字（服務商語音，12/27 第五輪起上架版打開）、MCP、內建瀏覽器和 woowtechbot 網頁的連線，經過使用者自己填的代理；代理位址和帳密只存在這台裝置的鑰匙圈。woowtechbot 原生連線、推播、AI 回覆檢舉不走代理 | 代理由使用者自己指定，渥屋看不到、也不是 App 裡的第三方程式碼 | **不申報** | NetworkProxy.swift；NetProxySettings.swift；platform-diff.md B7；Play privacy-play.ts:25 |
| 服務商語音（C6，12/27 第五輪打開） | 使用者在「語音轉文字」自己選了服務商的語音模型、看過只列錄音的同意畫面之後，每次按住說話的錄音（最長 60 秒、不到半秒不送）以 WAV 傳給該服務商轉文字；選的時候先送 1 秒無聲測試音訊。錄音只在記憶體、App 不存；預設仍是裝置上辨識 | 收到錄音的是使用者自己設定、自己付費的模型服務（自帶 API Key），不是渥屋、也不是 App 裡的第三方 SDK；跟對話送到自選模型服務（2.1）同一類 | **不申報**（Audio Data 不勾） | ConfiguredProviderSpeech.swift；CandidateSpeechRouter.swift；VoiceSettingsView.swift:129-137（同意畫面）；Play VoiceInput.kt（e1606772）；privacy-ios.ts「服務商的語音模型」段（relay 08dbed1aa） |
| 問這一頁（F2，12/27 第五輪打開） | 使用者在網頁下的輸入列送出問題時，把這頁的網址、標題、選取的文字和問題傳給自選模型服務；接著像網頁任務一樣讀這一頁（文字、按鈕欄位名稱；不送截圖、Cookie、密碼、欄位內容）。訊息存在對話裡 | 同上，收件者是使用者自選的模型服務 | **不申報** | BrowserPageAskState.swift；AssistantBrowser/BrowserPageAsk.swift；Play BrowserScreen.kt（e1606772）；privacy-ios.ts「問這一頁」段（relay 08dbed1aa） |
| 建檔 create_document（CSV、HTML、PDF，D8）、執行過程頁與匯出用量記錄（D10） | 都在裝置上產生、存在 App 裡；只有使用者按「存到檔案」或「分享」才離開 App，去使用者選的位置或 App。執行記錄不納入 iCloud／電腦備份（4ce5e0a9a），像 API Key 的字串記成 ***（3c346987a） | 沒有傳給渥屋或合作夥伴；使用者自己分享出去的不算 App 收集 | **不申報** | CreateDocument.swift；ChatFileCreation.swift；RunTimeline.swift；platform-diff.md D8、D10 |

**ASC「App 隱私權」照這個順序點（現在這版，推播和分享擴充都還沒開）**：
1. Data Collection →「Yes, we collect data from this app」。
2. 資料類型只勾 **User Content › Other User Content**。**Location 底下的 Precise Location、Coarse Location 都不要勾**；Identifiers、Usage Data、Diagnostics 也都不勾（推播上線後照 2.2 再加）。
3. Other User Content → 用途只勾「App Functionality」→「Is it linked to the user's identity?」選 No →「Used for tracking?」選 No。
4. 存檔後畫面上應該只有「Data Not Linked to You: User Content」一欄。

**什麼時候要改成申報粗略位置**（三個條件同時成立）：
- 有渥屋自己維運的 woowtechbot 服務（例如 puhsu、evergreen 這類代管）會被 App 使用者連到（＝S2），而且
- 那個服務的網站會把位置傳回伺服器，而且
- 伺服器保存超過「回答那一次請求」所需的時間（網站程式不在這個 repo，沒查）。
成立時：ASC 勾 **Location › Coarse Location**，用途「App Functionality」，woowtechbot 要登入才能用，所以「linked to the user's identity」選 **Yes**，追蹤選 No；App 的 PrivacyInfo.xcprivacy 同時加一筆 `NSPrivacyCollectedDataTypeCoarseLocation`（Linked true、Tracking false、Purpose AppFunctionality）。S2 其他要一起加的見 2.4。
- 審查專用的 PaaS 實例雖然是渥屋開的，但只放 Apple 的測試帳號和示範機器人，不是使用者資料，不改上面的答案（這是判斷，送審前請 owner 確認）。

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
- S2 至少要加申報：電子信箱、使用者 ID、對話／照片／音訊內容，加上粗略位置（G5 12/27 已開，條件見 2.1a），而且都連結身分（frag/60-bot.html:70）。

## 3. 隱私頁要改的段落

> 12/27 深夜狀態：3.0 和 3.3 已寫進隱私頁源碼分支 relay/ios-privacy-on-play-20261207（d72d99956：OpenRouter 與功能關閉；de853ca0b：網路代理、建檔 PDF／HTML／CSV、位置、執行記錄；7cdc6b1ce：執行記錄不納入備份；08dbed1aa：服務商語音（C6）與問這一頁（F2）），都在本機、未推送、未部署，生效日期沒改。3.1（推播）、3.2（分享擴充）功能還沒開，仍只是草稿。下面 3.3 的中英文草稿是寫頁面前的草稿，**正式文字以 privacy-ios.ts 為準**（兩者不一樣的地方在各條後面註明）。

檔案：隱私頁源碼的 `tools/woowtech-relay-worker/src/privacy-ios.ts`（4b9e356b＝線上 Worker 4d5a6d56；本機分支現在 HEAD 08dbed1aa）。這份源碼目前只在本機分支，還沒推上 GitHub（推送要 owner 同意）。
改之前確認線上最後一次部署仍是 4d5a6d56（frag/55-privacy.html:57）；改完同步更新 test/smoke.mjs 釘住的句子。部署要 owner 同意。

### 3.0 現在就缺：OpenRouter 帳號登入

> 12/27 晚：已在隱私頁源碼分支 relay/ios-privacy-on-play-20261207 本機改好（d72d99956），未推送、未部署；要等對齊版上架當天才部署，並用 set-effective-date.py 改生效日期。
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

> 12/27 晚：已在隱私頁源碼分支 relay/ios-privacy-on-play-20261207 本機改好（d72d99956；B7、D8、D10、F5、G5 在 de853ca0b，執行記錄備份在 7cdc6b1ce），未推送、未部署；要等對齊版上架當天才部署，並用 set-effective-date.py 改生效日期。
12/27 owner 12/27 透過 cluster1 轉達採用「(c)3 全照建議」之後，privacy-ios.ts（4b9e356b）裡跟被關掉或改掉的功能有關的段落（行號是中文／英文；只讀查到，沒改檔）：
- 區網 HTTP（C3，上架版已關）：:22／:63 MCP「本機或區域網路上的 HTTP 端點須先勾選『允許本機／區域網路 HTTP』」、:26／:67 「只有這台裝置或區域網路上的位址可以使用 HTTP」和「連到區域網路上其他裝置的 HTTP 連線沒有加密」，改成只有這台裝置（127.0.0.1、localhost）可以用 HTTP；smoke.mjs 釘住的「允許本機／區域網路 HTTP」（約 :87-88、:140-146）一起改。:35／:76「把模型服務、MCP 伺服器設在區域網路上時，App 可能連線到該裝置」仍成立（HTTPS），保留。
- 助理建立的檔案（D9，上架版只剩 PDF）：:12／:53 和 :41／:82 的「PDF、Word、Excel、PowerPoint 或 ZIP」改成只有 PDF。12/27 第四輪補：D8 之後上架版是 Play 的 create_document，格式是 **PDF、HTML、CSV**。d72d99956 的 :42／:83 只寫「請助理做 PDF 檔」，要改成「PDF、HTML 網頁或 CSV 表格」；資料流不變（模型寫內容、App 在裝置上產檔、只回傳檔名格式大小）。**de853ca0b 已改**（「裝置上的資料」和「助理建立的檔案」兩段）。
- 搜尋引擎（F3，上架版一律 Google）：:15／:56「您為內建瀏覽器選用的搜尋引擎網址」、:27／:68「預設為 Google，可改為 Bing、DuckDuckGo 或您自訂的 HTTPS 搜尋網址」、:31／:72「預設會在您選擇的搜尋引擎搜尋」，改成固定 Google。
- 一般瀏覽器網頁的相機麥克風（F4，上架版一律拒絕）：:29／:70「網站要直接使用相機或麥克風，只有在您同意後才能使用」改成一般內建瀏覽器不讓網頁使用相機或麥克風；:32／:73 相機段的「或允許網站使用時」（英文 “or allow a website to use it”）改成只講 woowtechbot 網站。woowtechbot 網站的段落（:37／:78）不變。
- 中文朗讀、本機音訊混音、訊息「產生文件」：隱私頁沒有提到（grep 朗讀、混音、WAV 都 0 次），不用改。
- 允許助手改自己的設定（B4e）：只改裝置上的外觀，沒有新的資料流向；Play 的 privacy-play.ts 也沒寫（grep 沒查到），建議不加。
- App 本身的權限說明（Info-Release.plist 的 NSCameraUsageDescription、NSMicrophoneUsageDescription 和三份 InfoPlist.strings）也還寫著「或允許網站使用相機／麥克風時」，要一起改；這是 App 端，不在隱私頁，見 platform-diff.md F4。
- 位置：Play 只給粗略位置（privacy-play.ts:16）。12/27 起 iOS 也照 Play（G5、F5，7fd47eac4）：只有所選 woowtechbot 服務的網站、先在 App 裡同意、再過系統權限，只給粗略位置；一般瀏覽器和網頁工作一律拒絕。App 端的 NSLocationWhenInUseUsageDescription（Release、Debug 兩份 plist 和三份 InfoPlist.strings）12/27 第四輪已改（本機、未建置）。隱私頁 d72d99956 的 :36／:78 還寫「網站可能透過 iOS 與 WebKit 請求定位授權…獲准的網站可收到位置資料」（任何網站），要改成照 privacy-play.ts:16 的寫法。中文草稿：
  > 只有您所選 woowtechbot 服務的網站可以請求位置：App 會先顯示「網站要求使用位置」，您允許後才請求 iOS「使用 App 期間」的位置權限。App 只取一次大略位置（約數公里，和 iOS 未開啟「精確位置」時相同），不使用精確或背景位置；大略位置交給該網站，網站可能傳送或保存它。App 不另建座標資料庫或座標日誌；網站位置的決定只保留在目前頁面的記憶體，不寫入永久授權；換頁、離開畫面或切到背景時，進行中的位置請求會取消。一般內建瀏覽器和助理的網頁工作一律不提供位置。
  English draft:
  > Only the website of the woowtechbot service you selected can request location: the app first asks "Website location request", and only if you allow it requests iOS While Using the App location permission. The app reads your approximate location once (a few kilometres, the same as with Precise Location off in iOS) and never uses precise or background location. The approximate location is made available to that website, which may transmit or retain it. The app keeps no coordinate database or log; the site decision stays in the current page's memory, not in a permanent permission store, and a pending request is cancelled when you navigate, leave the screen or put the app in the background. The in-app browser and the assistant's web tasks never get your location.
  **de853ca0b 已寫**（「woowtechbot 網站的位置」段，和一般網頁一律拒絕那句）。和草稿不同：正式文字照程式寫明只有選中、顯示在畫面上的服務自己的 HTTPS 網址、目前頁面才會問；其他網站的框架和未選中的服務一律拒絕、不問；沒寫「約數公里」。
- 網路代理（B7，12/27 本機已加）：隱私頁 d72d99956 沒提到（grep「代理」「proxy」0 次）。照 privacy-play.ts:25 在「其他由您啟動的傳送」加一句。iOS 的套用範圍：模型、模型清單、帳號登入、語音轉文字、MCP、內建瀏覽器和 woowtechbot 網頁；woowtechbot 原生連線、推播和 AI 回覆檢舉不走代理（platform-diff.md B7）。中文草稿：
  > 若您在「設定 › 進階與其他 › 網路代理」填寫代理位址，模型服務、模型清單、帳號登入、語音轉文字、MCP 伺服器、內建瀏覽器與 woowtechbot 網站的連線會經過您指定的代理伺服器；這台裝置和區域網路上的位址照舊直連。代理位址（含您填的帳號密碼）加密保存在這台裝置的鑰匙圈，不會傳給渥屋科技。AI 回覆檢舉和 woowtechbot 通知不經過代理。
  English draft:
  > If you enter a proxy under Settings › Advanced & other › Network proxy, connections to model services, model lists, account sign-in, speech-to-text, MCP servers, the in-app browser and woowtechbot websites go through the proxy you chose; addresses on this device and your local network stay direct. The proxy address, including any user name and password you enter, is stored encrypted in this device's Keychain and is not sent to WOOWTECH. AI response reports and woowtechbot notifications do not use the proxy.
  **de853ca0b 已寫**（「其他由您啟動的傳送」後的「網路代理」段，鑰匙圈、重裝殘留、刪除資料三段也補了）。和草稿不同：①當時沒寫語音轉文字，因為上架版服務商語音（WoowFeatureProviderSpeech）是關的；12/27 第五輪打開後，08dbed1aa 已在代理段補上「服務商的語音模型」；②照程式寫明例外：https:// 代理不用、帶帳密的 SOCKS 不用於網頁、登入畫面不走、woowtechbot 原生連線（通知、預覽）和 AI 回覆檢舉不走；網頁連線只有 localhost 和 .local／.lan／.home.arpa／.internal 直連，用 IP 開的區網網站也走代理；③鑰匙圈寫「僅限此裝置」，沒寫「加密保存」。
- 執行記錄（D10）：de853ca0b 新增「執行記錄」一段（存什麼、只在本機、最新 30 筆、刪對話一起刪、分支還在用就保留、「全部清除」不清），另寫「匯出用量記錄」的 JSONL 只有時間、結局、模型、呼叫次數和 Token。App 端 4ce5e0a9a 把執行記錄資料夾設成不納入 iCloud／電腦備份（Play 整個 App allowBackup="false"），7cdc6b1ce 把頁面改成「不納入備份」；3c346987a 照 Play 的 Redactor 把像 API Key 的字串記成 ***（頁面寫的「您這次的要求（最多 2,000 字）」仍成立，沒另外寫）。Play 的隱私頁沒寫執行記錄。
- 服務商語音（C6）與問這一頁（F2）：Play 上架版兩個都有（VoiceInput.kt、BrowserScreen.kt；privacy-play.ts:10、:13 的「您選擇的語音服務」和「針對目前頁面提問」），12/27 第五輪上架版照 Play 打開。**08dbed1aa 已寫**：中英文各加「服務商的語音模型（選用）」和「問這一頁」兩段（段落數對稱）；「同意畫面」段尾和權限段原本說錄音不傳出去的兩句，改成只講裝置上辨識；代理段補「服務商的語音模型」。smoke.mjs 釘住新句子，也擋掉舊句子。「研究此網站」「操作」那段沒刪：程式還在，只是問這一頁打開後網頁下方不再顯示（Q12），要不要從頁面拿掉等 owner 決定（platform-diff.md F1 ⑥）。
- 自主模式（B4a）：Play 的隱私頁沒寫，照做不加；網頁任務段「花錢的步驟每次都要你同意、付款由你自己完成」在自主模式下照樣成立。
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
