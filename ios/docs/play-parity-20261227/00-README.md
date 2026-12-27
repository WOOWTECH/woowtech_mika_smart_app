# iOS 對齊 Play 版：底層準備（12/27 本機草稿）

## 先看這裡

- 這是 **2026-12-27 的本機草稿**，在本機分支 `ios/play-parity-groundwork-20261227`（基底 ae94b6dc）。沒有推上 GitHub。
- **沒有編譯驗證。** 這台 Mac 磁碟不到 21 GiB、審查容器在跑，不能跑 xcodebuild、swift build／test、模擬器、型別檢查。只做了輕量檢查（git、讀檔、`xcrun swiftc -parse`、`plutil -lint`、純 Python 腳本）。
- 依據：owner 12/25 的決定（decisions-20261225.md「iOS 平台題」第 1～8 題；這份在本機交接資料裡，不在 repo）。iOS 要跟 Google Play 版一模一樣，只差平台；308（ae94b6dc）不送審；等 Android 驗收後跟上；等待期間只做底層（第 7 題）。
- 內容來自 12/27 五支唯讀調查（差異表、完整回歸、簽章與分享擴充、上架資料、GitHub runner）。調查只讀原始碼和 GitHub API（GET），沒有畫面實測。

## 各檔

| 檔案 | 內容 |
|---|---|
| [platform-diff.md](platform-diff.md) | Play 0.1.37-play.10（e1606772）對 iOS ae94b6dc 的平台差異表、現有與建議的功能開關 |
| [regression-gate.md](regression-gate.md) | 完整回歸閘門「0 成功」的根因、這次改了什麼、還要做什麼 |
| [signing-and-share-extension.md](signing-and-share-extension.md) | 簽章盤點、「分享進來」的規格現況、Share Extension 設計與這次建的骨架 |
| [store-materials-draft.md](store-materials-draft.md) | 審查備註草稿、App Privacy、隱私頁要改的地方、截圖清單、版號建議 |
| [ci-runner.md](ci-runner.md) | GitHub 上的 iOS 工作流程盤點：什麼情況會跑、跑什麼、歷史成功率 |

## 這個分支做了什麼（本機 commit，未推送）

1. 這份文件夾。
2. 完整回歸：`ios/.github/workflows/ios.yml` 的測試 job 改成等預檢通過才開始，並重新產生 `.github/workflows/ios-app.yml`。詳見 regression-gate.md。
3. 分享擴充 A 階段骨架：另開 `ios/project-share-preview.yml`（只給模擬器，專案名稱 WoowAssistantSharePreview，不會蓋掉正式專案），加擴充元件的 Swift 檔、Info.plist、entitlements。正式的 `project.yml`、正式 entitlements、發行腳本都沒動，所以正式版不會包含它。詳見 signing-and-share-extension.md。
4. 驗證意見的修正（12/27 第二輪）：讀取中按「取消」也會停掉讀取並刪掉暫存資料夾；檔名上限改用 UTF-8 位元組算；新增 `ios/scripts/test_share_preview_entitlements.py`，檢查預覽版 entitlements 跟正式版只差 App Group、正式的 project.yml 沒有分享擴充；文件事實更正、拿掉本機路徑。
5. 開關與對齊 Play（12/27 下午，owner 12/27 透過 cluster1 轉達採用「(c)3 全照建議」）：
   - 允許助手改自己的設定（B4e）照 Play 加回：「設定 › 任務執行」，預設關，打開後只能改外觀。
   - 一般瀏覽器網頁的相機麥克風（F4）：上架版 DenyPageMedia 改 true，跟 Play 一樣一律拒絕。
   - 5 個 iOS 獨有功能用新開關在上架版關掉：OfficeFiles（D9）、ReplyExport（D5）、LocalAudio（C7、D3）、SearchEngineChoice（F3）、LANModelHTTP（C3）。三份 plist 都寫：Release、Debug 關，WoowtechBot 開。
   - 空對話範例（D1）維持家庭情境、提示列（G11）保留，都不改程式。ShareIn 開關這次不做。
   - commit：ebd3bf4a3、21b86d25c、bd4261d96、b38f56a82、a50b48969。細節見 platform-diff.md 第十、十二節。
   - **都是本機實作，沒有型別檢查、沒編譯、沒實測**，要等推上 GitHub、runner 跑過才算數。
6. 這份文件夾配合第 5 點更新（platform-diff.md、store-materials-draft.md 的審查備註和隱私頁段落）。

## 要等 Android 驗收的

- 「分享進來」的細節規格（類型、上限、文字怎麼處理、送服務的流程）和 B 階段（放進正式版）。Play 現在沒有這個功能。
- 設定頁呈現方式、任務執行頁、App 自己的錯誤頁、新增服務的用詞、「在瀏覽器開啟服務網站」。差異表中「等 Android＝是」的列。（剪貼簿 G7 12/28 改以已上架的 Play .10 e1606772 為準，本機已改、未編譯。）
- iOS 要對齊的 Play 版號（.10 或之後的版本），以及截圖畫面。

## 要 owner 本人做或決定的

- 推送這個分支到 GitHub、觸發 GitHub workflow（模擬器測試、完整回歸都要靠 runner）。
- （已定）3 件和舊決定衝突的事、G11 提示列、5 個 iOS 獨有功能：owner 12/27 透過 cluster1 轉達採用「(c)3 全照建議」，做法見上面第 5 點。
- 12/27 晚已改（本機、未建置）：上架版相機和麥克風的權限說明改成只講 woowtechbot 服務網站（platform-diff.md F4，1ce3ef264）；隱私頁源碼在 relay/ios-privacy-on-play-20261207 補了 OpenRouter 段並對齊關掉的功能（d72d99956，未部署，要等對齊版上架才部署；Bot 版共用同一連結，部署前要決定）。
- PR 的 concurrency 要不要改成「新推送取消舊 run」、PR 的完整回歸範圍要不要縮小。
- APNs 金鑰、Firebase iOS App、Apple 開發者後台的 App Group／App ID／描述檔、GitHub 的 IOS_* secret、ios-release.yml 合進 main。
- 隱私頁源碼推上 GitHub、之後改版部署。
- 審查用的登入（0035）、PaaS 審查實例，要 owner 在網站線／PaaS 線對話授權。

## 規則提醒

- repo 是公開的，這裡不放密碼、金鑰、配對碼、email、本機路徑。引用本機交接資料時只寫檔名，並註明「不在 repo」。
- 每個事實都附出處（檔案:行號 或 commit）。查不到的寫「沒查到」。
- 調查時的暫存檔（例如 jobs.tsv）放在當時的 scratchpad，不會長久保存；數字以本文為準。
