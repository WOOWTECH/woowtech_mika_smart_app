# iOS 簽章盤點＋分享進來規格＋Share Extension 設計（12/27）

只讀查核加上本分支的骨架。沒有建置、沒有推送、沒有碰實機。每條附出處，查不到的寫「沒查到」。

---

## (a) 簽章設定盤點

### 現在有的

| 項目 | 現況 | 出處 |
|---|---|---|
| 簽章方式 | 自動簽章（Automatic）。發行時腳本在暫存專案裡改成手動 | ios/project.yml:16；release_ios.py:173-197 |
| 團隊 ID | 建置設定（project.yml、entitlements）裡沒有，發行時只從 secret `IOS_TEAM_ID` 讀。但 repo 裡的舊文件已經出現過這個 ID（公開 repo，原本就這樣；這份文件不重寫它） | release_ios.py:36-40,195；git grep DEVELOPMENT_TEAM 只有這一處；docs/IOS_DISTRIBUTION.md 等 3 份舊文件 |
| App bundle id | io.woowtech.assistant | project.yml:159；release_ios.py:25 |
| 通知擴充元件 | io.woowtech.assistant.NotificationService，有自己的 Info.plist 和 entitlements，只用擴充元件可用的 API | project.yml:175-189 |
| App entitlements | aps-environment=development（匯出時改 production）；鑰匙圈群組 `io.woowtech.assistant` 和 `push-preview` | Configuration/WoowAssistant.entitlements:4-12 |
| 通知擴充元件 entitlements | 只有 push-preview 鑰匙圈群組 | Configuration/BotNotificationService.entitlements:5-7 |
| 描述檔 | App 和通知擴充元件各一張，不接受萬用描述檔 | release_ios.py:115-150；IOS_DISTRIBUTION.md:94 |
| 發行檢查 | App 必須是 production 推播；擴充元件版號要跟 App 一樣；PlugIns 只能有一個 .appex | release_ios.py:141,225-232,388-396 |
| 加密聲明 | ITSAppUsesNonExemptEncryption=false | Info-Release.plist:13-14 |

### 送審前還缺的

1. **GitHub 上的簽章 secret 全部沒有。** 12/27 用 gh api GET 查，repo 只有 6 個 secret，沒有 IOS_*，也沒有上傳用的 ASC_*（名稱清單見 ios/docs/IOS_DISTRIBUTION.md:89-96）。
2. **ios-release.yml 不在 main。** 00703457 和 e1606772 都沒有，只有 ae94b6dc 有。
3. **沒有 App Group。** repo 裡找不到 com.apple.security.application-groups（本分支只在模擬器預覽用的 entitlements 加了，見 (d)）。
4. **推播還沒接上。** WOOW_FIREBASE_APP_ID 是空的（project.yml:23），WoowFeatureBotPush=false（Info-Release.plist:53-54），Configuration/Private 不存在所以沒有 GoogleService-Info.plist（project.yml:134-139 設成選用）。APNs 金鑰要 owner 建（N06）。
5. **分享擴充元件的身分還沒有**：沒有 App ID、描述檔、對應的 secret。
6. **發行腳本只認一個擴充元件**：configure_signing（:208）、verify_app（:388-390）、verify_signed_entitlements（:303-304,323-327,341）、generate_project（:518-519）、resolve_and_verify_settings（:543-554）都寫死。文件也寫「未知的 App extension 明確拒絕」（IOS_DISTRIBUTION.md:75）。
7. 通知擴充元件 Info.plist 的顯示名稱是英文 Bot notifications（Configuration/BotNotificationService/Info.plist:5），使用者一般看不到，不影響送審。

---

## (b) Play 版的「分享進來」：實際規格

