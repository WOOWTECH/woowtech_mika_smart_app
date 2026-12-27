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
