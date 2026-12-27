import XCTest
import AssistantMCP
import AssistantSkills
@testable import WoowAssistant

/// 設定 › 任務執行 as the App Store app runs it to match Play 0.1.37-play.10
/// (docs/play-parity-20261227/platform-diff.md B4b, B4c): 螢幕保持常亮 keeps
/// the screen on only while a task runs and the app is in front, read when the
/// task starts (Play TaskRun with KeepAwake); 每個任務的步數上限 bounds the
/// chat's tool steps and ends the task with Play's 已達到 N 步上限 text.
@MainActor final class TaskRunSettingsTests: XCTestCase {
    private final class Recorder {
        var applied: [Bool] = []
    }

    private func awake() -> (TaskScreenAwake, Recorder) {
        let recorder = Recorder()
        return (TaskScreenAwake(apply: { recorder.applied.append($0) }), recorder)
    }

    // MARK: 螢幕保持常亮 (B4b)

    func testTheScreenStaysOnOnlyWhileATaskRuns() {
        let (screen, recorder) = awake()
        screen.sceneChanged(isActive: true)
        screen.workingChanged(false, keepScreenOn: true)
        XCTAssertEqual(recorder.applied, [], "nothing changes before a task")
        screen.workingChanged(true, keepScreenOn: true)
        XCTAssertTrue(screen.isHolding)
        XCTAssertEqual(recorder.applied, [true], "the idle timer is off while the task runs")
        screen.workingChanged(true, keepScreenOn: true)
        XCTAssertEqual(recorder.applied, [true], "no repeated change while it keeps running")
        screen.workingChanged(false, keepScreenOn: true)
        XCTAssertFalse(screen.isHolding)
        XCTAssertEqual(recorder.applied, [true, false], "on again once the task ends")
    }

    func testWithTheSettingOffNothingChanges() {
        let (screen, recorder) = awake()
        screen.workingChanged(true, keepScreenOn: false)
        screen.sceneChanged(isActive: false)
        screen.sceneChanged(isActive: true)
        screen.workingChanged(false, keepScreenOn: false)
        XCTAssertEqual(recorder.applied, [])
        XCTAssertFalse(screen.isHolding)
    }

    func testLeavingTheFrontTurnsItBackAndReturningResumes() {
        let (screen, recorder) = awake()
        screen.workingChanged(true, keepScreenOn: true)
        screen.sceneChanged(isActive: false)
        XCTAssertEqual(recorder.applied, [true, false], "the app left the front: the idle timer is on again")
        screen.sceneChanged(isActive: true)
        XCTAssertEqual(recorder.applied, [true, false, true], "back in front with the task still running")
        screen.sceneChanged(isActive: false)
        screen.workingChanged(false, keepScreenOn: true)
        screen.sceneChanged(isActive: true)
        XCTAssertEqual(recorder.applied, [true, false, true, false], "a task that ended in the background stays off")
    }

    /// Play TaskRun reads keepScreenOn when the task starts: a change during
    /// the task (the user's or settings_set) counts from the next one.
    func testTheSettingIsReadWhenATaskStarts() {
        let (screen, recorder) = awake()
        screen.workingChanged(true, keepScreenOn: true)
        screen.workingChanged(true, keepScreenOn: false)
        XCTAssertTrue(screen.isHolding, "turned off during the task: it still holds")
        screen.workingChanged(false, keepScreenOn: false)
        screen.workingChanged(true, keepScreenOn: false)
        XCTAssertFalse(screen.isHolding, "the next task follows the new value")
        screen.workingChanged(true, keepScreenOn: true)
        XCTAssertFalse(screen.isHolding, "turned on during that task: from the next one")
        screen.workingChanged(false, keepScreenOn: true)
        XCTAssertEqual(recorder.applied, [true, false])
    }

    // MARK: 每個任務的步數上限 (B4c)

    func testTheStepLimitBoundsTheChatSteps() {
        let unlimited = MCPConversationLimits(taskStepLimit: nil)
        XCTAssertEqual(unlimited.maximumModelCalls, 500, "不限制 is the most the setting allows")
        XCTAssertEqual(unlimited.maximumToolCalls, 500)
        XCTAssertEqual(MCPConversationLimits(taskStepLimit: 120).maximumToolCalls, 120)
        XCTAssertEqual(MCPConversationLimits(taskStepLimit: 30).maximumModelCalls, 30)

        let own = ChatSkillRunLimits()
        let skillUnlimited = ChatSkillRunLimits(taskStepLimit: nil)
        XCTAssertEqual(skillUnlimited.modelCalls, own.modelCalls, "不限制 keeps the skill step's own bounds")
        XCTAssertEqual(skillUnlimited.toolCalls, own.toolCalls)
        XCTAssertEqual(ChatSkillRunLimits(taskStepLimit: 240).toolCalls, own.toolCalls, "a larger limit keeps them too")
        let five = ChatSkillRunLimits(taskStepLimit: 5)
        XCTAssertEqual(five.modelCalls, 5)
        XCTAssertEqual(five.toolCalls, 5)
        XCTAssertEqual(five.time, own.time, "the time bound stays")
    }

