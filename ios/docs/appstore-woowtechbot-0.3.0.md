# 渥屋助理 0.3.0：單一 App 發行草稿

依 owner 的最新決定，渥屋助理與 woowtechbot 功能整合為一個 App：
`io.woowtech.assistant`。TestFlight 與 App Store 都以這個身分及同一個 App
記錄為目標。`io.woowtech.assistant.bot` 是歷史開發身分，已退出新發行規劃；
這是產品方向，不代表本次已查證或改動 App Store Connect 的紀錄、上架或審查狀態。

此頁是草稿；真實帳號、金鑰、配對碼與示範服務憑證不寫入文件或 repo。
舊版驗證應與其原 commit、build、裝置和範圍一起保留，不能充當新候選的驗收。

## 現行範圍與既有資料

- 同一個 App 保留既有本機助理／聊天，並提供 woowtechbot 服務切換、原生 QR
  掃描及 HTTPS 伺服器與配對碼手動輸入。兩種配對先顯示伺服器，使用者確認後
  才兌換；取消不應建立連線。實機驗收仍依下方閘門進行。
- 已安裝的舊 `io.woowtech.assistant` build 293 與 `.bot` build 297 有各自的
  App 私有容器及 Keychain 存取範圍，不會因統一產品名稱而自動合併資料。保留
  舊 App 與資料；不清除、覆寫或假稱已搬遷，也不逐欄讀取、複製或轉移憑證、
  token、cookie 或其他私密資料。任何日後遷移須另有明確方案和驗證。
- 現行 Release 的推播、問這一頁和語音服務商依既有功能旗標維持關閉；單一
  App 決定不是開啟隱私或推播功能的授權。一般內建瀏覽器的媒體權限行為和
  woowtechbot 服務頁權限範圍須依實際候選與隱私政策核對。

## 發布前閘門

1. **產品與實測：** 新原生配對的真相機、取消零兌換、有效及失效／已用碼、
   重啟保存、聊天及事件串流須各自完成實機／後端聯合驗收。完整回歸、無障礙、
   支援系統及資料保留要以同一候選的證據確認。
2. **完整 Web workspace：** 簽章 profile、release trust、服務端能力、原生
   adapter／dispatcher 和 workspace 產品接線仍未就緒；現有候選與合成測試
   不代表已開啟、取得執行環境證明或完成全功能驗收。待實際接線、簽章資產、
   安全邊界與端到端驗證完成後再更新能力宣稱、截圖及審查流程。
3. **單一 App 簽章與 IPA：** 確認 `io.woowtech.assistant` 和其
   `io.woowtech.assistant.NotificationService` 的既有 App ID、簽章、描述檔及
   App Store Connect 版本／build 號。以同一 commit 與 build 的結果核對 archive、
   IPA、實際簽章 entitlements、profile 和雜湊。簽章檢查不代表推播可用；實際
   distribution 簽章、Apple 處理及可下載狀態不得以舊版資料推定。
4. **Metadata 與審查：** 更新中英文文案、截圖、隱私權政策、App Privacy、
   權限用途及審查說明；依實際啟用功能核對資料流、第三方 SDK、網站登入、
   帳號刪除和付款範圍。準備可持續使用的 HTTPS 示範服務、審查帳號及可重試
   的配對方式；僅以私密審查欄位提供，不放真實客戶資料。
5. **推播另行驗收：** iOS 推播的後端授權契約、APNs／FCM 設定、註冊及 token
   更新、撤銷與真機送達仍須獨立確認；Android FCM 或聊天 Bearer 通過不能
   代替。要啟用前還須完成對應隱私申報與審查文案。

建置、簽章及 TestFlight 的現行工具與限制見 [IOS_DISTRIBUTION.md](IOS_DISTRIBUTION.md)；
舊 `.bot` 開發版的限定範圍證據見 [woowtechbot-direct.md](woowtechbot-direct.md)。

## 審查說明草稿

完成上述準備及當版實測後，審查人員可在同一個 App 使用本機助理，或新增
woowtechbot 服務：掃描 QR／手動輸入 HTTPS 網址與配對碼，確認顯示的伺服器，
再開啟服務中的機器人及聊天。正式提交前須用實際可用的示範環境核對每一步，
並僅描述當版已啟用、已驗證的功能。完整 Web workspace 和推播未就緒時不得
作為已完成能力列入審查說明。
