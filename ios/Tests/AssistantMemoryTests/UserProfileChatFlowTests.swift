import Foundation
import AssistantModels
#if !PROFILE_CHAT_STANDALONE
import AssistantMemory
import XCTest
#endif

private actor ProfileChatResponses: ChatModelClient {
    var outputs: [String]
    var requests: [[ModelMessage]] = []
    init(_ outputs: [String]) { self.outputs = outputs }
    func complete(messages: [ModelMessage], configuration: ModelConfiguration, apiKey: String) async throws -> String {
        requests.append(messages)
        guard !outputs.isEmpty else { throw UserProfileChatError.invalidInput }
        return outputs.removeFirst()
    }
}

private actor HeldProfileChatResponse: ChatModelClient {
    private var continuation: CheckedContinuation<String, Never>?
    private(set) var started = false
    func complete(messages: [ModelMessage], configuration: ModelConfiguration, apiKey: String) async throws -> String {
        started = true
        return await withCheckedContinuation { continuation = $0 }
    }
    func release() { continuation?.resume(returning: #"{"action":"finish","answer":"late"}"#); continuation = nil }
}

@MainActor enum ProfileChatFlowChecks {
    struct Failure: Error { let name: String }
    static let config = ModelConfiguration(baseURL: URL(string: "https://fixture.invalid/v1")!, model: "fixture")
    static let proposal = #"{"action":"profile_edit","arguments":{"op":"add","text":"我喜歡茶","quote":"我喜歡茶"}}"#
    static let finish = #"{"action":"finish","answer":"已儲存，下次對話生效。"}"#
    static func expect(_ value: Bool, _ name: String) throws {
        guard value else { throw Failure(name: name) }
    }
    static func flow(timeout: Duration = .seconds(90)) throws -> UserProfileChatFlow {
        try .init(messages: [.init(role: "user", content: "請在個人檔案記下我喜歡茶")], timeout: timeout)
    }
    static func error(_ expected: UserProfileChatError, _ action: () async throws -> Void) async throws {
        do { try await action(); throw Failure(name: "Expected \(expected)") }
        catch let actual as UserProfileChatError { try expect(actual == expected, "Error category \(expected)") }
    }

    static func reviewedSequence() async throws {
        let turn = try flow(), model = ProfileChatResponses([proposal, finish])
        let first = try await turn.advance(client: model, configuration: config, apiKey: "dummy")
        guard case .proposedEdit(let raw) = first else { throw Failure(name: "Actual proposal") }
        let args = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: String]
        try expect(args?["text"] == "我喜歡茶", "Exact arguments preserved for host validation")
        try expect(!turn.didCommit && turn.modelCalls == 1, "Proposal does not persist or claim success")
        try await error(.invalidPhase) { _ = try await turn.advance(client: model, configuration: config, apiKey: "dummy") }
        let id = UUID()
        try turn.recordCommitted(entryID: id)
        try await error(.invalidPhase) { try turn.recordCommitted(entryID: id) }
        let second = try await turn.advance(client: model, configuration: config, apiKey: "dummy")
        try expect(second == .answer("已儲存，下次對話生效。") && turn.didCommit, "Answer follows committed receipt")
        let requests = await model.requests
        try expect(requests.count == 2 && requests[1].last!.content.contains(id.uuidString), "Real host receipt reaches second call")
        try expect(requests[0].last!.content == "請在個人檔案記下我喜歡茶", "Current request remains intact")
        try expect(requests[0].first!.role == "system", "Explicit tool contract distinct from plain chat")
        try await error(.invalidPhase) { _ = try await turn.advance(client: model, configuration: config, apiKey: "dummy") }
    }

    static func malformedAndLimited() async throws {
        for invalid in ["{ordinary prose", #"Saving it: {"action":"memory_save","arguments":{}}"#, "[1, 2]",
                        #"{"action":"finish","answer":"x","extra":true}"#,
                        #"{"action":"finish","answer":" "}"#, #"{"action":"profile_edit","arguments":[]}"#,
                        #"{"action":"shell","command":"echo x"}"#, "[\(proposal)]",
                        #"{"action":"finish","\u0061ction":"finish","answer":"x"}"#,
                        #"{"action":"finish","answer":"x","answer":"y"}"#] {
            let turn = try flow(), model = ProfileChatResponses([invalid, finish])
            let value = try await turn.advance(client: model, configuration: config, apiKey: "dummy")
            try expect(value == .answer("已儲存，下次對話生效。"), "One format repair can return a normal answer")
            try expect(turn.modelCalls == 2 && !turn.didCommit, "Repair never interprets invalid data as an operation")
        }
        let repeated = try flow(), wrong = ProfileChatResponses(["{bad", "{bad", finish])
        try await error(.invalidCommand) { _ = try await repeated.advance(client: wrong, configuration: config, apiKey: "dummy") }
        try expect(repeated.modelCalls == 2, "Only one format repair")
        let tooLarge = try flow(), large = ProfileChatResponses([String(repeating: "x", count: UserProfileChatFlow.maximumResponseBytes + 1)])
        try await error(.responseTooLarge) { _ = try await tooLarge.advance(client: large, configuration: config, apiKey: "dummy") }
        // Like Android's AgentLoop, plain text without a command is the answer, with
        // no repair: on the iPhone a long chat's reply was stopped after two of them.
        for prose in ["ordinary prose", "| 站台 | 金額 |\n|---|---:|\n| A | 1 |", "[Odoo](https://example.invalid) 的訂單"] {
            let turn = try flow(), model = ProfileChatResponses([prose])
            let value = try await turn.advance(client: model, configuration: config, apiKey: "dummy")
            try expect(value == .answer(prose) && turn.modelCalls == 1 && !turn.didCommit,
                       "Plain text is the answer without a format repair")
        }
        let longAnswer = String(repeating: "長", count: 12_000), longTurn = try flow()
        let longReply = try await longTurn.advance(client: ProfileChatResponses([#"{"action":"finish","answer":"\#(longAnswer)"}"#]),
                                                   configuration: config, apiKey: "dummy")
        try expect(longReply == .answer(longAnswer), "A long answer is an ordinary answer")

        let twice = try flow(), model = ProfileChatResponses([proposal, proposal])
        _ = try await twice.advance(client: model, configuration: config, apiKey: "dummy")
        try twice.recordCommitted(entryID: nil)
        try await error(.callLimit) { _ = try await twice.advance(client: model, configuration: config, apiKey: "dummy") }
        try expect(twice.didCommit, "Later failure never erases a real committed receipt")
        let lateRepair = try flow(), repaired = ProfileChatResponses([proposal, "{bad", finish])
        _ = try await lateRepair.advance(client: repaired, configuration: config, apiKey: "dummy")
        try lateRepair.recordCommitted(entryID: nil)
        _ = try await lateRepair.advance(client: repaired, configuration: config, apiKey: "dummy")
        try expect(lateRepair.modelCalls == 3, "Final answer repair stays in cumulative three-call budget")
        let repairedRequests = await repaired.requests
        try expect(repairedRequests.last!.last!.content.contains("IS ALREADY SAVED")
                   && !repairedRequests.last!.last!.content.contains("no operation was performed"),
                   "Post-commit format correction acknowledges the actual completed write")

        let duplicateArguments = #"{"op":"add","op":"delete","match":"} , :","quote":"original"}"#
        let preserved = try flow(), duplicateModel = ProfileChatResponses([
            "{\"arguments\":\(duplicateArguments),\"action\":\"profile_edit\"}"])
        let retained = try await preserved.advance(client: duplicateModel, configuration: config, apiKey: "dummy")
        try expect(retained == .proposedEdit(argumentsJSON: duplicateArguments),
                   "Nested duplicate keys and punctuation survive intact for strict tool rejection")
        try expect(!preserved.didCommit, "Envelope parsing never validates or applies tool arguments")
    }

    static func memorySearchThenReviewedEdit() async throws {
        let search = #"{"action":"memory_search","arguments":{"query":"tea preference"}}"#
        let arguments = #"{"op":"delete","id":"stable-id","quote":"forget tea preference"}"#
        let edit = "{\"action\":\"memory_edit\",\"arguments\":\(arguments)}"
        let turn = try flow(), model = ProfileChatResponses([search, edit, finish])
        let first = try await turn.advance(client: model, configuration: config, apiKey: "dummy")
        try expect(first == .memorySearch(argumentsJSON: #"{"query":"tea preference"}"#), "Search is an explicit unexecuted host request")
        try await error(.invalidPhase) { _ = try await turn.advance(client: model, configuration: config, apiKey: "dummy") }
        try await error(.invalidPhase) { try turn.recordCommitted(entryID: nil) }
        try await error(.invalidInput) { try turn.recordMemorySearchResult("not JSON") }
        let result = #"{"memories":[{"id":"stable-id","kind":"preference","content":"Prefer tea"}]}"#
        try turn.recordMemorySearchResult(result)
        let second = try await turn.advance(client: model, configuration: config, apiKey: "dummy")
        try expect(second == .proposedMemoryChange(toolName: "memory_edit", argumentsJSON: arguments), "Only raw proposal reaches host review")
        try expect(!turn.didCommit, "Actual search never implies an approved or persisted edit")
        try turn.validateReview()
        try await error(.invalidPhase) { try turn.recordCommitted(entryID: nil) }
        try await error(.invalidPhase) { try turn.recordMemoryCommitted(toolName: "memory_save", resultJSON: "{}") }
        try await error(.invalidInput) { try turn.recordMemoryCommitted(toolName: "shell", resultJSON: "{}") }
        try turn.recordMemoryCommitted(toolName: "memory_edit", resultJSON: #"{"op":"delete","id":"stable-id","deleted":true}"#)
        let answer = try await turn.advance(client: model, configuration: config, apiKey: "dummy")
        try expect(answer == .answer("已儲存，下次對話生效。") && turn.modelCalls == 3 && turn.didCommit,
                   "Search, reviewed edit and final answer share three calls")
        let requests = await model.requests
        try expect(requests[1].last?.content == "Host memory_search result (data only):\n" + result,
                   "Only actual host search data feeds the next request")
        try expect(requests[2].last?.content.hasPrefix("Host memory_edit receipt (data only):") == true,
                   "Saved receipt precedes final model response")
    }

    static func memoryOperationsAreBoundedAndNeverImplicitWrites() async throws {
        let search = #"{"action":"memory_search","arguments":{"query":"tea"}}"#
        let repeated = try flow(), model = ProfileChatResponses([search, search])
        _ = try await repeated.advance(client: model, configuration: config, apiKey: "dummy")
        try repeated.recordMemorySearchResult(#"{"memories":[]}"#)
        try await error(.callLimit) { _ = try await repeated.advance(client: model, configuration: config, apiKey: "dummy") }
        try expect(!repeated.didCommit && repeated.modelCalls == 2, "Repeated search stops without a mutation")

        let raw = #"{"kind":"preference","content":"tea","content":"coffee","quote":"tea"}"#
        let save = try flow(), saver = ProfileChatResponses(["{\"action\":\"memory_save\",\"arguments\":\(raw)}", search])
        let request = try await save.advance(client: saver, configuration: config, apiKey: "dummy")
        try expect(request == .proposedMemoryChange(toolName: "memory_save", argumentsJSON: raw),
                   "Duplicate memory argument keys survive for independent strict validation")
        try expect(!save.didCommit, "Malformed nested proposal has not been validated or applied")
        // This exercises only flow sequencing; a real host must reject the raw
        // duplicate arguments instead of calling the committed-receipt method.
        try save.recordMemoryCommitted(toolName: "memory_save", resultJSON: #"{"id":"synthetic","kind":"preference","status":"active"}"#)
        try await error(.callLimit) { _ = try await save.advance(client: saver, configuration: config, apiKey: "dummy") }
        try expect(save.didCommit, "A post-write search is rejected without erasing the receipt")

        let cancelled = try flow(), held = ProfileChatResponses([search])
        _ = try await cancelled.advance(client: held, configuration: config, apiKey: "dummy")
        cancelled.cancel()
        try await error(.invalidPhase) { try cancelled.recordMemorySearchResult(#"{"memories":[]}"#) }
        try expect(!cancelled.didCommit, "Cancelled search cannot reopen the turn")
    }

    static func cancellationAndDeadline() async throws {
        let stopped = try flow(), model = ProfileChatResponses([proposal])
        _ = try await stopped.advance(client: model, configuration: config, apiKey: "dummy")
        stopped.cancel()
        try await error(.invalidPhase) { try stopped.recordCommitted(entryID: UUID()) }
        try expect(!stopped.didCommit, "Cancelled review cannot record a write")

        let late = try flow(), held = HeldProfileChatResponse()
        let task = Task { try await late.advance(client: held, configuration: config, apiKey: "dummy") }
        while !(await held.started) { await Task.yield() }
        late.cancel()
        await held.release()
        try await error(.invalidPhase) { _ = try await task.value }
        try expect(!late.didCommit, "Noncooperative late model result is fenced")

        let cancelled = try flow(), secondHeld = HeldProfileChatResponse()
        let cancelledTask = Task { try await cancelled.advance(client: secondHeld, configuration: config, apiKey: "dummy") }
        while !(await secondHeld.started) { await Task.yield() }
        cancelledTask.cancel()
        await secondHeld.release()
        do { _ = try await cancelledTask.value; throw Failure(name: "Cancelled parent accepted late result") }
        catch is CancellationError { }
        try expect(!cancelled.didCommit, "Parent cancellation cannot produce a saved result")

        let reviewExpired = try flow(timeout: .milliseconds(100)), proposalModel = ProfileChatResponses([proposal])
        _ = try await reviewExpired.advance(client: proposalModel, configuration: config, apiKey: "dummy")
        try reviewExpired.validateReview()
        try await Task.sleep(nanoseconds: 110_000_000)
        try await error(.expired) { try reviewExpired.validateReview() }
        try expect(!reviewExpired.didCommit, "Expired review rejects before host persistence")

        let expired = try flow(timeout: .milliseconds(1)), expiredModel = ProfileChatResponses([finish])
        try await Task.sleep(nanoseconds: 2_000_000)
        try await error(.expired) { _ = try await expired.advance(client: expiredModel, configuration: config, apiKey: "dummy") }
        let requests = await expiredModel.requests
        try expect(requests.isEmpty, "Expired turn never starts model request")
        for timeout in [Duration.zero, .seconds(30 * 60 + 1)] {
            do { _ = try flow(timeout: timeout); throw Failure(name: "Invalid deadline accepted") }
            catch let actual as UserProfileChatError { try expect(actual == .invalidInput, "Bounded deadline") }
        }
        do {
            _ = try UserProfileChatFlow(messages: [.init(role: "assistant", content: "x")])
            throw Failure(name: "Missing actual current user request accepted")
        } catch let actual as UserProfileChatError { try expect(actual == .invalidInput, "User input required") }
    }

    /// The web entry is offered only when the host enables it, passes the
    /// host's own validator, ends the turn, and never follows a saved edit.
    /// Like Android a refused memory or profile command is a result the model
    /// reads: nothing was saved, and the user still gets an answer.
    static func refusalGoesBackToTheModel() async throws {
        let refusal = #"{"error":"content_not_from_user","message":"Nothing was saved.","ok":false}"#
        let save = #"{"action":"memory_save","arguments":{"kind":"fact","content":"x","quote":"x"}}"#
        let turn = try flow(), model = ProfileChatResponses([save, save, finish])
        guard case .proposedMemoryChange = try await turn.advance(client: model, configuration: config, apiKey: "dummy") else {
            throw Failure(name: "Actual memory proposal")
        }
        try turn.recordRefused(toolName: "memory_save", resultJSON: refusal)
        try expect(turn.localCommandRefused && !turn.didCommit, "A refusal is not a saved change")
        let answer = try await turn.advance(client: model, configuration: config, apiKey: "dummy")
        try expect(answer == .answer("已儲存，下次對話生效。") && turn.modelCalls == 3, "The same command again runs nothing and the answer follows")
        let requests = await model.requests
        try expect(requests[1].last?.content == "Host memory_save refusal (data only):\n" + refusal, "The model reads the host's refusal")
        try expect(requests[2].last?.content.contains("already refused") == true, "A repeated command hears that the refusal stands")
        try await error(.invalidPhase) { try turn.recordRefused(toolName: "memory_save", resultJSON: refusal) }
    }

    static func webEntryStartsAWebTask() async throws {
        let read = #"{"action":"web_read_page","url":"https://example.com/search?q=tea"}"#
        let web = UserProfileChatSkillEntry(instructions: "WEB ENTRY RULES", accepts: { $0.contains("https://") })
        let started = try UserProfileChatFlow(messages: [.init(role: "user", content: "找茶的新聞")], webEntry: web)
        let model = ProfileChatResponses([read])
        let step = try await started.advance(client: model, configuration: config, apiKey: "dummy")
        try expect(step == .webEntry(json: read), "Web entry returns the exact command")
        let sent = await model.requests
        try expect(sent[0][0].content.hasPrefix(UserProfileChatFlow.instructions) && sent[0][0].content.hasSuffix("\nWEB ENTRY RULES"),
                   "Host web wording follows the unchanged instructions")
        try await error(.invalidPhase) { _ = try await started.advance(client: model, configuration: config, apiKey: "dummy") }

        let plain = try flow(), refused = ProfileChatResponses([read, finish])
        let answer = try await plain.advance(client: refused, configuration: config, apiKey: "dummy")
        try expect(answer == .answer("已儲存，下次對話生效。"), "Without the host option a web command is only a format error")
        let plainSent = await refused.requests
        try expect(plainSent[0][0].content == UserProfileChatFlow.instructions, "No web wording unless enabled")

        let strict = try UserProfileChatFlow(messages: [.init(role: "user", content: "找茶的新聞")],
                                             webEntry: UserProfileChatSkillEntry(instructions: "WEB", accepts: { _ in false }))
        let rejected = ProfileChatResponses([read, finish])
        let corrected = try await strict.advance(client: rejected, configuration: config, apiKey: "dummy")
        try expect(corrected == .answer("已儲存，下次對話生效。"), "A command the host validator refuses is corrected, not run")

        // Both offers go in one system message, the skill tools first; each command reaches its own entry.
        let skills = UserProfileChatSkillEntry(instructions: "SKILL RULES", accepts: { $0.contains("skill_search") })
        let both = try UserProfileChatFlow(messages: [.init(role: "user", content: "找茶的新聞")], skillEntry: skills, webEntry: web)
        let bothModel = ProfileChatResponses([read])
        let webStep = try await both.advance(client: bothModel, configuration: config, apiKey: "dummy")
        let bothSent = await bothModel.requests
        try expect(bothSent[0][0].content == UserProfileChatFlow.instructions + "\nSKILL RULES\nWEB ENTRY RULES", "one offer message")
        try expect(webStep == .webEntry(json: read), "a web command reaches the web entry")
        let skill = #"{"action":"skill_search","arguments":{"query":"茶"}}"#
        let skillFlow = try UserProfileChatFlow(messages: [.init(role: "user", content: "有什麼茶的技能？")], skillEntry: skills, webEntry: web)
        let skillStep = try await skillFlow.advance(client: ProfileChatResponses([skill]), configuration: config, apiKey: "dummy")
        try expect(skillStep == .skillEntry(json: skill), "a skill command reaches the skill entry")

        let edited = try UserProfileChatFlow(messages: [.init(role: "user", content: "請在個人檔案記下我喜歡茶")], webEntry: web)
        let afterEdit = ProfileChatResponses([proposal, read, finish])
        _ = try await edited.advance(client: afterEdit, configuration: config, apiKey: "dummy")
        try edited.recordCommitted(entryID: UUID())
        let final = try await edited.advance(client: afterEdit, configuration: config, apiKey: "dummy")
        try expect(final == .answer("已儲存，下次對話生效。") && edited.didCommit, "No web task after a saved edit")
    }

    /// The MCP entry is offered only when the host enables it, ends the turn
    /// with the exact command, and also follows a saved edit: the host's MCP
    /// step then gets the flow's steps and knows its one change is used.
    static func mcpEntryStartsTheMCPStep() async throws {
        let call = #"{"action":"call_tool","name":"mcp_0a11ce00__search_read","arguments":{"model":"sale.order"}}"#
        let mcp = UserProfileChatSkillEntry(instructions: "MCP CATALOG", accepts: { $0.contains("\"call_tool\"") })
        let started = try UserProfileChatFlow(messages: [.init(role: "user", content: "查本月訂單")], mcpEntry: mcp)
        let model = ProfileChatResponses([call])
        let step = try await started.advance(client: model, configuration: config, apiKey: "dummy")
        try expect(step == .mcpEntry(json: call) && started.exchange.isEmpty && !started.searchedMemory,
                   "an MCP command ends the turn with nothing done before it")
        let sent = await model.requests
        try expect(sent[0][0].content == UserProfileChatFlow.instructions + "\nMCP CATALOG", "the catalog follows the flow's own rules")
        try await error(.invalidPhase) { _ = try await started.advance(client: model, configuration: config, apiKey: "dummy") }

        let plain = try flow(), refused = ProfileChatResponses([call, finish])
        let answer = try await plain.advance(client: refused, configuration: config, apiKey: "dummy")
        try expect(answer == .answer("已儲存，下次對話生效。"), "Without the host option an MCP command is only a format error")

        let edited = try UserProfileChatFlow(messages: [.init(role: "user", content: "請在個人檔案記下我喜歡茶，再查訂單")], mcpEntry: mcp)
        let afterEdit = ProfileChatResponses([proposal, call])
        _ = try await edited.advance(client: afterEdit, configuration: config, apiKey: "dummy")
        try edited.recordCommitted(entryID: UUID())
        let next = try await edited.advance(client: afterEdit, configuration: config, apiKey: "dummy")
        try expect(next == .mcpEntry(json: call) && edited.didCommit && edited.modelCalls == 2,
                   "an MCP command follows a saved edit")
        try expect(edited.exchange.count == 2 && edited.exchange[0] == ModelMessage(role: "assistant", content: proposal)
                   && edited.exchange[1].content.hasPrefix("Host profile_edit receipt (data only):\n"),
                   "the flow's own steps go to the MCP step, data only")
    }
}

#if PROFILE_CHAT_STANDALONE
@main struct ProfileChatCheckMain {
    static func main() async throws {
        try await ProfileChatFlowChecks.reviewedSequence()
        try await ProfileChatFlowChecks.malformedAndLimited()
        try await ProfileChatFlowChecks.cancellationAndDeadline()
        try await ProfileChatFlowChecks.memorySearchThenReviewedEdit()
        try await ProfileChatFlowChecks.memoryOperationsAreBoundedAndNeverImplicitWrites()
        try await ProfileChatFlowChecks.webEntryStartsAWebTask()
        try await ProfileChatFlowChecks.mcpEntryStartsTheMCPStep()
        try await ProfileChatFlowChecks.refusalGoesBackToTheModel()
        print("Learning chat flow: 8 behavioral groups passed; no model network or persistence implied")
    }
}
#else
final class UserProfileChatFlowTests: XCTestCase {
    @MainActor func testModelBudgetedLongHistoryReachesTheClientWhole() async throws {
        let history = (0..<20).flatMap { index in
            [ModelMessage(role: "user", content: "question \(index)"), ModelMessage(role: "assistant", content: "answer \(index)")]
        }
        let input = history + [ModelMessage(role: "user", content: String(repeating: "x", count: 65_537))]
        let flow = try UserProfileChatFlow(messages: input)
        let model = ProfileChatResponses([ProfileChatFlowChecks.finish])
        _ = try await flow.advance(client: model, configuration: ProfileChatFlowChecks.config, apiKey: "dummy")
        let requests = await model.requests
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(Array(try XCTUnwrap(requests.first).dropFirst()), input)
    }
    @MainActor func testReviewedSequenceRequiresCommittedReceipt() async throws { try await ProfileChatFlowChecks.reviewedSequence() }
    @MainActor func testMalformedCommandsCannotExecuteAndBudgetsAreCumulative() async throws { try await ProfileChatFlowChecks.malformedAndLimited() }
    @MainActor func testCancelledAndExpiredTurnsRejectLateResults() async throws { try await ProfileChatFlowChecks.cancellationAndDeadline() }
    @MainActor func testMemorySearchThenReviewedEditSharesTheWholeTurnBudget() async throws { try await ProfileChatFlowChecks.memorySearchThenReviewedEdit() }
    @MainActor func testMemoryOperationsAreBoundedAndNeverImplicitWrites() async throws { try await ProfileChatFlowChecks.memoryOperationsAreBoundedAndNeverImplicitWrites() }
    @MainActor func testWebEntryIsOptInValidatedAndEndsTheTurn() async throws { try await ProfileChatFlowChecks.webEntryStartsAWebTask() }
    @MainActor func testMCPEntryIsOptInAndCarriesTheFlowSteps() async throws { try await ProfileChatFlowChecks.mcpEntryStartsTheMCPStep() }
    @MainActor func testRefusedCommandGoesBackToTheModel() async throws { try await ProfileChatFlowChecks.refusalGoesBackToTheModel() }
}
#endif
