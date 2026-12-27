import XCTest
import AssistantBrowser
@testable import AssistantMCP
import AssistantPersistence
@testable import WoowAssistant

/// Play's 執行過程 and 來源 pages (RunTimelineScreen, SourceScreen; D10 in docs/play-parity-20261227/platform-diff.md):
/// what a turn's run record keeps, how it ends, the latest 30 on this device, and Play's wording for it.
@MainActor final class RunTimelineTests: XCTestCase {
    private var folder: URL!
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() {
        super.setUp()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("woow-run-timeline-" + UUID().uuidString)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
        super.tearDown()
    }

    private let page = URL(string: "https://www.104.com.tw/job/a")!

    private func webResult(_ status: ChatWebTaskResult.Status) -> ChatWebTaskResult {
        let steps = [
            ChatWebStep(id: 1, kind: .open, site: "104.com.tw", title: "職缺 A", url: page, succeeded: true, toolMilliseconds: 800),
            ChatWebStep(id: 2, kind: .read, site: "104.com.tw", title: "職缺 A", url: page, succeeded: true),
            ChatWebStep(id: 3, kind: .confirm, site: "104.com.tw", title: "送出", url: page, succeeded: false,
                        modelMilliseconds: 1_200, retryMilliseconds: 500),
        ]
        return ChatWebTaskResult(status: status, answer: "月薪 60,000 元", reason: nil, stop: nil, error: nil,
                                 sources: [ChatWebSource(id: 1, title: "職缺 A", url: page, site: "104.com.tw")],
                                 pagesRead: [], steps: steps, modelCalls: 2, evidence: [2: "  月薪 60,000 元  "])
    }

    func testTurnEndsAsPlaysOutcomes() {
        let draft = RunTimelineDraft(goal: "幫我找職缺", startedAt: start, stepLimit: 30)
        let id = UUID()
        let answered = draft.finished(id: id, outcome: nil, modelCalls: 3, at: start.addingTimeInterval(65))
        XCTAssertEqual(answered.id, id)
        XCTAssertEqual(answered.outcome, .succeeded)
        XCTAssertEqual(answered.modelCalls, 3)
        XCTAssertEqual(answered.stepLimit, 30)
        XCTAssertEqual(draft.finished(id: id, outcome: .failed, modelCalls: nil).outcome, .failed)
        XCTAssertEqual(draft.finished(id: id, outcome: .cancelled, modelCalls: nil).outcome, .cancelled)

        var notDone = draft
        notDone.addWeb(webResult(.notDone))
        XCTAssertEqual(notDone.finished(id: id, outcome: nil, modelCalls: 1).outcome, .failed, "a web task that ended not done")
        XCTAssertEqual(notDone.finished(id: id, outcome: nil, modelCalls: 1).modelCalls, 2, "the web task's own calls are not lost")
        var stopped = draft
        stopped.addWeb(webResult(.stopped))
        XCTAssertEqual(stopped.finished(id: id, outcome: nil, modelCalls: nil).outcome, .cancelled)
    }

    func testWebStepsAndTheSourceWithWhatWasReadThere() {
        var draft = RunTimelineDraft(goal: "幫我找職缺", startedAt: start, stepLimit: nil)
        let toolStep = MCPConversationStep(proposal: MCPConversationProposal(action: .callTool(name: "lookup", arguments: .null)),
                                           result: .null, isError: false)
        draft.addMCP(toolStep, owner: MCPStepOwner(server: "家裡", target: "lookup"), at: start)
        draft.addWeb(webResult(.succeeded))
        let record = draft.finished(id: UUID(), outcome: nil, modelCalls: nil)
        XCTAssertEqual(record.steps.map(\.kind), [.mcpTool, .web, .web, .web])
        XCTAssertEqual(record.steps[1].webKind, "open")
        XCTAssertEqual(record.steps[1].toolMilliseconds, 800)
        XCTAssertEqual(record.steps[3].retryMilliseconds, 500)
        XCTAssertEqual(record.sources.count, 1)
        XCTAssertEqual(record.sources[0].step, 3, "the read step, numbered after the MCP step before the task")
        XCTAssertEqual(record.sources[0].excerpt, "月薪 60,000 元")
        XCTAssertEqual(record.sources[0].url, page)
        XCTAssertEqual(RunTimelineSummary(record).sourcePlace, "104.com.tw")
        XCTAssertEqual(RunTimelineSummary(record).sourceCount, 1)
    }

