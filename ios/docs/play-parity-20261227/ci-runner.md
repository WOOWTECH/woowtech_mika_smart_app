# 渥屋助理 iOS：GitHub 模擬器測試工作流程盤點（12/27）

查法：只做唯讀查詢（git show、讀檔、gh api GET）。沒有觸發、重跑任何 workflow，沒有推送。

## 1. 結論
- **只推新分支：iOS 工作流程一個都不會跑。** ios-app.yml 的 push 只認 main（.github/workflows/ios-app.yml:7-9）。佐證：遠端分支 ios/appstore-prep-1204 早就指向 ae94b6dc，GitHub 上這個 commit 的 push 執行紀錄是 0 筆（gh api actions/runs?head_sha=ae94b6dc&event=push）。
- **開 PR 才會自動跑完整模擬器回歸**（ios-app.yml「iOS」），不用任何 secret。
- **手動派送**（workflow_dispatch）可以從分支跑 ios-app.yml 或 ios-mobile-capability-audit.yml，但分支要先在 GitHub 上。
- **沒有能產生 App Store 截圖的工作流程。**
- 推送、開 PR、觸發 workflow 都要 owner 同意。

## 2. 各 iOS 工作流程（ae94b6dc 版本）
| 檔案 | 觸發 | runner | 內容 | secret |
|---|---|---|---|---|
| ios-app.yml「iOS」 | PR（改到 ios/** 或 ios-*.yml）、push 只認 main、手動 | macos-15；未簽章實機版 macos-15-intel；plan 和 gate 用 ubuntu | PR／`all`：完整回歸＝2 個建置＋28 個測試 job；手動可選局部範圍、iPad 候選 | PR 不用；live-model／live-mcp 只在手動＋ref 是 main 或 ios/integrate-woow-assistant 時才用（ios-app.yml:693-712） |
| ios-mobile-capability-audit.yml | 只能手動（23 種範圍） | macos-15 或 macos-15-intel | team-delivery：iPad A16 iOS 26.2 跑 focused／remaining-wk／remaining-ui＋core＋未簽章實機版 | 不用 |
| ios-release.yml | 只能手動（8 種模式） | macos-15-intel／macos-15／自架 | 簽章、匯出、TestFlight、iOS 17 實測 | IOS_SIGNING_*、IOS_PROVISION_*、IOS_TEAM_ID、ASC_* 等（ios-release.yml:109-175） |
| ios-live-model.yml／ios-live-mcp.yml | 被 ios-app 呼叫、手動 | macos-15 | 真模型、真 HA MCP | WOOW_MODEL_TEST_*、WOOW_HA_MCP_TEST_URL |
| ios-skill-share-android-core.yml | PR（改到 ios/Sources/AssistantSkills 等）、手動 | macos-15 | Swift 匯出 → Android 匯入 | 不用 |
| ios-firebase-xcode16-candidate.yml | 手動；PR 只認 base 是 ios/team-1129/codex-integrate | macos-15 | Firebase Xcode 16 | 不用 |
| ios-android-ui-reference.yml | 只能手動 | ubuntu | 參考資料 | 沒查 |

出處：各檔的 `on:` 和 `runs-on:`（.github/workflows/*.yml）。

## 3. 完整回歸的內容（ios-app.yml）
- 4 台模擬器：iPhone SE 第 3 代（iOS 18.5、Xcode 16.4）、iPhone 16 Pro Max（iOS 18.5、Xcode 16.4）、iPhone 17（iOS 26.2、Xcode 26.2）、iPad A16（iOS 26.2、Xcode 26.2）（ios/scripts/ci_full_regression.py:15-20）。
- 每台 7 組：ui-startup／ui-documents+ui-memory-tools／ui-workspace+ui-browser／ui-learning+ui-language+ui-notifications+core／ui-memory／ui-mcp+ui-archive／ui-chat（ci_full_regression.py:24-31）。
- scheme 都是 WoowAssistant，用 test-without-building，不平行，每案例上限 300 秒（ui-workspace、ui-learning 420 秒）（ci_full_regression.py:192-200）。
- PR 一定用全新的模擬器（ci_full_regression.py:320）。
- 測試方法靜態計數：ios/Tests 共 1286 個 `func test`，其中 UI 測試 238 個（grep，不是實際執行數）。
- 本分支把測試 job 改成等預檢通過才開始（見 regression-gate.md 第 5 節）。

## 4. 歷史表現（gh api GET）
- 「iOS」共 406 次執行。最近 100 次（11/30～12/02）：PR 失敗 25、取消 34、**成功 0**；手動成功 10（中位數 49 分）、失敗 22。
- PR 失敗那批：中位數 113 分、平均 138 分、最長 386 分。
- 歷來 PR 成功只有 1 次：run 43830703277（11/16，ios/1.0.1-reply-limit）。整個 run 從建立到結束約 9.5 小時（created 08:22:38Z、updated 17:51:23Z）；它跑了 2 次 attempt（run_attempt=2），第 2 次從 16:18:30Z 開始，約 93 分。28 個測試 job 是兩次 attempt 合計才全過，第 2 次很可能只重跑失敗的 job（gh api GET runs/43830703277）。
- 最近一次 PR 執行 46986908644（12/02）：preflight 失敗、Xcode 16.4 建置被取消、測試沒跑、gate 失敗。

註：regression-gate.md 說「唯一成功的 run 43830703277 跑了約 9.5 小時」，和上面的「第 2 次 attempt 約 93 分」不衝突：前者是整個 run，後者只算最後一次 attempt。12/27 驗證代理已用 API 核對兩個數字。

## 5. run 47514564863（ae94b6dc）
- 工作流程是 ios-mobile-capability-audit.yml，**不是** ios-app.yml；手動派送，分支 ios/appstore-prep-1204，結果 success。
- 時間：12/05 11:27:31Z～12:38:54Z，約 71 分。
- 工作：team-delivery-core 約 3.5 分、team-delivery-unsigned-device 約 24 分、team-delivery-simulator 約 71 分，都在 macos-15-intel；bot-mobile 被略過。
- 附件：API 回空清單，可能已過 14 天保存期。
- 測試數量：從 API 查不到。本機交接資料（不在 repo）裡 12/06 的狀態檔記「模擬器 196、核心 168 全過」，作者寫明沒逐項重驗。程式裡寫死的是 focused 18 個、team 60 個和「all196」（ios/scripts/ci_team_thirty_delivery.py:85-89）。
- 這個工作流程最近 73 次只成功 15 次（中位數 19 分）。
- GitHub 上 ae94b6dc 只有這一次執行。

## 6. 推新分支會怎樣
- **只推送**：ios-app、woowtech、ci 都不跑；兩個 relay 工作流程要改到 tools/*relay* 才會跑，本分支沒有。⇒ 不會跑任何模擬器測試。
- **開 PR**：ios-app 跑完整回歸＋未簽章實機版，不用 secret。對 main 開的話，main 沒有 ios/，所以 ios-skill-share-android-core 也會跑，woowtech、ci、apporo、apporo-alignment 這些 Android 工作流程也全會跑。建議對 ios/appstore-prep-1204 開 draft PR，差異只有本分支的新 commit。
- **不會有截圖**：完整回歸只上傳 xcresult 和收據。

## 7. 截圖
- 沒有工作流程能產生 App Store 截圖。現有的只有測試附件匯出：ios-app.yml:646-649（build-and-test）、ios-release.yml:278,296（ios17）；prepare_simulator_ui.py:213 用 simctl 拍預檢圖。
- 規格和場景已列在 ios/docs/appstore-release-readiness-20261204.json:317-362：iPhone 1179x2556、iPad 13 吋 2064x2752 或 2048x2732、5 個場景、只用合成示範內容，狀態「等最終候選版實拍」。
- 要做就得新寫 XCUITest 截圖測試和工作流程，內容要等 iOS 對齊 Play 的最終畫面定案。

## 8. 其他注意
- ios-release.yml、ios-live-model.yml、ios-live-mcp.yml、ios-android-ui-reference.yml 從沒在 GitHub 登記過（gh api actions/workflows 裡沒有），目前不能直接手動派送。對照：capability audit 是早期版本有 push 觸發（只認 ios/mobile-capability-audit-1202）才登記成功（git show 69b9cf3e:.github/workflows/ios-mobile-capability-audit.yml:1-5）。要登記得暫時加 push 觸發或放上預設分支，都要 owner 決定。
- main（00703457，12/01）完全沒有 ios-*.yml，也沒有 ios/。ae94b6dc 和 main 的分歧點是 de5be358（11/11）。
- 本分支新增的 `project-share-preview.yml` 沒有任何工作流程會用到；要測要另外加手動 scope（之後再做，觸發要 owner 同意）。

## 9. owner 可以直接貼回的話
- 「同意把 ios/play-parity-groundwork-20261227 推到 GitHub（不開 PR、不合併）」
- 「同意在 groundwork 分支手動跑 ios-app.yml：先 test_scope=all current_only=true，綠了再跑四台完整版；失敗的 job 可以重跑一次」
- 或：「同意推送 ios/play-parity-groundwork-20261227 並對 ios/appstore-prep-1204 開 draft PR，只為了跑 CI」