### 事實
- **Play .10（e1606772）沒有分享進來。** 正式 manifest（main、woowtech）沒有 SEND／SEND_MULTIPLE。MainActivity 只有 MAIN/LAUNCHER（e1606772:app/src/main/AndroidManifest.xml:78-87）。SEND 只出現在 androidTest 的測試 manifest。
- 預覽版 .38（7beac37b）也一樣。Android 線事實檔也這樣寫（arch-facts-20261225.md:30）。
- Play 有的是**分享出去**：BotWebShareChooserActivity、BotWebShareChosenReceiver、BotWebShareProvider（main AndroidManifest.xml:152-160）。規則在 BotWebSharePolicy：最多 4 個檔、單檔 2 MB、合計 4 MB，只收 png／jpeg／pdf／txt／csv，文字最多 8192 bytes，網址只收 https（BotWebSharePolicy.kt:9-17,29,39-44）。
- woowtech 版有 URL scheme `io.woowtech.assistant://open`，給 BrowserOpenActivity（e1606772:app/src/woowtech/AndroidManifest.xml:48-61）。iOS 的 Info plist 沒有 CFBundleURLTypes（git grep 0 筆）。

### 8a 決定原文（Android 線 12/25）
> 做「從別的 App 分享進來」：先選送給「這台裝置的 Mika」或某個 woowtechbot 服務；送服務時開網站帶入，網站接收端交網站線。

出處：Android 線 12/25 的 decisions-20261225.md:34（本機交接資料，不在 repo；第 11 題「手動分享對話或檔案走 8a」在同檔 :39）。

### 可以拿來當上限的數字（8a 本身沒寫）

| 目的地 | 現有上限 | 出處 |
|---|---|---|
| 這台裝置的 Mika（聊天附件） | 最多 9 個；單檔 200 MB；要留 500 MB 空間；每段對話 4 GB | AttachmentMessage.kt:82-83；Attachments.kt:23-25；iOS 已照抄：ChatAttachmentModels.swift:33-38 |
| woowtechbot 網站（檔案選擇器） | 最多 16 個 | arch-facts-20261225.md:18 |
| 網站接收分享的入口 | 還沒有，交給網站線 | 交接補充頁「約定裡至少要有：分享進來…（還沒有）」 |
| 文字長度 | 聊天草稿上限沒查到 | git grep 沒找到 |

### 建議規格（等 Android 線確認，iOS 不先定案）
- 收：文字、單一網址、圖片、影片、一般檔案。一次最多 9 項，單檔 200 MB。
- 一定先選目的地：這台裝置的 Mika，加上可以選的服務（和「切換助理／服務」畫面一樣）。
- 送到 Mika：檔案放進附件列，文字和網址接在草稿後面，**不自動送出**，然後切到聊天。
- 送到服務：等網站入口和約定（N02）。在那之前服務那幾列先停用並說明原因。
- 取消：整筆刪掉。

---

## (c) iOS Share Extension 設計

### 名稱和身分
- target：`AssistantShareExtension`（app-extension）
- bundle id：`io.woowtech.assistant.ShareExtension`（命名照 NotificationService，project.yml:185）
- App Group：`group.io.woowtech.assistant`，用 build setting `WOOW_SHARE_APP_GROUP` 帶入
- 擴充元件的 entitlements 只放 application-groups，不放鑰匙圈、不放推播。

### 資料怎麼交給主 App
1. 擴充元件用 NSItemProvider 讀資料。檔案用 `loadFileRepresentation` 拿暫存網址，在 callback 裡直接複製到 App Group 的 `ShareInbox/incoming/<id>/`，不整個讀進記憶體。
2. 最後寫 `manifest.json`，再把整個資料夾改名到 `ShareInbox/pending/<id>`。主 App 只讀 pending，不會讀到寫一半的資料。
3. 擴充元件顯示「已存好，打開渥屋助理選擇要送給誰」，按完成就結束。
4. 主 App 在 scenePhase 變 active 時（ContentView.swift:195）讀 pending，跳出選目的地畫面；啟動時清掉超過 24 小時的舊項目（建議值，照 WoowAssistantApp.swift:18 的做法）。
5. **不用 URL scheme 從擴充元件打開 App。** 依 Apple App Extension 說明，只有 Today 小工具能叫系統打開主 App（這次沒上網重新核對）；硬繞 responder chain 有審查風險。

