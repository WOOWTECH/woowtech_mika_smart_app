# App 與 woowtechbot 網站的約定（v0.2 草稿）

- 日期：2026-12-27（台北）
- 狀態：**草稿**。App 這邊單方面整理，網站線還沒看過、還沒同意。網站線同意、雙方都簽可後才改成 v1.0。
- 維護：App 同事。網站的修改由網站線做。要改這份約定的流程見第 4 節。
- 適用：Android 直裝版（套件 `io.woowtech.agent`）和 Google Play 版的「網站模式」。iOS 等 Android 驗收後照同一份跟上（owner 12/25 決定）。
- 程式基準：直裝預覽 woow.38＝commit `7beac37b`。Play .10＝commit `e1606772`，有差異的地方另外寫。正式直裝 woow.36 還沒有網站模式，不適用。
- 檔案位置寫法：一律是 repo 根目錄起算的相對路徑，行號以 `7beac37b` 為準（用 `git show 7beac37b:<路徑>` 讀）。同一格裡接著寫的 `:行號` 指同一個檔案。標了 `e1606772` 的才是 Play .10 的行號。
- 驗收：這份文件是讀程式整理的。**沒有建置、沒有跑模擬器、沒有碰手機**。下面每一條除非另外寫了先前紀錄，一律「未驗收」。

## 0. 用詞

| 詞 | 意思 |
|---|---|
| 服務 | 一個 woowtechbot 實體（PaaS、Home Assistant add-on、Podman 三種部署都算）。App 裡一筆服務＝一個網址＋一個獨立的 WebView 設定檔。 |
| 服務網址 | 只有 `https://主機[:埠]`，沒有路徑、查詢、#。App 叫它 origin。 |
| 網站模式 | App 用 WebView 直接開服務的網站，不是原生畫面。 |
| 網站登入 | 使用者在 WebView 裡的網站登入（cookie）。通知、預覽都靠它。 |
| 原生連線 | 只有直裝版才有的另一套連線（`BotNativeActivity`）。和網站登入是兩個身分。 |
| 注入腳本 | App 放進網頁的固定 JavaScript，只有 `app/src/main/assets/woowtechbot/` 裡那四支，不會臨時組字串去執行網站給的東西。 |

## 1. 大原則（雙方都要遵守）

1. **woowtechbot 不叫手機做事**（owner 12/25 決定）。App 不給網頁任何「呼叫手機工具」的介面。網頁要手機能力，只能走瀏覽器標準入口（選檔、相機、位置、下載、`navigator.share`），每一次都由 App 跳確認或系統權限。
2. App 不把任何登入憑證、權杖、推播 token 交給網頁，也不改寫網頁 HTML、不當代理。
3. 推播只帶代號，不帶名稱、內容、網址。
4. 頂層網頁只能是使用者選的那個服務網址。
5. 每個服務一個獨立設定檔；同一個網址的兩個帳號也分開。
6. 網站可以依賴的，只有本文件「已實作」那些。沒寫的行為可能隨時改。

---

## 2. 已實作（App 現在就這樣做，網站可以依賴）

每一條的狀態都是「已實作」，後面附檔案:行號。驗收一律「未驗收（本次未跑）」，有先前紀錄的另外寫。

### 2.1 服務網址與連線規則

| 規則 | 狀態 | 位置 |
|---|---|---|
| 服務網址只收 `https`，或使用者對區網服務勾了「信任區域網路 HTTP」才收 `http` | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotOrigin.kt:18-38` |
| 區網 HTTP 只限：`.local` 名稱、私有位址（10.x、172.16–31.x、192.168.x）、IPv6 fc／fd 開頭 | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotOrigin.kt:40-48` |
| 一律拒絕：localhost、127.x、::1、0.0.0.0、169.254.x、fe80:、::ffff:、帶帳密、帶查詢、帶 #、有路徑 | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotOrigin.kt:25-32` |
| 網址最長 2048 字 | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotOrigin.kt:15` |
| 新增服務畫面的「信任區域網路 HTTP」勾選框 | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotServicesActivity.kt:221-225`、`app/src/main/java/com/wangzan101/mika/woowbot/BotServiceRegistry.kt:34-38` |
| **Play 版只收 HTTPS**：區網 HTTP 選項不存在；系統網路設定也禁止明文（只留 localhost／127.0.0.1 給 App 自己的本機回呼，服務網址本來就拒絕這兩個） | 已實作（Play .10） | `e1606772` 的 `app/src/main/java/com/wangzan101/mika/woowbot/BotServiceRegistry.kt:38-40`、`app/src/woowtech/res/xml/network_security_config.xml:3-10` |
| 直裝版系統層允許明文（給使用者自架模型用），網站模式靠上面 BotOrigin 擋 | 已實作 | `app/src/main/res/xml/network_security_config.xml:8` |
| 不允許混合內容（HTTPS 頁不能載 HTTP 資源） | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotServiceActivity.kt:669` |
| 不接受第三方 cookie | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotServiceActivity.kt:677` |
| 頂層頁只准服務網址；子資源（圖片、腳本、字型）只要是 HTTPS 就放行，否則回 403 | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotServiceActivity.kt:699-712` |
| 憑證錯誤一律取消，沒有「繼續前往」 | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotServiceActivity.kt:770-771` |
| HTTP Basic 認證（瀏覽器帳密框）一律取消 | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotServiceActivity.kt:773` |
| 不開新視窗、`window.open` 自動開窗關閉 | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotServiceActivity.kt:670-671` |
| 需要 WebView 支援多設定檔（MULTI_PROFILE），不支援就不開 | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotServiceActivity.kt:218`、`:636`、`:893` |

**網站要注意**：網站自己的 API、WebSocket、靜態檔都要和頁面同一個服務網址，或至少是 HTTPS。區網 HTTP 部署在 Play 版完全不能用。

### 2.2 配對網址

| 規則 | 狀態 | 位置 |
|---|---|---|
| 收 `https://<服務網址>/pair#code=<代碼>`：路徑一定是 `/pair`，不能有查詢 | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotPairingQr.kt:9-18` |
| 收 `openmausbot://pair?address=<服務網址>&code=<代碼>[&name=<名稱，App 不用>]`，App 轉成上面那種 https 網址再開 | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotPairingQr.kt:25-36` |
| 代碼格式 `[A-Za-z0-9_-]{6,256}`；`omb_pair_` 開頭的（原生配對憑證）不當網頁代碼 | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotPairingQr.kt:38-40` |
| `address` 一定要等於使用者正在加的那個服務網址 | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotPairingQr.kt:34`、`app/src/main/java/com/wangzan101/mika/woowbot/BotWebPairing.kt:13-31` |
| `name` 可以帶，但 App **不拿來顯示也不存**：只檢查鍵沒重複、長度 1–128 字、沒有控制字元，之後就丟掉，轉出的 https 網址不含 `name` | 已實作（直裝 .38） | `app/src/main/java/com/wangzan101/mika/woowbot/BotPairingQr.kt:29-35`（`:29` 鍵集合、`:31` 長度與字元、`:35` 只回 `/pair#code=`） |
| 配對網址只在記憶體裡交一次就丟；開過 `/pair` 的頁面不會被還原到返回紀錄 | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotWebPairing.kt:10-11`、`:35-49` |

**和 Play 的差異**：Play .10 的 `openmausbot://` 只收 `address`＋`code` 兩個鍵，**帶 `name` 會被當成無效 QR**；也沒擋 `omb_pair_` 開頭（`e1606772` 的 `app/src/main/java/com/wangzan101/mika/woowbot/BotPairingQr.kt:24-36`）。這是 App 這邊的不一致，App 自己修（見第 5 節）。

