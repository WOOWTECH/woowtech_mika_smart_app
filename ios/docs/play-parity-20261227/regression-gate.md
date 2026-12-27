# iOS 完整回歸閘門「0 成功」：根因與修法（12/27）

> 查法：只做唯讀查詢。用了 git、讀檔、`gh api` GET、`gh run view --log-failed`，另外跑了純 Python 的唯讀檢查。沒有推送、沒有觸發 workflow、沒有建置。

## 1. 結論

- 「0 成功」不是單一 bug，是三層問題疊在一起：
  1. 閘門要求 4 台裝置、52 片、28 個 macOS 測試 job 全部通過，任何一片取消、逾時或失敗就紅。
  2. 12/02 以前分支上一直有新的程式或測試錯誤（Firebase 與 Xcode 16.4、編譯錯、分片名單、預檢測試）。查到的到 ae94b6dc 都已修掉。
  3. macOS runner 不夠用。一次完整回歸要 5–10 小時，常在跑完前被取消或被擠掉。真的跑到測試的 8 次，每次都有好幾片 UI 測試失敗或逾時。
- ae94b6dc 本身從來沒跑過完整回歸（`gh api runs?head_sha=ae94b6dc…` total_count=1，只有稽核 run 47514564863）。

## 2. 閘門是什麼

- workflow：`.github/workflows/ios-app.yml`（顯示名 iOS），由 `ios/.github/workflows/ios.yml` 產生（ios-app.yml:1；ios/scripts/sync_monorepo_workflows.py:13）。**不要手改 ios-app.yml。**
- 流程：plan（ubuntu）→ preflight（macOS，跑 swift test 和約 414 個 Python 測試）→ build（Xcode 16.4、26.2 各一個）→ test（28 個 job，max-parallel 9，每個 cohort 55 或 65 分鐘上限）→ gate（ios-app.yml:53-323；ios/scripts/ci_full_regression.py:26-40）。
- gate 一定會執行（always()）。四個上游 job 都要 success，而且 aggregate 的 verified 要是 true（ios-app.yml:280,316-323）。PR 和推送還要求 4 台裝置都在、模擬器都是新建的（ios-app.yml:310；ci_full_regression.py:318-320）。
- 手動觸發時，只要 test_scope 不是 all，gate 一律略過（ios-app.yml:280）。最近 100 次裡 41 次「略過」都是這種，本來就不算閘門。

## 3. 最近 100 次重算（gate：59 failure、41 skipped、0 success）

| 類型 | 次數 | 原因 | 到 ae94b6dc |
|---|---|---|---|
| 整個 run 被取消 | 20 | PR run 和手動 run 同時觸發，之後被取消（API 看不到是誰取消；代理曾為了讓位取消再重排，見 coordination/evidence/mobile-simulator-audit-20261202/priority-reorder.json） | 流程問題，還在 |
| Xcode 16.4 建置失敗 | 13 | firebase-ios-sdk 13.2.0 的 tools 6.2，16.4 解析不了（run 46445163192） | 已修：16.4 走 Xcode16Firebase 鎖檔（ios/scripts/ci_simulator_project.sh:9-20） |
| 預檢錯＋兩邊 Xcode 編譯錯 | 3 | BotNativePairingView.swift:286 對不可變的 error 賦值（run 46775329992） | 已修（同檔:292 改成 self.error） |
| plan 失敗 | 5 | BotMobileCaptureLifecycleUITests 沒有分片 | 已修；本機 plan 通過，28 jobs、52 slices |
| 預檢錯，測試取消或沒跑 | 8 | watchdog 白名單少 4 個 BotMobile* 類別（run 46986908644），以及字元集規則、UI 語言檢查、SkillAuthoringBridgeTests | 已修：c52f5ce6；本機 GateTests 5/5、UI 語言 failed=[] |
| 預檢成功，測試全被取消 | 2 | 被取消 | 流程問題 |
| 有測試結果 | 8 | 每次都有好幾片 incomplete_or_failed_test_selection、shard_timeout 或 summary_or_log_unavailable，iOS 18 和 26 都有 | 沒驗證，要重跑 |

