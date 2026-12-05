# 渥屋助理 0.3.0：單一 App 發行草稿

依 owner 的最新決定，渥屋助理與 woowtechbot 功能整合為一個 App：
`io.woowtech.assistant`。TestFlight 與 App Store 都以這個身分及同一個 App
記錄為目標。`io.woowtech.assistant.bot` 是歷史開發身分，已退出新發行規劃；
這是產品方向，不代表本次已查證或改動 App Store Connect 的紀錄、上架或審查狀態。

此頁是草稿；真實帳號、金鑰、配對碼與示範服務憑證不寫入文件或 repo。
舊版驗證應與其原 commit、build、裝置和範圍一起保留，不能充當新候選的驗收。
以下入口核對固定於產品來源 `a53b43c7d2b647e6710c2c45b8c71868b025ebff`。
307 的 HA 配對、工作區及重開歷史已有實機觀察，但同版完整 CI、XCTest 生命週期、
手機功能與 App Store 驗收仍未完成，不能把局部觀察當成全部通過。

## 現行範圍與既有資料

- 同一個 App 保留既有本機助理／聊天，woowtechbot 的新增與使用走網站工作區。
  新增服務可掃描 QR、貼上配對連結，或輸入 HTTPS 網址與配對碼；App 先顯示
  服務網址供確認，確認後建立獨立網站設定檔，再把此次配對網址交給所選網站。
  配對兌換與登入由網站處理；確認前取消不應建立設定檔或載入配對網址。
  另有前往網站登入的入口，電子信箱登入是否可用由各服務提供。
- 建立、恢復或選擇網站設定檔都不代表網站已登入。同網址的設定檔由使用者明確
  選擇，不依網址自動合併帳戶。既有原生連線開啟時先選擇或建立網站設定檔，
  不把原生 Bearer 或舊配對碼轉交網站；舊網站紀錄需明確恢復。來源入口見
  [服務選單](../Sources/App/BotWorkspaceSheets.swift)、
  [網站登入與設定檔選擇](../Sources/App/BotWebConnectView.swift)、
  [服務開啟與管理](../Sources/App/BotWorkspaceStore.swift)及
  [產品畫面路由](../Sources/App/ContentView.swift)。這些來源不代表實測已通過。
- 歷史安裝紀錄中的 `io.woowtech.assistant` build 293 與 `.bot` build 297 有各自的
  App 私有容器及 Keychain 存取範圍，不會因統一產品名稱而自動合併資料。保留
  舊 App 與資料；不清除、覆寫或假稱已搬遷，也不逐欄讀取、複製或轉移憑證、
  token、cookie 或其他私密資料。任何日後遷移須另有明確方案和驗證。
- 現行 Release 的推播、問這一頁和語音服務商依既有功能旗標維持關閉；單一
  App 決定不是開啟隱私或推播功能的授權。一般內建瀏覽器的媒體權限行為和
  woowtechbot 服務頁權限範圍須依實際候選與隱私政策核對。

## 發布前閘門

1. **網站配對與實測：** 兩個新增入口均須能開啟表單；真相機讀碼、確認前取消、
   有效及失效／已用碼、正式 HTTPS 網站登入、完整側欄與工作區、實際可見的
   文字回覆及重開歷史，須完成同版實機／後端聯合驗收。不能只以後端有訊息或
   傳輸成功代替畫面可見。完整回歸、長歷史、鍵盤遮擋、無障礙、支援系統、
   多設定檔登入隔離及既有資料保留，均須有對應候選證據。
2. **網站與原生 proof 的範圍：** 目前產品路徑是所選網站的 Web 工作區；網站
   頁面、登入狀態及手機功能仍待正式服務逐項驗收。預設不啟用的 signed-profile
   原生 verifier／adapter／dispatcher 原型另有 release trust、服務端能力與接線
   前置，不是這條網站登入流程已具備的能力。不能把任一路徑的通過結果當作另
   一路徑、簽章環境綁定或 runtime attestation 的證據。能力宣稱、截圖及審查
   流程只使用當版真正啟用且已驗收的範圍。
3. **單一 App 簽章與 IPA：** 確認 `io.woowtech.assistant` 和其
   `io.woowtech.assistant.NotificationService` 的既有 App ID、簽章、描述檔及
   App Store Connect 版本／build 號。以同一 commit 與 build 的結果核對 archive、
   IPA、實際簽章 entitlements、profile 和雜湊。簽章檢查不代表推播可用；實際
   distribution 簽章、Apple 處理及可下載狀態不得以舊版資料推定。