**網站要注意**：網站產生給手機掃的 QR，請維持上面兩種格式之一。代碼放在 `#` 後面，不要放查詢參數（App 會拒絕）。

### 2.3 網站裡的連結與外部網址

| 規則 | 狀態 | 位置 |
|---|---|---|
| 同一服務網址內的跳轉照常 | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotServiceActivity.kt:694` |
| 外部 HTTPS 連結：使用者有點擊才算，App 先跳確認框，按「開啟」才交給外部瀏覽器 | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotServiceActivity.kt:695`、`:430-438`、`:916-933` |
| 外部網址只收 https、要有主機、不能帶帳密、最長 2048 字 | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotServiceActivity.kt:1102-1105` |
| 沒有點擊的自動跳到外站、或非 https：擋下並顯示「已擋下」提示 | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotServiceActivity.kt:696` |
| 換頁、換服務、App 進背景時，還沒按的確認框作廢 | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotServiceActivity.kt:215-217`、`:718`、`:723-724` |

**網站要注意**：OAuth 或 email 連結如果會離開服務網址，在 App 裡會被當外站送去外部瀏覽器，登入狀態不會回到 App（`docs-woowtech/woowtechbot/INTEGRATION.md` 也寫了未驗收）。網站登入請盡量在服務網址內完成。

### 2.4 下載

| 規則 | 狀態 | 位置 |
|---|---|---|
| 收三種：服務自己的 HTTP(S) 檔、網頁自己做的 `blob:`、`data:` 網址 | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotServiceActivity.kt:472-490` |
| 別的網站的 HTTPS 檔：先跳確認框，寫出主機名 | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotServiceActivity.kt:486-487`、`:421-429` |
| 只在使用者 60 秒內摸過頁面才收（TalkBack 等輔助功能例外） | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotDownloads.kt:41-50` |
| 上限：直接下載和 blob 2 GiB、`data:` 32 MiB；一次只下載一個 | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotDownloads.kt:36-43`、`app/src/main/java/com/wangzan101/mika/woowbot/BotServiceActivity.kt:476-477` |
| 下載服務自己的檔案時帶 `Origin: <服務網址>` 和該設定檔的 cookie；外站檔案不帶 cookie；最多跟 5 次轉址 | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotWebTransfers.kt:28-46` |
| 檔名優先用網頁 `<a download="…">`，其次 `Content-Disposition` | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotServiceActivity.kt:515-516` |
| 注入腳本 `workspace-downloads.js` 會包住 `URL.createObjectURL`／`revokeObjectURL`，被撤銷的 blob 多留 60 秒讓 App 讀 | 已實作 | `app/src/main/assets/woowtechbot/workspace-downloads.js:6-26`、`app/src/main/java/com/wangzan101/mika/woowbot/BotServiceActivity.kt:681-683` |

**網站要注意**：下載請用一般 `<a download>`、同源網址或 blob。不要靠新視窗或 `window.open`（被關掉）。網站如果自己也改寫 `URL.createObjectURL`，要先跟 App 說。

### 2.5 選檔

| 規則 | 狀態 | 位置 |
|---|---|---|
| `<input type=file>` 用系統文件選擇器，只回 `content://`，最多 16 個 | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotServiceActivity.kt:800-850`、`:170` |
| `accept` 只認 `類型/子類型` 寫法，最多 16 個 | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotServiceActivity.kt:839` |

### 2.6 相機與麥克風（`getUserMedia`）

| 規則 | 狀態 | 位置 |
|---|---|---|
| 只限 HTTPS、只限目前服務網址；區網 HTTP 服務一律拒絕 | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotWebMediaPermissions.kt:42-49` |
| 先跳 App 自己的確認框（寫出服務網址），再跳系統權限 | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotWebMediaPermissions.kt:52-78` |
| 系統權限回來後再確認一次使用者還在同一頁 | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotWebMediaPermissions.kt:81-125` |
| 一次只處理一個請求；換頁就作廢；不跨頁保留 | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotWebMediaPermissions.kt:43`、`:135-144` |
| 媒體播放要使用者手勢 | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotServiceActivity.kt:673` |