    func testReachingTheUsersLimitSaysPlaysText() {
        XCTAssertEqual(ChatSession.reachedStepLimit(mcpStop: .toolCallLimit, skillError: nil, limit: 30), 30)
        XCTAssertEqual(ChatSession.reachedStepLimit(mcpStop: .modelCallLimit, skillError: nil, limit: 120), 120)
        XCTAssertNil(ChatSession.reachedStepLimit(mcpStop: .toolCallLimit, skillError: nil, limit: nil), "不限制 never claims it")
        XCTAssertNil(ChatSession.reachedStepLimit(mcpStop: .repeatedCall, skillError: nil, limit: 30), "a repeated call is not the limit")
        XCTAssertNil(ChatSession.reachedStepLimit(mcpStop: .finished, skillError: nil, limit: 30))
        XCTAssertEqual(ChatSession.reachedStepLimit(mcpStop: nil, skillError: .toolCallLimit, limit: 5), 5)
        XCTAssertEqual(ChatSession.reachedStepLimit(mcpStop: nil, skillError: .modelCallLimit, limit: 5), 5)
        XCTAssertNil(ChatSession.reachedStepLimit(mcpStop: nil, skillError: .toolCallLimit, limit: 30),
                     "the skill step's own bound, not the user's limit")
        XCTAssertNil(ChatSession.reachedStepLimit(mcpStop: nil, skillError: .invalidCommand, limit: 5))

        XCTAssertEqual(AppLocalizer(language: .traditionalChinese).text(.chatStepLimitReached(steps: 30)), "已達到 30 步上限，任務沒有完成。")
        XCTAssertEqual(AppLocalizer(language: .english).text(.chatStepLimitReached(steps: 30)), "Reached the 30-step limit; the task isn’t done.")
    }

    func testTheStepLimitRowAndDialogText() {
        let zh = AppLocalizer(language: .traditionalChinese), en = AppLocalizer(language: .english)
        XCTAssertEqual(TaskStepLimitInput.label(nil, localizer: zh), "不限制")
        XCTAssertEqual(TaskStepLimitInput.label(60, localizer: zh), "60 步")
        XCTAssertEqual(TaskStepLimitInput.label(1, localizer: en), "1 step")
        XCTAssertEqual(TaskStepLimitInput.label(240, localizer: en), "240 steps")
        XCTAssertEqual(TaskStepLimitInput.label(nil, localizer: en), "No limit")

        XCTAssertEqual(TaskStepLimitInput.filtered("12a3"), "123", "digits only")
        XCTAssertEqual(TaskStepLimitInput.filtered("4567"), "456", "at most three")
        XCTAssertEqual(TaskStepLimitInput.filtered("-5"), "5")
        XCTAssertEqual(TaskStepLimitInput.value("75"), 75)
        XCTAssertEqual(TaskStepLimitInput.value("500"), 500)
        XCTAssertNil(TaskStepLimitInput.value("501"))
        XCTAssertNil(TaskStepLimitInput.value("0"))
        XCTAssertNil(TaskStepLimitInput.value(""))
        XCTAssertEqual(TaskStepLimitInput.initialCustom(75), "75", "a typed limit shows in the field")
        XCTAssertEqual(TaskStepLimitInput.initialCustom(60), "", "a preset does not")
        XCTAssertEqual(TaskStepLimitInput.initialCustom(nil), "")
    }

    func testTheTaskRunTextIsPlays() {
        let zh = AppLocalizer(language: .traditionalChinese), en = AppLocalizer(language: .english)
        XCTAssertEqual(zh.text(.settingsHomeTaskRunDetail), "自主模式、螢幕常亮與步數上限",
                       "Play's subtitle without 同時任務數, which Play's store build never shows")
        XCTAssertEqual(en.text(.settingsHomeTaskRunDetail), "Autonomous mode, keep screen on & step limit")
        // Play AutonomyCopy with the woowtech wording (strings_developer.xml dev_group, dev_autonomy; strings_woowtech.xml dev_autonomy_sub).
        XCTAssertEqual(zh.text(.settingsAutonomyGroup), "做事方式")
        XCTAssertEqual(zh.text(.settingsAutonomy), "自主模式")
        XCTAssertEqual(zh.text(.settingsAutonomyDetail), "開啟後渥屋助理不停下來問就把任務做完；付款不論開關，一律先問你。")
        XCTAssertEqual(en.text(.settingsAutonomyGroup), "How woowtech agent works")
        XCTAssertEqual(en.text(.settingsAutonomy), "Autonomous mode")
        XCTAssertEqual(en.text(.settingsAutonomyDetail),
                       "When on, woowtech agent finishes the task without stopping to ask. Paying always asks you first, on or off.")
        XCTAssertEqual(zh.text(.settingsKeepOn), "螢幕保持常亮")
        XCTAssertEqual(zh.text(.settingsStepLimit), "每個任務的步數上限")
        XCTAssertEqual(zh.text(.settingsStepLimitDetail), "關著表示不限制。到達上限時任務會停下，並說明停在哪一步。")
        XCTAssertEqual(zh.text(.settingsStepLimitCustom), "自訂（1–500）")
        XCTAssertTrue(zh.text(.settingsSelfConfigDetail).contains("（外觀、螢幕常亮）"))
        XCTAssertTrue(en.text(.settingsSelfConfigDetail).contains("(appearance, screen-on)"))
    }
}