- 測試 job 全期約 391 個，只有 13 個成功，其餘多半被取消。依裝置：iPhone SE 成功 2、失敗 44、取消 52；iPhone 16 Pro Max 成功 5、失敗 34、取消 59；iPhone 17 成功 4、失敗 23、取消 71；iPad 成功 2、失敗 19、取消 77（jobs API 統計）。
- #115 最後一次（run 46986908644，b9011086）：預檢在 test_release_ios17_bootstrap_watchdog 失敗（ios/scripts/ios17_bootstrap_watchdog.py:59-64）。16.4 建置排隊 5 小時拿不到 runner，被取消；測試沒跑。
- SkillAuthoringBridgeTests 的錯（run 46782209624）：之後預檢在 a5920ed2（ae94b6dc 的祖先）成功過，但 ae94b6dc 本身的 swift test 沒跑過，沒驗證。

## 4. 根因

1. **閘門標準高，不能部分通過**：全過才算綠，沒有自動重試（ios/docs/CI_FULL_REGRESSION.md:5,9）。這是刻意的設計，不用改，但流程要配合。
2. **吞吐量**：12/02 18:00 到 12/03 04:00（UTC），全倉庫同時最多 5 個 macOS job，全是 iOS 自己的 workflow。run 46941618931 在 18:33 建立，到 03:37 還有 16 個測試 job 沒開始，整批被取消。唯一成功的 run 43830703277（11/16）跑了約 9.5 小時，第 1 次還有 7 個 job 失敗，是重跑才過的。GitHub 方案上限讀不到，沒查到。
3. **run 越堆越多**：PR 的 concurrency 用 github.sha（ios.yml:43-46；產生出的 ios-app.yml 在 :47-50），新的推送不會取消舊的完整 run。
4. **預檢失敗時測試照跑**：test 只等 plan 和 build（ios-app.yml:191-193，改前），預檢紅了還是花好幾小時跑測試，閘門最後一樣紅。
5. **真的 UI 測試失敗**：12/01 診斷（coordination/evidence/harvey-regression-1201/diagnosis.md）：iPhone SE 667pt 畫面上鍵盤擋住欄位、等待逾時、單案超過 3 分鐘。12/02 的 xcresult 已過期（retention-days: 14），失敗清單只能重跑才拿得到。
6. **ae94b6dc 沒有觸發點**：分支沒有 PR，main（00703457）沒有 ios/ 也沒有 ios-app.yml。只能手動觸發，而且分支要先推上 GitHub。

## 5. 這次在本分支改了什麼

只改第 4 點，因為它根因明確、改法小、不改變閘門標準：

- `ios/.github/workflows/ios.yml` 的 `full-regression-test`：
  - `needs` 改成 `[full-regression-plan, full-regression-preflight, full-regression-build]`。
  - `if` 加上 `needs.full-regression-preflight.result == 'success'`。
- 在 ios/ 底下跑 `python3 scripts/sync_monorepo_workflows.py` 重新產生 `.github/workflows/ios-app.yml`，再 `--check`。
- 代價：測試 job 要等預檢跑完才開始。預檢比建置慢時，整體會晚一點；但預檢紅的時候不再白佔 28 個 macOS job。
- 取捨（驗證代理 12/27 提醒，記下來不改程式）：
  - 預檢變成 28 個測試 job 的前置條件。測試開始的時間＝預檢和建置裡比較晚完成的那個，整體時間變成 max(預檢, 建置)＋測試。
  - 預檢如果偶發失敗（不是真的錯），這次 run 就**完全沒有**測試收據可以拿來診斷 UI 測試；以前預檢紅了測試還是會跑，至少留下 receipt。
  - 遇到這種情況：先看預檢的 log 判斷是不是偶發；是的話 `gh run rerun <id> --failed` 重跑一次（要 owner 同意）。要單獨看 UI 測試，用手動 scope（test_scope=ui-xxx），不用等完整回歸。
  - 判斷：預檢紅時 gate 本來就一定紅（gate 要求 PREFLIGHT_RESULT == success），測試跑完也救不回這次 run，所以省下的 macOS 時間比少掉的診斷資料重要。如果之後發現預檢常常偶發失敗，再考慮改回來。