    func testMCPStepTimesFromTheModelRequestToTheResult() {
        var draft = RunTimelineDraft(goal: "查一下", startedAt: start, stepLimit: nil)
        let step = MCPConversationStep(proposal: MCPConversationProposal(action: .readResource(uri: "file:///notes")),
                                       result: .null, isError: true)
        // The first command came with the chat reply: no model time.
        draft.toolStarted(at: start)
        draft.addMCP(step, owner: nil, at: start.addingTimeInterval(0.25))
        draft.modelRequested(at: start.addingTimeInterval(1))
        draft.toolStarted(at: start.addingTimeInterval(2.5))
        draft.addMCP(step, owner: MCPStepOwner(server: " ", target: "notes"), at: start.addingTimeInterval(3))
        let steps = draft.record.steps
        XCTAssertEqual(steps[0].kind, .mcpResource)
        XCTAssertEqual(steps[0].target, "file:///notes")
        XCTAssertNil(steps[0].modelMilliseconds)
        XCTAssertEqual(steps[0].toolMilliseconds, 250)
        XCTAssertEqual(steps[1].modelMilliseconds, 1_500)
        XCTAssertEqual(steps[1].toolMilliseconds, 500)
        XCTAssertNil(steps[1].server, "an unnamed server is left out")
        XCTAssertFalse(steps[1].succeeded)
    }

    func testStoreKeepsTheLatestAndForgetsDeletedTurns() throws {
        let store = RunTimelineStore(root: folder, keep: 3)
        var ids: [UUID] = []
        for offset in 0..<5 {
            let record = RunTimelineDraft(goal: "第 \(offset) 個", startedAt: start.addingTimeInterval(Double(offset)), stepLimit: nil)
                .finished(id: UUID(), outcome: nil, modelCalls: 1, at: start.addingTimeInterval(Double(offset) + 0.5))
            ids.append(record.id)
            try store.save(record)
        }
        XCTAssertEqual(Set(store.index().keys), Set(ids.suffix(3)), "only the latest by start time stay")
        XCTAssertNil(store.load(ids[0]), "an old record is gone: 這次的記錄已過期")
        XCTAssertEqual(store.load(ids[4])?.goal, "第 4 個")
        XCTAssertEqual(store.load(ids[4])?.endedAt, start.addingTimeInterval(4.5))
        let left = store.delete([ids[4]])
        XCTAssertEqual(Set(left.keys), Set(ids[2...3]))
        XCTAssertEqual(RunTimelineStore.keep, 30, "Play's RunStore keeps 30 runs")
    }

    func testKeysInTheRecordAreMaskedLikePlaysRedactor() {
        // Play Redactor.text: sk-, AIza, AQ. and gh*_ keys become ***, a bearer token Bearer ***.
        let typed = "用 sk-abcdefghijklmnop1234 和 Bearer abcdefgh.1234 查 AIza" + String(repeating: "x", count: 30)
            + " AQ." + String(repeating: "y", count: 20) + " ghp_" + String(repeating: "z", count: 20) + " sk-short"
        XCTAssertEqual(RunTimelineRecord.redacted(typed), "用 *** 和 Bearer *** 查 *** *** *** sk-short")
        let draft = RunTimelineDraft(goal: "金鑰 sk-abcdefghijklmnop1234", startedAt: start, stepLimit: nil)
        XCTAssertEqual(draft.record.goal, "金鑰 ***", "Play RunStore.open keeps Redactor.text(goal)")
        var web = RunTimelineDraft(goal: "查", startedAt: start, stepLimit: nil)
        let steps = [ChatWebStep(id: 1, kind: .read, site: "a.test", title: "token ghp_" + String(repeating: "q", count: 20),
                                 url: page, succeeded: true)]
        web.addWeb(ChatWebTaskResult(status: .succeeded, answer: "好", reason: nil, stop: nil, error: nil,
                                     sources: [ChatWebSource(id: 1, title: "頁", url: page, site: "a.test")],
                                     pagesRead: [], steps: steps, modelCalls: 1, evidence: [1: "key sk-abcdefghijklmnop1234"]))
        XCTAssertEqual(web.record.steps.first?.title, "token ***")
        XCTAssertEqual(web.record.sources.first?.excerpt, "key ***")
    }