先前紀錄：App 原生對話頁的「相機」按鈕在沒授權時可能閃退（Play .10、直裝 woow.36、.38 都有），App 端在修，未合併、未驗收。這是 App 自己的畫面，不是網站的 `getUserMedia`。

### 2.7 位置（`navigator.geolocation`）

| 規則 | 狀態 | 位置 |
|---|---|---|
| 只限 HTTPS、只限目前服務網址；區網 HTTP 拒絕 | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotWebGeolocationPermissions.kt:26-33` |
| App 先問、再跳系統權限；60 秒逾時 | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotWebGeolocationPermissions.kt:34-59`、`:93` |
| **只給大概位置**（有精確位置權限時反而不給，避免不小心送出精確位置） | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotWebGeolocationAndroid.kt:27-28`、`:64-71` |
| 不記住授權（每次頁面都重問）；換頁、進背景就取消 | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotWebGeolocationAndroid.kt:71`、`app/src/main/java/com/wangzan101/mika/woowbot/BotWebGeolocationPermissions.kt:72-75` |

**網站要注意**：精度只有大概（約幾百公尺到幾公里）。網站不要假設拿得到精確位置。

### 2.8 網頁叫「分享出去」（`navigator.share`）

App 在服務網頁補一個 `navigator.share`／`navigator.canShare`（Android WebView 本身沒有）。網站照標準 Web Share API 呼叫就好，不用知道底下的訊息格式。

| 規則 | 狀態 | 位置 |
|---|---|---|
| 只在頂層頁、安全環境（HTTPS）、瀏覽器本身沒有 `navigator.share` 時補上 | 已實作 | `app/src/main/assets/woowtechbot/web-share.js:4-7` |
| 只對目前服務網址開放 | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotWebShareBridge.kt:309-317` |
| 要使用者手勢（`navigator.userActivation.isActive`）；頁面看不見時拒絕 | 已實作 | `app/src/main/assets/woowtechbot/web-share.js:110-117` |
| 可分享：`title`（≤1024 位元組）、`text`（≤8192）、`url`（只收 https、≤2048）、`files`（最多 4 個，單檔 ≤2 MiB，合計 ≤4 MiB） | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotWebSharePolicy.kt:9-17`、`:28-44`、`app/src/main/assets/woowtechbot/web-share.js:8-58` |
| 檔案類型只收：png、jpeg、pdf、txt、csv；副檔名要對；檔名不能以 `.` 開頭、不能有 `/ \ :` | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotWebSharePolicy.kt:16-17`、`:32-36` |
| 文字裡有控制字元或文字方向覆寫字元就拒絕 | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotWebSharePolicy.kt:24-27` |
| 最後一定跳 App 原生確認框（標題寫服務網址、內容預覽），按了才開系統分享選單；被遮住的點擊不算 | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotWebShareBridge.kt:199-221` |
| 回傳：成功 resolve；錯誤用標準名稱 `TypeError`、`NotAllowedError`、`InvalidStateError`、`AbortError`、`DataError` | 已實作 | `app/src/main/assets/woowtechbot/web-share.js:13`、`app/src/main/java/com/wangzan101/mika/woowbot/BotWebShareBridge.kt:130-178` |
| 逾時：送資料 60 秒；開了分享選單後 125 秒 | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotWebSharePolicy.kt:14-15`、`app/src/main/assets/woowtechbot/web-share.js:97`、`:123` |

底層訊息格式（給除錯用，網站不要直接呼叫）：

- 通道名稱 `__pocoWebShareNative`，綁定函式 `__pocoWebShareBind`（`app/src/main/java/com/wangzan101/mika/woowbot/BotWebShareBridge.kt:303-304`）。
- 網頁 → App：`{"v":1,"op":"bind","epoch":…}`、`{"v":1,"op":"begin","epoch":…,"id":…,"payload":{title,text,url,files:[{name,type,size}]},"active":true}`、`{"v":1,"op":"chunk",…,"seq","index","offset","data":<base64，每段 32 KiB>}`、`{"v":1,"op":"finish",…}`、`{"v":1,"op":"cancel",…}`（`app/src/main/java/com/wangzan101/mika/woowbot/BotWebShareBridge.kt:113-179`）。
- App → 網頁：`bound`、`suspend`、`retire`、`ack`、`choosing`、`result`（`app/src/main/java/com/wangzan101/mika/woowbot/BotWebShareWire.kt:22-25`）。
- `id` 格式 `[A-Za-z0-9_-]{1,64}`；單則訊息 ≤48 K 字（`app/src/main/java/com/wangzan101/mika/woowbot/BotWebShareWire.kt:6-8`、`app/src/main/java/com/wangzan101/mika/woowbot/BotWebSharePolicy.kt:13`）。
- 另有一支純文字分享的實驗程式 `BotWebTextShareController`，**沒接上、不能用**（`app/src/main/java/com/wangzan101/mika/woowbot/BotWebTextShareController.kt:6-11`）。

### 2.9 外觀注入腳本（深淺色＋兩顆 App 按鈕）

App 每次頁面載入完成後（再補 0.25、1、3 秒各一次）注入 `workspace-controls.js`。

