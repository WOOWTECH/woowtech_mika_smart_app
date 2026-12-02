# 服務網頁影音與草稿保留候選（303）

基底 d24515b9（產品來源與 47503357／302 相同）。本切片沒有安裝裝置、連正式服務或更改已簽章 302；編譯與動態結果以各 exact head 的 CI receipt 為準。

## 決策與生命週期

服務仍須為 native 選中的 session、相符 WebView、HTTPS 同源主 frame、目前已 commit 文件、可見 active 畫面且所有 stop callbacks 完成。native UI 顯示服務 origin 和所需相機／麥克風，由使用者明確允許後，逐一要求 AVFoundation 的系統權限。每次 await 後複查一次性 ticket、取消、scene、generation 及選擇；只有全部符合才回 WebKit `.grant`。不會自動授權，不交出無法追蹤最後決定的 `.prompt`，不記住站點許可。JS dialog 不能覆蓋尚未完成的 native consent。

系統授權 alert 可能造成 inactive：不接受新的請求，不 grant，停止既有擷取，待 active 與兩種停止完成後再次核對。background、畫面離開、切 profile、導航、失效、程序終止或 120 秒期限，都使 pending callback 一次性 deny。舊系統回答不能 grant 或繼續要求第二種裝置權限；既有 OS alert 不能由 App 強制關閉。

離開或背景切換不再 load 空白頁，也不自動 reload 根網址，保留原 DOM／未送文字／檔案 input 元素；同時請 WebKit 停止相機及麥克風。真正 logout／session invalidate 繼續銷毀文件。OS 終止網頁程序、使用者重載或網站自己的行為仍可能遺失未存資料，本修補不是草稿持久化。停止為非同步 API；KVO 與 stop callback 不是零時間差、硬體或跨 native audio 完全釋放證明。

來源仍使用 native frame/origin，WebKit 未提供本實作可比對的完整文件身分憑證，不能宣稱識別所有同 URL 舊 frame 遲到事件。`.grant` 後 WebKit 的許可重用、真實 capture 停止與競態仍需 OS 驗收。

## 定位

三種 App plist 與 en／zh-Hant（含 zh-Hans fallback）補上 `NSLocationWhenInUseUsageDescription`，封裝驗證將缺少用途說明視為失敗。保留 iOS WebKit 的原生網站定位授權路徑；不使用私有 API、不注入座標 bridge、不啟動全域 CLLocationManager、不要求 Always／背景定位。只補用途說明不代表已實測 GPS、網站請求或定位拒絕；最低 iOS 17 至 26 不假稱有 iOS 27 才提供的新 geolocation delegate。

參考：Apple [media delegate](https://developer.apple.com/documentation/webkit/wkuidelegate/webview(_:requestmediacapturepermissionfor:initiatedbyframe:type:decisionhandler:))、[AVCaptureDevice requestAccess](https://developer.apple.com/documentation/avfoundation/avcapturedevice/requestaccess(for:completionhandler:))；[WebKit 的 iOS geolocation provider](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/ios/WKGeolocationProviderIOS.mm)。最新 upstream 來源不是所有已發布 iOS 版本的 runtime 證據。

## 測試範圍

`check_bot_web_media.sh` 是純 Swift gate／callback 狀態斷言。新增 `BotWebMediaLifecycleTests` 使用真 WK local HTML、真 WKFrameInfo、安全 HTTPS identity 與假系統授權回答，透過實際 delegate 驗證 consent、單次 callback、雙裝置順序、inactive、background、leave、same-URL 導航、selection、iframe 和 invalidate，以及同 DOM 草稿／input 元素保留。沒有真的呼叫 getUserMedia、系統 picker、相機或麥克風，不能當 OS prompt／檔案選擇或 TLS 證據。授權注入只編入 DEBUG Simulator。

真機仍需：相機／麥克風允許／拒絕與設定撤銷、提示未回答就切服務或背景、返回畫面與 stop callback 時序、錄音中開系統選檔／取消後草稿、選取檔案實際上傳、定位允許／拒絕／關閉定位、原生語音互斥與音訊路由。未用 Android 的結果替代。