    func testRecordsStayOutOfBackupsLikePlay() throws {
        let store = RunTimelineStore(root: folder)
        try store.save(RunTimelineDraft(goal: "查月薪", startedAt: start, stepLimit: nil)
            .finished(id: UUID(), outcome: nil, modelCalls: 1, at: start.addingTimeInterval(1)))
        let values = try folder.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true, "Play sets allowBackup=\"false\"; the privacy page says run records are not backed up")
    }

    func testPlaysWordingForARecord() {
        let copy = RunTimelineCopy(localizer: AppLocalizer(language: .traditionalChinese))
        var draft = RunTimelineDraft(goal: "幫我找職缺", startedAt: start, stepLimit: 2)
        draft.addWeb(webResult(.succeeded))
        let record = draft.finished(id: UUID(), outcome: nil, modelCalls: 2, at: start.addingTimeInterval(65))
        XCTAssertEqual(copy.outcome(record), "辦成了")
        XCTAssertEqual(copy.duration(record), "1 分 5 秒")
        XCTAssertEqual(copy.stepLimit(record), "2 / 2", "the steps never pass the limit")
        XCTAssertEqual(copy.text(record.steps[0]), "開啟網頁 · 104.com.tw · 職缺 A", "the page title after the step's words")
        XCTAssertEqual(copy.text(record.steps[2]), "請你同意 · 104.com.tw「送出」", "the control is already quoted, no 沒成功")
        XCTAssertEqual(copy.result(record.steps[0]), "完成")
        XCTAssertEqual(copy.result(record.steps[2]), "出錯了")
        XCTAssertEqual(copy.timing(record.steps[0]), "操作 800 毫秒")
        XCTAssertEqual(copy.timing(record.steps[1]), "耗時未記錄")
        XCTAssertEqual(copy.timing(record.steps[2]), "模型 1.2 秒 · 含重試 500 毫秒")
        XCTAssertEqual(copy.tags(record.steps[2]), [RunTimelineCopy.Tag(text: "你沒同意", tone: .bad)])
        XCTAssertEqual(copy.tags(record.steps[0]), [])
        XCTAssertEqual(copy.sourceHeading(record.sources[0]), "第 2 步 · 104.com.tw · 職缺 A")
        XCTAssertEqual(copy.sourceChip(RunTimelineSummary(record)), "來源 · 104.com.tw")
        XCTAssertEqual(copy.outcome(RunTimelineRecord.live(goal: "x", startedAt: start, steps: [], stepLimit: nil)), "沒有結束")

        let both = RunTimelineRecord.Step(kind: .mcpTool, target: "lookup", server: "家裡", succeeded: true,
                                          modelMilliseconds: 61_000, toolMilliseconds: 2_000)
        XCTAssertEqual(copy.text(both), "lookup · 家裡")
        XCTAssertEqual(copy.timing(both), "約 1 分 3 秒 · 模型 1 分 1 秒 · 操作 2.0 秒")

        let english = RunTimelineCopy(localizer: AppLocalizer(language: .english))
        XCTAssertEqual(english.outcome(record), "Done")
        XCTAssertEqual(english.timing(record.steps[1]), "Time not recorded")
        XCTAssertEqual(english.sourceChip(RunTimelineSummary(record)), "Source · 104.com.tw")
    }

    func testTheRecordWhileTheTurnRuns() {
        var draft = RunTimelineDraft(goal: "查一下", startedAt: start, stepLimit: nil, model: "  gpt-test  ")
        XCTAssertEqual(draft.record.model, "gpt-test")
        let step = MCPConversationStep(proposal: MCPConversationProposal(action: .callTool(name: "lookup", arguments: .null)),
                                       result: .null, isError: false)
        draft.toolStarted(at: start)
        draft.addMCP(step, owner: nil, at: start.addingTimeInterval(0.1))
        XCTAssertEqual(draft.record.modelCalls, 1, "the reply that gave a command counts while the turn runs")
        let web = webResult(.succeeded).steps
        let live = draft.live(webSteps: web)
        XCTAssertEqual(live.steps.map(\.kind), [.mcpTool, .web, .web, .web], "a web task's steps so far follow")
        XCTAssertNil(live.outcome)
        XCTAssertNil(live.endedAt)
        XCTAssertEqual(draft.record.steps.count, 1, "the live page does not add the web steps to the record")
        let copy = RunTimelineCopy(localizer: AppLocalizer(language: .traditionalChinese))
        XCTAssertNil(copy.summaryLine(live), "no 運行小結 before it ends")
        let ended = draft.finished(id: UUID(), outcome: nil, modelCalls: 3,
                                   usage: try! ArchivedTurnMetrics(elapsedMilliseconds: 2_000, inputTokens: 1_000), at: start)
        XCTAssertEqual(ended.modelCalls, 3, "the turn's own tally wins")
    }

    func testRunSummaryAndUsageLogFromTheTurnsUsage() throws {
        var draft = RunTimelineDraft(goal: "幫我找職缺", startedAt: start, stepLimit: nil, model: "gpt-test")
        draft.addWeb(webResult(.succeeded))
        let usage = try ArchivedTurnMetrics(elapsedMilliseconds: 133_000, inputTokens: 80_000, outputTokens: 6_000,
                                            cachedTokens: 12_000, replies: 14, unreported: 1)
        let record = draft.finished(id: UUID(), outcome: nil, modelCalls: 14, usage: usage, at: start.addingTimeInterval(133))
        XCTAssertEqual(record.usage, .init(inputTokens: 80_000, outputTokens: 6_000, cachedTokens: 12_000, unreported: 1))

        let copy = RunTimelineCopy(localizer: AppLocalizer(language: .traditionalChinese))
        XCTAssertEqual(copy.summaryLine(record), "共 2 分 13 秒 · 和模型來回 14 次 · 8.6 萬 Token", "Play's line, no 第一次回報")
        let rows = copy.breakdown(record)
        XCTAssertEqual(rows.map { $0.label }, ["輸入 Token", "輸出 Token", "快取命中", "沒報用量", "步數"])
        XCTAssertEqual(rows.map { $0.value }, ["8 萬", "6000", "1.2 萬", "1 次", "3 步"])
        XCTAssertEqual(copy.metricsDuration(3_240), "3.2 秒")
        XCTAssertEqual(copy.metricsDuration(45_000), "45 秒")
        XCTAssertEqual(copy.metricsDuration(59_960), "1 分 0 秒")
        XCTAssertEqual(copy.metricsDuration(3_900_000), "1 小時 5 分")
        let english = RunTimelineCopy(localizer: AppLocalizer(language: .english))
        XCTAssertEqual(english.summaryLine(record), "2 min 13 s total · 14 model round trips · 86K Token")

        let lines = record.usageLog().split(separator: "\n").map(String.init)
        let started = Int64((start.timeIntervalSince1970 * 1000).rounded()), ended = started + 133_000
        XCTAssertEqual(lines, [
            #"{"type":"task_started","atMs":\#(started),"model":"gpt-test"}"#,
            #"{"type":"model_calls","atMs":\#(ended),"calls":14,"unreported":1,"inputTokens":80000,"cachedTokens":12000,"outputTokens":6000}"#,
            #"{"type":"task_ended","atMs":\#(ended),"outcome":"succeeded"}"#,
        ])
        for line in lines { XCTAssertNoThrow(try JSONSerialization.jsonObject(with: Data(line.utf8))) }
        XCTAssertEqual(RunUsageLogFile.fileName(record), "mika-usage-" + record.id.uuidString.lowercased() + ".jsonl")
        let file = try RunUsageLogFile.write(record)
        defer { try? FileManager.default.removeItem(at: file.url.deletingLastPathComponent()) }
        XCTAssertEqual(try String(contentsOf: file.url, encoding: .utf8), record.usageLog())

        // A record kept before usage was saved: the time row instead of the line, and a log without the tokens.
        let old = RunTimelineDraft(goal: "舊的", startedAt: start, stepLimit: nil)
            .finished(id: UUID(), outcome: .cancelled, modelCalls: nil, at: start.addingTimeInterval(1))
        XCTAssertNil(copy.summaryLine(old))
        XCTAssertEqual(copy.breakdown(old).count, 0)
        XCTAssertEqual(old.usageLog().split(separator: "\n").count, 2)
        XCTAssertTrue(old.usageLog().contains(#""outcome":"cancelled""#))
        XCTAssertFalse(old.usageLog().contains("model"), "no model, no model_calls")
    }

    func testBranchesOpenTheRecordOfTheAnswerTheyCopy() throws {
        let store = RunTimelineStore(root: folder, keep: 2)
        let first = RunTimelineDraft(goal: "第一個", startedAt: start, stepLimit: nil)
            .finished(id: UUID(), outcome: nil, modelCalls: 1, at: start.addingTimeInterval(1))
        try store.save(first)
        let branch = UUID(), again = UUID(), unrelated = UUID()
        var index = store.link([(source: first.id, copy: branch), (source: unrelated, copy: UUID())])
        XCTAssertEqual(Set(index.keys), [first.id, branch])
        XCTAssertEqual(store.load(branch), store.load(first.id), "the branch opens the same record")
        index = store.link([(source: branch, copy: again)])
        XCTAssertEqual(Set(index.keys), [first.id, branch, again], "a branch of a branch too")
        XCTAssertEqual(store.all().count, 1, "linked, not copied")

        index = store.delete([first.id])
        XCTAssertEqual(Set(index.keys), [branch, again], "the record stays while a branch opens it")
        XCTAssertEqual(store.load(again)?.goal, "第一個")
        XCTAssertNil(store.load(first.id))
        index = store.delete([branch, again])
        XCTAssertTrue(index.isEmpty)
        XCTAssertTrue(store.all().isEmpty)

        // It counts once toward the latest records.
        let a = RunTimelineDraft(goal: "a", startedAt: start, stepLimit: nil).finished(id: UUID(), outcome: nil, modelCalls: 1)
        try store.save(a)
        store.link([(source: a.id, copy: UUID())])
        let b = RunTimelineDraft(goal: "b", startedAt: start.addingTimeInterval(1), stepLimit: nil)
            .finished(id: UUID(), outcome: nil, modelCalls: 1)
        try store.save(b)
        XCTAssertEqual(store.all().count, 2)
        XCTAssertNotNil(store.load(a.id))
    }

    func testRecordsSurviveEncoding() throws {
        var draft = RunTimelineDraft(goal: String(repeating: "長", count: 2_500), startedAt: start, stepLimit: nil)
        draft.addWeb(webResult(.succeeded))
        let record = draft.finished(id: UUID(), outcome: nil, modelCalls: 2, at: start.addingTimeInterval(1))
        XCTAssertEqual(record.goal.count, RunTimelineRecord.maximumGoalCharacters)
        let store = RunTimelineStore(root: folder)
        try store.save(record)
        XCTAssertEqual(store.load(record.id), record)
    }
}