| 規則 | 狀態 | 位置 |
|---|---|---|
| 設定 `document.documentElement.dataset.skin = "midnight"`（深）或 `"daylight"`（淺），並設 `style.colorScheme` | 已實作 | `app/src/main/assets/woowtechbot/workspace-controls.js:6-9`、`app/src/main/java/com/wangzan101/mika/woowbot/BotWorkspaceAppearance.kt:18-24` |
| 深淺色跟 App 外觀設定走；App 改了會馬上重新注入 | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotServiceActivity.kt:195-198`、`:457-466` |
| WebView 底色先設成網站底色（深 `#121212`、淺 `#fcfcfc`），避免白閃 | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotServiceActivity.kt:460`、`:656` |
| 在網站側欄頂端 `[data-sidebar-top-slot]` 前面插兩顆圓鈕：「切換服務」`woowtech-ui://services`、「通知」`woowtech-ui://notifications` | 已實作 | `app/src/main/assets/woowtechbot/workspace-controls.js:26-52` |
| 這兩個 `woowtech-ui://` 網址只在：主框架、使用者點擊、目前服務網址三個條件都成立時才有作用；其他 `woowtech-ui://` 一律忽略 | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotWorkspaceAppearance.kt:9-16`、`app/src/main/java/com/wangzan101/mika/woowbot/BotServiceActivity.kt:686-692` |
| 手機（<768px）把網站的 `[data-sidebar-top-spacer]` 藏起來；桌面版（≥768px）按鈕 36px、間距 8px，用網站的顏色變數 | 已實作 | `app/src/main/assets/woowtechbot/workspace-controls.js:17-23` |
| 腳本不讀 cookie、storage、內容，不連網 | 已實作 | `app/src/main/assets/woowtechbot/workspace-controls.js:1` |

先前紀錄：11/29 在實機橫放、對 Podman 部署看過桌面版按鈕間距（woow.32），本次未重驗。

### 2.10 機器人列表落點腳本

App 開服務時用 `workspace-list.js` 判斷網頁現在在哪個狀態，必要時按一次網站自己的「打開機器人列表」按鈕。

| 回傳值 | 意思 | 判斷依據 |
|---|---|---|
| `form` | 登入或配對頁 | 沒有 `[data-look="app"]`，但有可輸入的 `input` 或 `textarea` |
| `boot` | 還在啟動 | `#root` 是空的 |
| `connecting` | 網站連線中或更新中 | `[data-app-loading]` 存在且不是 `app.loading.noBots` |
| `app` | 機器人還沒列出來 | 沒有 `[data-sidebar-bot-row]` |
| `wide` | 寬螢幕，列表本來就在旁邊 | 找不到可見的 `button[aria-expanded]` |
| `open`／`closed`／`opening` | 手機列表開著／關著／剛按了開 | `[data-look="sidebar"]` 所在區塊第一個 `button[aria-expanded]` |

位置：`app/src/main/assets/woowtechbot/workspace-list.js:4-28`、`app/src/main/java/com/wangzan101/mika/woowbot/BotServiceActivity.kt:248-276`。腳本只看結構，不讀文字、不連網。
**有通知指定對話時不打開列表**（`app/src/main/java/com/wangzan101/mika/woowbot/BotServiceActivity.kt:188`）。等太久（600 秒）或有錯誤就直接顯示網頁（`:254`）。

### 2.11 App 依賴的網站結構（網站改了要先通知）

上面 2.9、2.10 的腳本靠下面這些網站內部結構。**這些目前不是網站正式承諾的介面**，網站一改，App 的按鈕或列表落點就會壞（不會壞到網站本身）。

- 屬性：`data-look="app"`、`data-look="sidebar"`、`data-sidebar-top-slot`、`data-sidebar-top-spacer`、`data-app-loading`（值 `app.loading.connecting`、`app.loading.updating`、`app.loading.noBots`）、`data-sidebar-bot-row`、`data-skin`（值 `midnight`、`daylight`）。
- 結構：手機版列表開關鈕＝側欄所在區塊的第一個 `button[aria-expanded]`；開機時 `#root` 是空的。
- CSS 變數：`--color-hairline`、`--color-card`、`--color-ink`、`--color-accent`、`--color-composer`、`--color-inset`。
- 斷點：網站 `md`＝寬 768px。App 自己的並排門檻也跟著用 768（owner 11/29 決定）。

要改成正式約定，見提案 P7。

### 2.12 推播（FCM）

只有網站登入的服務走這套。服務要先回報有支援，App 才會去要推播 token。完整說明另見 `docs-woowtech/woowtechbot/PUSH-CLIENT-INTEGRATION.md`。

**(a) 能力檢查**：App 用該設定檔的 cookie 打 `GET /api/auth/session`，回應要全部符合才算支援：

- `kind="session"`、`via="cookie"`、`scopes` 裡有 `"client"`、`id`（可見 ASCII，≤512）、`environmentId`（非空）、`cookieOnly`（布林）
- `capabilities.woowtechAndroidPush === 1`
- `woowtechAndroidPush.devicePath === "/api/woowtech/android-push/device"`、`payloadVersion === "1"`、`auth === "cookie"`、`acceptsCookieOnly === true`
- 要登記 token 時還要 `enabled === true` 且 `ready === true`

位置：`core/src/main/kotlin/com/wangzan101/mika/core/woowbot/push/BotPushHttp.kt:99-119`。服務給別的路徑，App 不信（`:113-115`）。

**(b) 登記裝置**：路徑固定 `/api/woowtech/android-push/device`（`core/src/main/kotlin/com/wangzan101/mika/core/woowbot/push/BotPushHttp.kt:188`）。