4. **Metadata 與審查：** 更新中英文文案、截圖、隱私權政策、App Privacy、
   權限用途及審查說明；依實際啟用功能核對資料流、第三方 SDK、網站登入、
   帳號刪除和付款範圍。準備可持續使用的 HTTPS 示範服務、審查帳號及可重試
   的配對方式；僅以私密審查欄位提供，不放真實客戶資料。

   **網站定位的政策落差尚待處理：** 2026-12-04 重新以正常 HTTPS 讀取的
   [iOS 隱私權政策](https://assistant-relay.woowtech.io/privacy/ios)仍以中英文
   宣稱 App 不要求定位權限；上述固定候選卻已有網站定位用途說明及權限路徑。
   政策負責人須先確認實際啟用行為、哪些網站取得位置，以及資料是否保存或傳送
   至其他服務，再更新公開政策並核對 App Privacy、用途說明與審查材料。
   未完成前不得宣稱上架材料已對齊，也不得推定無蒐集、無保存或無傳送。
   此草稿沒有修改線上政策或 App Store Connect。

5. **推播另行驗收：** iOS 推播的後端授權契約、APNs／FCM 設定、註冊及 token
   更新、撤銷與真機送達仍須獨立確認；Android FCM 或聊天 Bearer 通過不能
   代替。要啟用前還須完成對應隱私申報與審查文案。

建置、簽章及 TestFlight 的現行工具與限制見 [IOS_DISTRIBUTION.md](IOS_DISTRIBUTION.md)；
舊 `.bot` 開發版的限定範圍證據見 [woowtechbot-direct.md](woowtechbot-direct.md)。

## 審查說明草稿

以下步驟須先在當版與可用的示範服務實測，完成前不直接作為正式審查操作說明：

1. 在同一個 App 使用本機助理，或開啟「新增 woowtechbot 服務」。
2. 掃描 QR、貼上配對連結，或輸入 HTTPS 網址與新配對碼；核對 App 顯示的
   服務網址後選「開啟網站」。若採一般網站登入，依該示範服務實際提供的方式操作。
3. 在選定的獨立網站設定檔中完成網站登入，再從網站選擇機器人與對話。
   既有原生連線會先要求明確選擇或建立網站設定檔，可能需要重新登入。
4. 驗證完整工作區、最新回覆實際可見，以及重開後保留正確服務與對話歷史。

正式提交前依實測畫面更新中英文說明及截圖；未完成驗收的網站功能、未啟用的
推播及原生 signed-profile 原型不得列為已完成能力。本頁未提供審查帳號或配對碼，
亦未執行 App Store Connect 提交。

## 本輪可審閱資料

- [三語商店文案及中英文審查步驟](appstore-metadata-0.3.0.json)：繁中、簡中、英文；
  版本為 0.3.0，正式 build／ASC record 尚未選定。真實審查資料只由私密欄位交付。
- [來源、權限、隱私資料流及截圖規格核對](appstore-release-readiness-20261204.json)：
  列明已核對事項、現有 CI 失敗、政策落差、審查環境與截圖待辦，不作自動提交依據。
- [既有 307 開發包的實際資源核對](evidence/packaged-app307-privacy-20261204.json)：
  原始未簽章 ZIP 與保留的開發簽章包資源相符，簽章完整性檢查通過；包內有 17 份
  隱私宣告、三語權限說明及雜湊相符的 Mika LICENSE／NOTICE。另取得 5 個套件
  固定版本的授權原文雜湊。這不是 distribution archive 或 Apple 審查結果，也沒有
  在本輪把新增的第三方聲明裝進 App。

Firebase／Google 元件的包內宣告包含裝置識別與診斷等資料類型；同包的遠端推播、
Firebase auto-init 與 analytics 設定為停用，Firebase App ID 為空。宣告不等於實際
蒐集證據，停用設定也不代替最終 archive 的 SDK／資料流核對。正式打包後仍須核對
實際連結的依賴、隱私報告與第三方聲明；不能只看 App 自有的三份 manifest。

HA 固定 rc.31 來源的協作核對指出：外部 app 若明確經過允許的 bridge 提交內容到
context API，內容可保存在 HA SQLite，並在合資格的後續對話轉送所選模型；
送出後的 delivered 標記不會刪除該內容。這是來源可行路徑，不是已觀測真 GPS
傳送；網站 iframe、外開網站及原生權限需分開驗收。不能宣稱所有位置只留在裝置、
不保存，或登出後已刪除所有伺服器／模型／備份副本。政策維護者及正式資料保留規則
尚待確認，詳上述 worksheet。

Apple 對內嵌網站流量與開放網頁瀏覽的資料揭露範圍另有說明，須按實際服務及保存
行為判定，不把所有 WebView 一律視為免申報；本輪沒有更改既有 ASC 隱私回答。
[Apple App Privacy 說明](https://developer.apple.com/app-store/app-privacy-details/)

## 下一個候選 308（未安裝／未發布）

授權頁已加入五個固定來源的 SDK 聲明，並由原生 Swift loader 及發行產物檢查
核對資源雜湊；原 Mika 文字仍保留。這不將先前 307 的打包結果轉算到 308。
新測試選擇保留原有 194 項，再加現有 About／授權頁案例，共 195 項；核心仍為
168 項。原生配對 UI 的 AX 查詢已減量，限時與斷言保留，是否解決逾時仍待新 CI。
本輪本機 146 個發行 Python、真 Swift loader 與 About 各一組、11 個收件 gate
測試通過；不代表 Simulator、實機、distribution 或上架通過。


308／`f738158f` 的 run `47451222449` 原始包已核對：核心 247 個方法各通過一次，
涵蓋必要 168 項；unsigned iPhoneOS 包建置及五份 SDK 聲明完整性通過，
[同版資源核對](evidence/packaged-app308-privacy-20261205.json)含 17 份隱私宣告、
三語權限用途及實際旗標。它仍不是 distribution archive。
Simulator 的 10 個 WK 方法通過，但 UI runner 在初始化時發生 AX loaded notification
逾時，三個 UI 方法未開始；後續 160 WK／22 UI 未執行，完整 gate 保留失敗。
其後 `8040bcdf`／run `47456742343` 的正常 Simulator 前端與 framebuffer 前置成功，
UI 方法已實際開始；核心及 unsigned device gate 亦已通過。focused 的原始 xcresult
為 13 項中 12 通過、1 失敗：長對話方法超過 180 秒，後續兩個 UI 方法出現 XCTest
重啟與重複執行，仍不符合每方法一次通過；後續 160 WK／22 UI 未執行。
長對話的原始附件已見最新按鈕，末次真實點擊計數亦已讀回，但不能覆蓋逾時失敗。
接續修補僅合併中間沒有其他操作的 fresh native／DOM 觀察、減少拖曳座標重複查詢，
並在已為直向時略過重複直向指定。180 秒、10 秒 waiter、真實拖曳／點擊、完整 live
receipt 前後讀取及同次 AX correlation 均保留；仍待新固定來源編譯與動態驗證。

`6c4489c0`／run `47462165117` 的核心與 unsigned device 原包已核對通過，Simulator
亦已編譯成功，但 frontend 前置留下 0-byte 截圖並失敗，195 個測試全未開始。
這不是新一輪 App 方法失敗，也未驗證上述長對話修補。後續將 owned Simulator 的
開機與 frontend 檢查移到 App 編譯之前，環境失敗時仍清理自有裝置及保存證據，
原 10／3／35 分鐘與逐方法限制不變，避免這類錯誤在編譯後才被發現。

三語上架草稿的欄位長度已另核對，keywords 以 UTF-8 bytes 計算；仍是草稿，沒有
同步至 App Store Connect。[Apple 規格](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications/)
目前要求的 iPad 13 吋截圖不能由 A16 測試附件代替，須另擷取最後候選的實際畫面。
[審查登入說明](https://developer.apple.com/help/app-store-connect/reference/app-information/platform-version-information/)
要求登入必需的 demo 帳號不能到期；先前 20 分鐘 QA session 不當作正式審查登入。
HA 來源已有 email 與一般 session 路徑，但正式可用安排及模型可回覆狀態尚未驗證。

隱私政策來源候選已固定為 `4c8e05aa`，獨立分支 `relay/ios-web-profile-privacy-1205`。
雙語補充網站定位／錄音、獨立 profiles、Bot 下載的 Documents 副本、局部登出與
Keychain 清理界線，以及 HA context 的可能保存與轉送。經來源複核修正後，local
Worker types／TypeScript／GET-HEAD-CSS 合成 smoke／保留期限回歸均通過。
候選尚未部署；既有公開頁、服務資料保存事實與 ASC 回答仍須正式核對，不能把
政策原碼或 local 測試當作公開政策已更新，也不能部署整個歷史 Worker 基底。