### NSExtensionActivationRule（用 dictionary，不用 TRUEPREDICATE）
```
NSExtensionPointIdentifier = com.apple.share-services
NSExtensionPrincipalClass  = $(PRODUCT_MODULE_NAME).ShareViewController
NSExtensionAttributes:
  NSExtensionActivationRule:
    NSExtensionActivationSupportsText = YES
    NSExtensionActivationSupportsWebURLWithMaxCount = 1
    NSExtensionActivationSupportsImageWithMaxCount = 9
    NSExtensionActivationSupportsMovieWithMaxCount = 9
    NSExtensionActivationSupportsFileWithMaxCount = 9
```
合計最多 9 項，由擴充元件的程式再擋一次。規則放在 `NSExtension` › `NSExtensionAttributes` 底下（調查原稿寫成直接放在 NSExtension 底下，骨架照 Apple 慣用的位置放）。

### 和 12/25 第 4 題的衝突：分兩階段
擴充元件只要包進 App，系統分享面板就會出現它，沒辦法在執行時關掉。所以：
- **A 階段（現在，不用等 Android）**：另開 `ios/project-share-preview.yml`，照 project-xcode16-validation.yml 用 include。擴充元件只放進模擬器版。正式的 project.yml、entitlements、發行腳本都不動。
- **B 階段（Play 也有分享進來之後）**：把擴充元件放進正式 project.yml，主 App 加 App Group，改 release_ios.py、test_release_ios.py、ios-release.yml 和 IOS_DISTRIBUTION.md（第 75、83、94、116 行）。owner 要先在 Apple 開發者後台建好 App Group、App ID 和描述檔，GitHub 多一個 `IOS_SHARE_EXTENSION_PROVISION_PROFILE_BASE64`。

---

## (d) 本分支已建的 A 階段骨架

全部**只被 `ios/project-share-preview.yml` 引用**。正式的 `project.yml`、`Package.swift`、`WoowAssistant.entitlements`、`release_ios.py` 都沒動，所以正式版、現有 CI（project.yml、project-xcode16-validation.yml）都不會編譯或包含這些檔。

| 檔案 | 內容 |
|---|---|
| `ios/project-share-preview.yml` | include project.yml；專案名稱改成 WoowAssistantSharePreview（在 ios/ 直接 generate 也不會蓋掉正式的 WoowAssistant.xcodeproj；ios/.gitignore 已加上它），檔頭寫了用法；加 AssistantShareExtension target；加進 WoowAssistant 的依賴；App 改用 SharePreview 的 entitlements；`SUPPORTED_PLATFORMS: iphonesimulator`；`WOOW_SHARE_APP_GROUP` |
| `ios/Sources/ShareExtension/ShareViewController.swift` | 擴充元件主類別：清過期項目 → 讀 inputItems → ShareItemLoader 寫進 incoming → 顯示 SwiftUI 確認畫面 → 按「完成」才 commit 到 pending 並 completeRequest；按「取消」刪掉 incoming 並 cancelRequest。讀取還沒完成時按「取消」也一樣：停掉讀取的 Task（下一項之前就停）、刪掉 incoming，Task 結束時再刪一次留下的東西；讀取失敗也會刪掉 incoming，不留給 24 小時清理 |
| `ios/Sources/ShareExtension/ShareItemLoader.swift` | 依類型讀網址（只收 http／https）、資料檔（圖片、影片、文件）、純文字；檔案在 callback 裡複製；檢查單檔 200 MB、剩餘空間 500 MB＋檔案大小、最多 9 項；記錄拒收原因（太大、太多、空間不足、讀不到、不支援）。文字長度沒設上限（Play 也沒查到）。類型判斷是 A 階段的暫定規則：同時登記圖片和 public.url 的項目會被當成網址；public.html、public.rtf 這類非純文字會存成檔案。要等 8a 定案再用 ShareInboxTests 固定 |
| `ios/Sources/ShareExtension/ShareConfirmView.swift` | 小確認畫面（收到幾個、哪些被拒收、「完成」「取消」），中英文用 `Localizable.strings` |
| `ios/Sources/ShareExtension/ShareInbox.swift` | 收件匣格式（ShareInboxManifest：texts、urls、files、rejected）與存放：寫入 incoming、最後寫清單再改名到 pending；讀 pending、刪除、清過期；不用 UserDefaults。檔名上限用 UTF-8 位元組算（240 位元組，保留副檔名；APFS 上限 255），長中文檔名也存得下。舊的 ChatAttachmentNaming 還是用 120 個字元算，搬到共用位置時要統一。之後主 App 要讀時，再搬到兩邊共用的位置（見下） |
| `ios/Sources/ShareExtension/PrivacyInfo.xcprivacy` | FileTimestamp C617.1、DiskSpace E174.1，不追蹤、不蒐集 |
| `ios/Sources/ShareExtension/{en,zh-Hant,zh-Hans}.lproj/Localizable.strings`、`InfoPlist.strings` | 確認畫面的字串和分享面板上的名稱（英文 woowtech agent、中文 渥屋助理；簡中照 owner 11/13 用繁中） |
| `ios/Configuration/ShareExtension/Info.plist` | 見 (c)；版號用 $(MARKETING_VERSION)、$(CURRENT_PROJECT_VERSION) 跟 App 一樣；`WoowShareAppGroup` |
| `ios/Configuration/ShareExtension.entitlements` | 只放 application-groups |
| `ios/Configuration/WoowAssistant-SharePreview.entitlements` | 現有 App entitlements 再加 application-groups |
| `ios/scripts/test_share_preview_entitlements.py` | 純 Python 檢查（預檢的 `test_*.py` 會自動跑到）：預覽版 entitlements 扣掉 App Group 要跟正式版完全一樣；擴充元件只有 App Group；正式的 project.yml 和 entitlements 沒有分享擴充；預覽規格的專案名稱不是 WoowAssistant。B 階段改 project.yml 時，這支要一起改 |