| 動作 | 內容 | 位置 |
|---|---|---|
| `PUT` | 本體剛好 `{"v":1,"platform":"fcm","serviceId":"<App 本機服務 UUID>","token":"<不透明 token>"}`；token 20–4096 個可見 ASCII；本體 ≤8192 位元組 | `core/src/main/kotlin/com/wangzan101/mika/core/woowbot/push/BotPushHttp.kt:130-146` |
| `GET` | 沒有查詢參數 | `core/src/main/kotlin/com/wangzan101/mika/core/woowbot/push/BotPushHttp.kt:153-165` |
| `DELETE` | 只有 `?serviceId=<UUID>`，沒有本體 | `core/src/main/kotlin/com/wangzan101/mika/core/woowbot/push/BotPushHttp.kt:147-152` |
| 回應 | 剛好五個鍵 `v`、`serviceId`、`registrationId`、`state`、`registered`；`state` 是 `absent`／`pending`／`registered`；`absent` 時兩個 ID 都是 `null` | `core/src/main/kotlin/com/wangzan101/mika/core/woowbot/push/BotPushHttp.kt:166-174`、`:190` |
| 還沒準備好 | `503` 加 `{"code":"push_not_ready"}` | `core/src/main/kotlin/com/wangzan101/mika/core/woowbot/push/BotPushHttp.kt:142-144` |
| 太頻繁 | `429` 加 `Retry-After`（秒數或 HTTP 日期）；App 至少等 30 秒 | `core/src/main/kotlin/com/wangzan101/mika/core/woowbot/push/BotPushHttp.kt:67-75` |

每個請求都帶：`Cookie`、`Origin: <服務網址>`、`Accept: application/json`、`User-Agent: Mozilla/5.0 WOOWTECH-Assistant`，登記類再加 `X-Woowtech-Session-Id: <session id>`（`core/src/main/kotlin/com/wangzan101/mika/core/woowbot/push/BotPushHttp.kt:51-54`）。不跟轉址、不自動重試、20 秒逾時（`:43-44`）。

**(c) 推播內容**（服務 → FCM → 手機）：**只用 data，不要 notification 區塊**（Android 和頂層都不要），全部值都是字串，剛好六個鍵：

```json
{"v":"1","serviceId":"<App 登記的 UUID>","botId":"<id>","threadId":"<id>","eventId":"<id>","reason":"finished"}
```

- `reason`：`finished`（做完）、`failed`（出錯，例如額度用完）、`permission`（要同意）、`attention`（要回答或要登入）。
- ID 格式 `[A-Za-z0-9][A-Za-z0-9_.:-]{0,127}`。
- `eventId` 重送時不變、伺服器重開後不重複。App 用「服務＋機器人＋對話＋事件」去重，不能只看對話。
- 多一個鍵、少一個鍵、格式不對，整則丟掉。
- 位置：`core/src/main/kotlin/com/wangzan101/mika/core/woowbot/push/BotPushContract.kt:4-17`、`:40-46`。
- 通知頻道 `woowtechbot_attention`、`woowtechbot_results`；鎖定畫面私密（`app/src/main/java/com/wangzan101/mika/woowbot/push/BotPushNotifications.kt:74`、`:102-103`）。

**(d) 通知文字**：推播收到後，手機用同一個網站登入另外讀兩支網站 API，各 5 秒、最多 1 MiB，失敗就用固定文字：

- `GET /api/bots?messages=1` → 期待 `{bots:[{id,name}], groups:[{id,name}]}`（`core/src/main/kotlin/com/wangzan101/mika/core/woowbot/push/BotPushPreview.kt:16`）
- `GET /api/threads/{threadId}/messages?limit=8` → 期待 `{messages:[{role,kind,text}]}`，舊的在前（`core/src/main/kotlin/com/wangzan101/mika/core/woowbot/push/BotPushPreview.kt:24-26`）
- 位置：`core/src/main/kotlin/com/wangzan101/mika/core/woowbot/push/BotPushHttp.kt:179-193`

先前紀錄：直裝版 11/26 起在真手機收到過推播（見 `docs-woowtech/woowtechbot/WOOW22-PUSH-QA.md`）；Play 版未驗收。後端候選是 PaaS 的 PR785，HA add-on 和 Podman 是否都已支援**未查證**。

### 2.13 通知點擊落點

| 規則 | 狀態 | 位置 |
|---|---|---|
| 網站登入的通知：打開 `<服務網址>/?thread=<threadId>&bot=<botId>` | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotWebTarget.kt:4-10`、`app/src/main/java/com/wangzan101/mika/woowbot/push/BotPushTapEntry.kt:130-135`、`app/src/main/java/com/wangzan101/mika/woowbot/BotServiceActivity.kt:856-858` |
| ID 不合格式就改開服務首頁 `/` | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotServiceActivity.kt:856-857` |
| 這次指定的對話優先於上次記住的頁面，只用一次 | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotServiceActivity.kt:188`、`:858` |
| 不會自動幫使用者按同意、不會開推播給的網址（推播本來就不能帶網址） | 已實作 | `core/src/main/kotlin/com/wangzan101/mika/core/woowbot/push/BotPushContract.kt:3`、`:91` |
| 服務被停用時，點通知不會自動重新連線 | 已實作 | `docs-woowtech/woowtechbot/INTEGRATION.md`「Notification intents…」那段 |
| 原生連線的通知：只開網站首頁，並請使用者選帳號（owner 12/25 決定維持） | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/push/BotPushTapEntry.kt:108-127` |

**網站目前有沒有讀 `?thread=&bot=`：未查證**（11/27 查公開網頁程式時，網站網址永遠是 `/`）。見提案 P5。

### 2.14 登入、登出與工作階段