- 閘門的判斷不變：gate 仍然 always() 執行、仍然要求四個上游都 success。預檢紅時，test 會被略過（skipped），gate 照樣紅。

輕量檢查結果寫在 commit 訊息和本檔第 8 節。

## 6. 還沒改、要人決定的

1. **PR 的 concurrency 改用 PR 編號**（ios.yml:43-46）：讓新推送取消舊的完整 run。這和第 44 行註解原本的設計（每個版本保留自己的證據）相反，要團隊確認。這次沒改。
2. **縮小 PR 的回歸範圍**（例如 PR 只跑 iOS 26.2 iPhone＋iPad，四台只在送審候選版跑）：會影響 12/25 決定第 6 題「送審版完整回歸要真跑過一次」的執行方式，由 owner 決定。這次沒改。
3. **ios/docs/CI_FULL_REGRESSION.md 補流程規則**：實際耗時 5–10 小時、一次只跑一個、跑的時候不要取消、失敗 job 允許重跑一次、產物 14 天內下載保存。內容先記在本檔，等規則被確認再寫進那份文件。
4. **UI 測試**：要等新的 run 出來，再依 receipt 逐片修。用聚焦 scope 迭代（test_scope=ui-xxx，搭配 compact_only 或 current_only）。

## 7. 修好後怎麼驗證

本機（輕量，可以做）：
- `cd ios; python3 scripts/sync_monorepo_workflows.py --check`
- `python3 scripts/ci_full_regression.py plan --output <暫存>/full-plan.json` → jobs 28、slices 52
- `python3 -m unittest discover -s scripts -p 'test_ci_full_regression.py'`

GitHub（要 owner 同意推送和觸發）：
1. 推送分支 `ios/play-parity-groundwork-20261227`。
2. 先跑單機：`gh workflow run ios-app.yml --repo WOOWTECH/woowtech_mika_smart_app --ref ios/play-parity-groundwork-20261227 -f test_scope=all -f current_only=true`。
3. 看結果：full-regression-gate 要 success，產物 ios-full-gate-<id> 的 full-aggregate.json 要 `"verified": true`。
4. 四台完整版：拿掉 current_only，加 `-f fresh_simulator=true`。預計 5–10 小時，這段時間不跑別的 iOS macOS workflow。
5. 少數 job 失敗時，先看 receipt，再 `gh run rerun <id> --failed` 一次（也要 owner 同意）。

## 8. 本機檢查紀錄（12/27）

在 ios/ 底下執行，結果：
- `python3 -I scripts/sync_monorepo_workflows.py` → Generated 5 iOS workflows；只有 `.github/workflows/ios-app.yml` 有變（其他 4 份產出相同）。
- `python3 -I scripts/sync_monorepo_workflows.py --check` → Checked 5 iOS workflows。
- `python3 -m unittest discover -s scripts -p 'test_ci_full_regression.py'` → 17 tests OK（含 test_workflow_two_prebuilds_and_bounded_test_only_jobs 的結構檢查）。
- `python3 -m unittest discover -s scripts -p 'test_ci_simulator_project.py'` → 6 tests OK。
- `python3 scripts/ci_full_regression.py plan --output <scratchpad>/full-plan.json` → jobs 28、slices 52。
- 用 PyYAML 解析 ios.yml 和 ios-app.yml，`full-regression-test` 的 needs 與 if 都如預期。
- 這台沒有 actionlint，沒跑。真正的效果要在 GitHub 上跑一次才知道。

## 9. 沒查到的

- 是誰取消了那 20 次 PR run（API 看不到）。
- GitHub 方案的 macOS 並行上限（gh 沒有 admin:org 權限）。
- ae94b6dc 的 swift test 和 UI 測試現在會不會過（這台不能建置，CI 也沒跑過）。