### 刻意沒做的（保守）
- **主 App 那一側沒寫**（ShareInboxController、ShareDestinationSheet、ContentView／WoowAssistantApp 的接線、`AppEditionFeatures.shareIn` 開關、三份 plist 的 `WoowFeatureShareIn`）。這些都會改到正式版會編譯的 Sources/App，這台不能編譯，所以先不動。寫的時候：開關照現有 `WoowFeature*`，Release 設 false，三份 plist 都要明寫（鍵不存在＝開）。
- **ShareInbox 沒放進 Sources/AssistantPersistence。** 放進去會被 Package.swift 和 project.yml 的 AssistantPersistence 自動編譯，影響正式版。主 App 一側開始寫時再搬過去（AssistantPersistence 本來就限定擴充元件可用的 API，project.yml:112-113）。
- 測試（ShareInboxTests、ShareDestinationUITests）沒寫：要在 GitHub runner 跑，觸發要 owner 同意。
- 沒有加 URL scheme。

### 驗證狀態

這台做過的（只有輕量檢查）：
- 每個新 Swift 檔都跑過 `xcrun swiftc -parse`（只檢查語法，**不檢查型別**）。
- 每個新 plist／entitlements／xcprivacy／.strings 都跑過 `plutil -lint`。
- `python3 -I -m unittest discover -s scripts -p 'test_share_preview_entitlements.py'` 4 個全過；`test_ci_full_regression.py` 17 個、`test_ci_simulator_project.py` 6 個全過；`sync_monorepo_workflows.py --check` 通過。

**這台沒辦法驗、也沒有假裝驗過的**（這台沒有 xcodegen，也不能編譯）：
1. 型別檢查和建置：Swift 檔有沒有型別錯誤（例如 Task 裡的 actor 隔離、`ShareItemLoader.prepare` 新的參數）。
2. XcodeGen 合併：include 之後 WoowAssistant 的 `dependencies` 有沒有真的加上擴充元件、`CODE_SIGN_ENTITLEMENTS` 有沒有被覆蓋、`.xcprivacy` 和 `.lproj` 有沒有歸到資源、專案名稱是不是 WoowAssistantSharePreview。
3. App Group 在模擬器能不能用：模擬器用 ad-hoc 簽章（ios.yml:149 是 `CODE_SIGN_IDENTITY=- CODE_SIGNING_ALLOWED=YES`）時，`containerURL(forSecurityApplicationGroupIdentifier:)` 會不會回 nil。回 nil 的話 `ShareInbox.shared()` 會丟 noAppGroup，擴充元件就會一直顯示「沒辦法儲存」。
4. 讀取中按「取消」的行為（停掉 Task、刪掉 incoming）。