| 規則 | 狀態 | 位置 |
|---|---|---|
| 登入完全由網站自己的頁面處理（配對頁、email 登入）；App 不讀不改 | 已實作 | `docs-woowtech/woowtechbot/INTEGRATION.md`「Cookie auth remains…」那段 |
| App 在頁面載入完成和每 15 秒（畫面在前景時）檢查一次 `/api/auth/session`，判斷有沒有登入 | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotServiceActivity.kt:762`、`:1060-1065` |
| 登出：App 先換一個新的設定檔（舊的不能再開），再用舊 cookie 打 `POST /api/auth/logout`（帶 `Origin`），失敗會告訴使用者「伺服器那邊可能還沒登出」 | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotServiceActivity.kt:893-914`、`app/src/main/java/com/wangzan101/mika/woowbot/BotWebTransfers.kt:72-78` |
| 登出或移除服務前，先撤銷推播登記 | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotServiceActivity.kt:905-911` |

### 2.15 識別標記

| 規則 | 狀態 | 位置 |
|---|---|---|
| WebView 用系統預設 User-Agent，**App 沒加任何標記**。網站分不出「在 App 裡」還是「一般 Android Chrome WebView」 | 已實作（＝沒有標記） | `app/src/main/java/com/wangzan101/mika/woowbot/BotServiceActivity.kt:659-674`（設定裡沒有改 UA） |
| 推播相關的 App 後台請求用 `User-Agent: Mozilla/5.0 WOOWTECH-Assistant` | 已實作 | `core/src/main/kotlin/com/wangzan101/mika/core/woowbot/push/BotPushHttp.kt:53` |
| 下載、登出請求用 OkHttp 預設 User-Agent | 已實作 | `app/src/main/java/com/wangzan101/mika/woowbot/BotWebTransfers.kt:34-39`、`:74-76` |

要不要加標記，見提案 P6。

### 2.16 原生連線（只有直裝版，順帶記錄）

- 原生連線自己登入、自己收事件，不載入網頁、不用 WebView cookie。
- 推播登記另一條路 `/api/woowtech/android-push/native-device`，能力欄位 `nativeDevicePath`（`core/src/main/kotlin/com/wangzan101/mika/core/woowbot/push/BotNativePushHttp.kt:106-107`、`:165`）。
- App 允許原生連線打的網站 API 清單在 `app/src/main/java/com/wangzan101/mika/woowbot/BotNativeWorkspaceRoutes.kt:28-41`（例如 `/api/health`、`/api/edition`、`/api/brand`、`/api/bots?messages=50`）。
- Play .10 只保留「復原用」，一般入口走網站登入。

---

## 3. 提案（要網站線做）

狀態一律「提案（要網站線做）」。App 這邊對應的部分也還沒做或還沒合併，分別註明。格式都是建議，網站線可以改，改了請回寫到這份約定。

### P1 分享進來的接收入口

- 背景：owner 12/25 決定，別的 App 分享 → 選「這台裝置的渥屋助理」或某個服務。送服務時開網站，網站接收。
- App 現況：直裝版已有草稿實作（**尚未合併、未編譯、未驗收**），做了目標選擇面板；網站還沒有入口，所以暫時用「文字放剪貼簿＋網站下次選檔時提供剛分享的檔案」。
- App 這邊 12/27 已定（owner 採用建議）：
  - 一次最多 16 個檔案、單檔 100 MB、合計 300 MB；文字最多 20,000 字，超過截斷並提示；手機剩不到 500 MB 不收。
  - 收的類型：文字、圖片、影片、一般文件；擋安裝檔與程式。**Play 版不收 `audio/*`**（音訊檔）；直裝版目前收。
  - 不會自動送出：送本機助理只放進輸入框，送服務只放剪貼簿和選檔時提供。
- 要網站做：
  1. 固定入口頁 `https://<服務網址>/share-target`，同源、不帶內容參數；可選帶 `?bot=<botId>` 當預設機器人。沒登入時先走登入，登入後要回到這頁。
  2. 頁面準備好後，透過 App 提供的訊息通道要內容：網頁送 `{"v":1,"op":"share-in.pull"}`。
  3. App 回 `{"v":1,"op":"share-in.payload","text":"…","files":[{"name","type","size"}]}`，檔案再分段 `share-in.chunk`（base64）送，最後 `share-in.done`。建議 App 在網頁這邊直接組好標準 `File` 物件，讓網站只要寫一個接收函式：`window.woowtechbotShareIn = { v: 1, receive({text, files}) → Promise<"drafted"|"cancelled"> }`。兩種寫法網站線選一種。
  4. 網站讓使用者選要放到哪個機器人／對話，把文字放進輸入框、檔案放進附件列。**不能自動送出**。
  5. 只有 `/share-target` 這頁可以要；App 只對使用者剛選的服務、同一個設定檔、10 分鐘內給一次。
- 要網站回覆：入口路徑、訊息版本、網站可收的檔案類型、網站自己的單檔和合計上限（如果比上面 App 的上限小，App 會照網站的再擋一次）、未登入時怎麼接續。
- App 對應：訊息通道、`File` 組裝、10 分鐘一次性交接（未實作）。

### P2 深淺色同步

- App 現況：用注入腳本直接改網站內部的 `data-skin` 和 `color-scheme`（2.9）。網站自己也有外觀設定時，兩邊可能打架（網站存在 localStorage 的選擇可能蓋回去）。
- 要網站做：
  1. 提供正式入口，例如：頁面最早讀 `document.documentElement.dataset.woowHostSkin`（App 在文件一開始就設好，值 `midnight`／`daylight`），或提供 `window.woowtechbot.setAppearance({skin})`。
  2. 有 App 指定時，網站以 App 為準，網站自己的外觀選項顯示「由 App 控制」或藏起來，不寫進 localStorage。
  3. 第一個畫面就用對的顏色，不要先白再黑。
  4. 網站改了配色（色票、變數名稱），照第 4 節通知。
- App 對應：改成在文件一開始設屬性（未實作）。網站還沒支援前，現行注入照舊。

### P3 手機版版面

- 背景：App 用全螢幕 WebView，鍵盤彈出時 App 會把網頁區域縮小（`app/src/main/java/com/wangzan101/mika/woowbot/BotServiceActivity.kt:293` 的 `imePadding`）。App 自己的並排門檻是 768（跟網站 `md` 一樣）。
- 要網站做：
  1. 768px 以下維持現在的手機版（列表是抽屜、對話整頁）。768px 以上用桌面版。斷點要改請先通知。
  2. 高度用 `100dvh` 或 flex，不要寫死 `100vh`，鍵盤彈出時輸入框要露出來。
  3. 底部輸入列、浮動按鈕預留 `env(safe-area-inset-bottom)`；橫放時也預留左右 `env(safe-area-inset-left/right)`（手機挖孔、導覽列在側邊）。viewport 請加 `viewport-fit=cover`。這一條要等網站線和 App 一起確認 WebView 實際給不給這些值（**未查證**）。
  4. 點擊區至少 44px。系統字體放大到 200% 時版面不破、不切字。
  5. 不要依賴滑鼠懸停才出現的按鈕。
- App 對應：無新程式。要在真機測（兩支不同廠牌的手機）。

### P4 錯誤頁要的狀態資訊

- 背景：owner 12/25 決定，服務連不上時 App 顯示自己的 woowtechbot 風格錯誤頁。按鈕 12/27 已定：「重試」、**「改用渥屋助理」**（英文版顯示 App 名稱 woowtech agent）、「回服務列表」。
- App 現況：直裝版已有草稿實作（**尚未合併、未編譯、未驗收**），能分辨沒網路、找不到網址、區網連不到、逾時、憑證、5xx、404／410、429、網頁意外關閉。401、403 交給網站自己處理。
- 要網站做：
  1. 提供不用登入、很輕的健康檢查 `GET /api/health`，回 `{"ok":true,"version":"…","edition":"paas|ha|podman"}`。App 原生路由清單有列這條，但**回應格式未查證**。
  2. 維護或更新中：主頁和 API 回 `503`，加 `Retry-After` 標頭和 `{"code":"maintenance"|"updating","retryAfter":<秒>}`。App 可以顯示「服務更新中，約幾分鐘後再試」。
  3. 登入過期：`/api/auth/session` 回 `401` 或明確的未登入結構，不要回 200 加空資料。
  4. 網站自己內部連不上後端時（現在會停在 `data-app-loading="app.loading.connecting"`），超過一段時間請改成明確狀態，例如 `data-app-loading="app.loading.failed"`，讓 App 不用等 600 秒。
  5. 錯誤頁不要回 200（App 只看主框架 HTTP 狀態）。
- App 對應：讀 `Retry-After`、維護中文案、認新的載入狀態（未實作）。

### P5 網頁登入通知點擊落點

- 背景：owner 12/25 決定，網站登入的通知要開到那個服務的那段對話。
- App 現況：已經會開 `<服務網址>/?thread=<threadId>&bot=<botId>`（2.13）。網站有沒有照著跳**未查證**。
- 要網站做：
  1. 首次載入看到 `thread` 和 `bot` 查詢參數時，選中那個機器人、打開那段對話；手機版要關掉列表抽屜、直接顯示對話。
  2. 沒登入時先登入，登入後再跳（參數不能在登入流程中掉）。
  3. 找不到對話或沒權限：停在該機器人（或首頁），顯示一句「找不到這段對話」，不要報錯。
  4. 處理完用 `history.replaceState` 把參數拿掉，重新整理不會一直跳回去。
  5. `reason` 是 `permission` 或 `attention` 時，捲到那張要同意或要回答的卡片，但**一定要使用者自己按**，不能自動同意。
  6. 參數格式和推播 ID 一樣：`[A-Za-z0-9][A-Za-z0-9_.:-]{0,127}`。
  7. 推播的 `botId`、`threadId` 要和網站 `/api/bots`、`/api/threads/{id}` 用的是同一套 ID。
- App 對應：無新程式。網站支援後要在真機點通知驗。

### P6 識別標記（App 和網站都要做）

- 現況：網站分不出在 App 裡（2.15）。
- 提案：App 在 WebView User-Agent 後面加一段 ` WoowtechApp/<App 版本> (android; direct|play)`。網站只拿它來調版面或藏掉不適用的東西（例如「安裝 App」提示、網站自己的外觀切換），**絕對不能拿來當登入或權限依據**（任何人都能偽造）。
- 風險：Google 登入本來就不接受內嵌 WebView，加標記不會更好也不會更糟；但有些網站的 UA 判斷可能出錯，上線前要在三種部署各試一次。
- 要網站做：同意標記格式；列出網站會依標記改哪些行為。
- App 對應：改 UA（未實作）。

### P7 把 App 依賴的網站結構變成正式介面

- 現況：2.11 那些屬性、變數是網站內部用的，網站改版可能就沒了。
- 要網站做（二選一）：
  - A：承諾 2.11 列的屬性和變數名稱不改；要改先照第 4 節通知。
  - B：另外加專門給 App 的穩定屬性，例如 `data-woow-hook="sidebar-top-slot"`、`data-woow-hook="bot-list-toggle"`、`data-woow-state="form|boot|connecting|ready|failed"`，App 改用這些。
- App 對應：照網站選的方案改兩支注入腳本（未實作）。

### P8 推播在三種部署都要支援

- 要網站做：PaaS、HA add-on、Podman 三種部署都提供 2.12 的能力欄位、裝置登記路由、兩支預覽 API，且 `eventId` 照規則產生；推播不放 notification 區塊。
- 要網站回覆：各部署目前的支援狀況與版本。
- App 對應：無新程式。

---

## 4. 版本與變更規則

**放哪裡、誰改**（12/27 決定：約定放 App repo、用 issue 跟網站線聯絡）

- 這份約定放在 App repo 的 `docs-woowtech/woowtechbot/app-web-contract.md`，由 App 同事維護。改這份文件要開 PR，合併照舊要 owner 同意。
- 網站線要改約定、或回覆第 3 節的提案：在 App repo 開 issue（建議加標籤 `contract`），寫清楚改什麼、為什麼、哪一版網站開始。App 同事改文件。
- App 要改約定裡網站會看到的行為（例如注入腳本、通知網址）：一樣寫進這份文件，並在 issue 通知網站線。

**怎麼標版本**

- 文件版本 `主.次`：
  - 主版號＋1：會讓舊的一方壞掉的改動（欄位改名、拿掉、意思改變、網址改變）。
  - 次版號＋1：只加可選的東西（新欄位、新提案）。
  - 雙方第一次都同意時定為 v1.0；在那之前都是草稿（v0.x）。
- 每個訊息格式自己帶版本，現有：分享出去 `v:1`、推播內容 `"v":"1"`、裝置登記 `v:1`、能力欄位 `payloadVersion:"1"`。要改不相容的格式，開新版本號，**舊版至少再支援一個 App 正式版週期**，兩邊都能處理新舊再拿掉舊的。
- 文件最後有變更紀錄，每次改都寫：日期、版本、改了哪條、誰提的。

**怎麼通知**

- 網站改了外觀（色票、字型、字級、間距、圓角）、2.11 的結構、斷點、API 回應格式：**上正式站前至少一週**在 App repo 開 issue 通知，附改了什麼、哪一版網站開始、前後截圖。
- App 收到後：更新網站數值快照（記日期與網站版本），重跑發版前同組畫面對照。
- App 發版前，用同一組畫面（深淺色、手機直放、橫放）對照正式網站截圖。
- 緊急修正來不及事先通知的，事後 24 小時內補開 issue。

**驗收方式**

- 每一條約定最好都有自動測試。App 這邊已有：注入腳本的瀏覽器測試（`tools/woowtechbot-ui/workspace-controls-test.cjs`、`tools/woowtechbot-ui/workspace-list-test.cjs`、`tools/woowtechbot-ui/workspace-downloads-test.cjs`）、列表落點假頁面（`tools/woowtechbot-ui/list-fixture.html`）、推播格式單元測試（`core/src/test/kotlin/com/wangzan101/mika/core/woowbot/push/BotPushTest.kt`、`core/src/test/kotlin/com/wangzan101/mika/core/woowbot/push/BotPushHttpTest.kt`）。整理這份文件時都沒跑。
- 網站線建議也寫對應的測試：能力欄位、裝置登記回應、`?thread=&bot=` 落點、2.11 結構。

---

## 5. 已知落差與未驗收

1. 本文件沒有建置、沒跑模擬器、沒碰手機。所有「已實作」只代表程式裡有。
2. 網站有沒有讀 `?thread=&bot=`：未查證。
3. HA add-on、Podman 是否支援推播能力欄位：未查證。
4. `/api/health` 的回應格式：未查證。
5. WebView 是否提供 `env(safe-area-inset-*)`、鍵盤彈出時 `dvh` 的實際行為：未查證。
6. Play .10 的配對 QR 不收 `name`、不擋 `omb_pair_` 開頭，和直裝 .38 不一致。網站如果在 QR 裡加 `name`，Play 版會掃不進去。App 這邊要修（Play 分支），未修。
7. Play .10 的 `BotServiceActivity.kt`、`BotWebMediaPermissions.kt` 和 .38 差異大（各有數十到上百行），本文以 .38 為準，Play 的行號沒有逐條核對。
8. App 原生對話頁的相機在沒授權時可能閃退，App 端在修，未合併、未驗收。
9. 分享進來、錯誤頁兩項 App 端實作都**尚未合併、未編譯、未驗收**。

## 6. 來源

- repo 內文件：`docs-woowtech/woowtechbot/INTEGRATION.md`、`docs-woowtech/woowtechbot/PUSH-CLIENT-INTEGRATION.md`、`docs-woowtech/woowtechbot/WOOW22-PUSH-QA.md`、`docs-woowtech/browser-open.md`、`docs-woowtech/assistant-relay.md`。
- 程式：`7beac37b`（直裝 .38）、`e1606772`（Play .10），用 `git show` 讀。
- owner 決定：12/25（woowtechbot 不叫手機做事、分享進來先選目標、錯誤頁、通知落點、iOS 跟 Android）；12/27（分享進來上限、按鈕文字「改用渥屋助理」、Play 不收音訊、約定放 repo 並用 issue 聯絡）。
- 備註：`docs-woowtech/browser-open.md` 的 `io.woowtech.agent://open` 是「從一般瀏覽器開 App」，和網站模式無關；`docs-woowtech/assistant-relay.md` 是渥屋中繼網站（電腦經中繼用手機），不屬於 woowtechbot 網站的約定範圍，這版不納入。

## 變更紀錄

| 日期 | 版本 | 內容 | 誰 |
|---|---|---|---|
| 2026-12-27 | v0.1 | 第一版草稿（App 線本機）：整理 .38 已實作的 16 項、提出 P1–P8 | App 線（Claude） |
| 2026-12-27 | v0.2 | 放進 repo：檔案位置改成完整 repo 相對路徑（以 `7beac37b` 為準）、拿掉 repo 外的本機資料參照；補 12/27 決定（P1 分享進來上限與 Play 不收音訊、P4 按鈕「改用渥屋助理」、第 4 節約定放 repo 並用 issue 聯絡） | App 線（Claude） |
