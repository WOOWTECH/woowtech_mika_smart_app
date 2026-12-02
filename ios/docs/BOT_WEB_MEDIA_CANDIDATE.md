# 服務網頁影音權限候選

基底 `cfcae252`；這是待整合及原生驗證的候選，不是功能驗收或發行證據。只處理 `BotWebSession` 服務網頁的相機與麥克風，不改一般瀏覽器、模型網頁任務、檔案選擇器、下載或分享。

## 整合

- `Sources/App/BotWebMediaGate.swift` 是獨立的 admission、停止追蹤及一次性回覆；只有可見、active、目前已提交文件、所有停止操作已完成才能進入下一步。它不保存任何網站許可。
- `BotWebSession.swift` 驗證選中的 session／WebView、HTTPS 服務、主 frame、目前網址、frame 的 URL 和兩個 security origin，限定已知的相機／麥克風類型，交給 WebKit `.prompt`，絕不自行 `.grant`。待交給 WebKit 前的決策可被切換、導航、inactive、失效或終止取消；文件 generation 和一次性回覆抑制遲到回呼。
- 主 frame provisional navigation 先阻擋新請求並停止兩種擷取，只有同一個 `WKNavigation` 的 commit 才可重新接受。capture-state KVO 在不允許擷取的情況下要求停止。stop 的兩個 callback 全部返回之前 admission 保持關閉；缺少 callback 時不自行恢復。
- `BotWorkspaceStore.swift` 在選擇變更前通知舊 session 停止，並提供弱參考驗證當前選擇、profile、service policy 與 session 物件。畫面還會處理出現、消失和 scene phase；WebKit 系統提示可暫時造成 `.inactive`，此時拒絕新請求、停止已觀察到的擷取，但不因 inactive 單獨替換文件。實際背景、切換或離開會停止擷取；若該文件曾交出 `.prompt`，以空白文件取代並在下次進入時重新載入服務根網址。這可能丟失未保存的網頁狀態。
- 已有 Debug／Release plist 與本地化用途描述涵蓋網站；實際 target 及封裝內容仍需驗證。舊 `Info-WoowtechBot.plist` 若重新使用，必須更新各語言的用途描述。

入口代理同時修改 `BotWebSession.swift`、`BotWorkspaceStore.swift`：人工整合時保留其入口、重試及配對邏輯，移植本 commit 的上述幾處生命週期、建構參數、delegate 和 state observation；不要整檔覆蓋。特別檢查所有 `selectedService` 賦值都經過同步撤銷舊 session，服務頁在 SwiftUI 重用 view 或由背景返回時重新標記可見，並且新增的 web 入口仍能取得同一個 session。`BotWebMediaGate.swift` 與測試／腳本為新增檔。

## 不確定性與未驗收項目

WebKit 在 delegate 回 `.prompt` 後沒有向 app 回報使用者最後決定的 callback。空白導航、capture state 監看與 `.none` 是停止及失效措施，尚未證明在系統提示、跨文件導航及返回前景競態下可以零時間差撤銷，也不能從單一 capture state 推論跨 WebKit／原生錄音的音訊資源已完全釋放。generation 約束的是 app **收到請求後**到交給 WebKit 前的等待，以及 app 觀察到的 navigation；WebKit 不提供可供此實作比對的文件身分憑證，不能聲稱可辨認所有同 URL 舊 frame 遲到事件。缺少實際 WebKit／裝置證據前不可宣稱完全安全或完成。

`.prompt` 把決定交給 WebKit／系統，並不保證每次都會顯示新提示；既有網站或系統權限如何被重用，必須在實際 OS 上驗證。

最低 iOS 17；使用的影音 delegate 和停止 API 自 iOS 15 提供。普通 HTTP LAN 不是一般安全上下文，本候選明確拒絕；網站必須使用有效 HTTPS。iframe、不可見頁、非所選服務及未知類型拒絕。這不保證網站的 WebRTC、錄音編碼、系統權限設定或音訊混用能正常運作。

`bash ios/scripts/check_bot_web_media.sh` 是純 Swift 假狀態測試，不會啟動 WebKit 或權限 UI。後續在獨立環境以受控 HTTPS 網頁及獨立模擬器檢查實際 app：允許／拒絕／取消、相機／麥克風／同時請求、系統提示 inactive、切服務／背景／返回、提示未答時導航或結束、同 URL 重載、cross-origin iframe、HTTP、程序終止、連續請求和 stop callback 遲到。真機另驗兩種硬體擷取及與原生語音的中斷與音訊路由；本次均未執行。