在 GitHub macOS runner 怎麼驗（推送和觸發都要 owner 同意；現在沒有工作流程會用到這份規格，要另外加一個手動 scope 或一次性的 job）：
1. 在 ios/ 跑 `xcodegen dump --spec project-share-preview.yml --type json`，確認：targets 裡有 AssistantShareExtension；WoowAssistant 的 dependencies 有它；WoowAssistant 的 CODE_SIGN_ENTITLEMENTS 是 `Configuration/WoowAssistant-SharePreview.entitlements`；name 是 WoowAssistantSharePreview。
2. `xcodegen generate --spec project-share-preview.yml --project <暫存資料夾>`；XcodeGen 不會改寫 INFOPLIST_FILE／CODE_SIGN_ENTITLEMENTS 的路徑，要先把合併後 spec 裡這兩種設定指到的 Configuration/ 檔案複製到 `<暫存資料夾>/Configuration/`（ios.yml 的 share-preview job 會自動做；12/27 第一次 CI 就是缺 ShareExtension.entitlements 而失敗），再用 `xcodebuild -project <暫存資料夾>/WoowAssistantSharePreview.xcodeproj -scheme WoowAssistant -destination 'platform=iOS Simulator,name=<模擬器>' build`，簽章參數照 ios.yml:149。建置過了才算通過型別檢查。
3. 檢查產物：`WoowAssistant.app/PlugIns/AssistantShareExtension.appex` 存在，裡面有 PrivacyInfo.xcprivacy 和三個 .lproj；用 `codesign -d --entitlements :- <appex>` 看到 application-groups。
4. 在模擬器開 App，從「照片」分享一張圖片給「渥屋助理」，按「完成」。用 `xcrun simctl get_app_container booted io.woowtech.assistant groups` 找到 App Group 資料夾，確認 `ShareInbox/pending/<id>/manifest.json` 和 `files/` 裡有東西、`incoming/` 是空的。如果分享畫面顯示「沒辦法儲存」，就是第 3 點的 App Group 回 nil，要改設計（例如模擬器另外處理）再談 B 階段。
5. 再分享一次大檔案，讀取中就按「取消」，確認 `incoming/` 沒有留下資料夾。
6. 跑一次 `swift test` 和現有預檢，確認正式版沒受影響（Package.swift 不會編到 Sources/ShareExtension）。

---

## 要別條線配合
- **Android 線**：定 8a 的細節（類型、上限、文字怎麼處理、送服務的流程）。Play 有了之後 iOS 才進 B 階段。
- **woowtechbot 網站線**：做「接收分享」的入口，寫進「App 跟網站的約定」（N02）。

## 只有 owner 能做的
- Apple 開發者後台：建 App Group、在 App ID 打開 App Groups、註冊分享擴充元件的 App ID、重產和新產描述檔（B 階段）。
- 在 GitHub 設 IOS_* secret（現在一個都沒有）。
- 同意把 ios-release.yml 合進 main。
- 同意在 GitHub runner 跑模擬器測試（A 階段驗收要靠它）。
- APNs 金鑰和 Firebase 的 iOS App（N06）。

## 沒查到或沒驗證的
- 聊天草稿的長度上限。
- 分享擴充元件的記憶體上限，以及「分享擴充元件不能打開主 App」：沒上網核對官方文件。
- XcodeGen 用 include 的合併規則：查了 XcodeGen 2.44.1 的 ProjectSpec 文件（Project > Include 一節）：字典會往下合併、陣列會接在後面、其他值直接覆蓋，要整個換掉才加 `:REPLACE`。所以 preview 規格裡 WoowAssistant 的 `dependencies` 會**加上**擴充元件，`CODE_SIGN_ENTITLEMENTS` 會被覆蓋。本機沒有 xcodegen，沒有實際產生專案驗證。
