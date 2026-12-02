package com.wangzan101.mika.woowbot

import android.app.UiAutomation
import android.graphics.Bitmap
import android.os.SystemClock
import android.view.inputmethod.InputMethodManager
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertHasClickAction
import androidx.compose.ui.test.assertTextEquals
import androidx.compose.ui.test.isRoot
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performScrollToIndex
import androidx.compose.ui.test.performTextClearance
import androidx.compose.ui.test.performTextReplacement
import androidx.compose.ui.test.printToLog
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.runner.lifecycle.ActivityLifecycleCallback
import androidx.test.runner.lifecycle.ActivityLifecycleMonitorRegistry
import androidx.test.runner.lifecycle.Stage
import com.wangzan101.mika.BuildConfig
import com.wangzan101.mika.MikaApp
import com.wangzan101.mika.R
import com.wangzan101.mika.cap.phone.PhoneServices
import com.wangzan101.mika.chat.BotUiProfile
import com.wangzan101.mika.chat.SharedFile
import com.wangzan101.mika.core.agent.Turn
import com.wangzan101.mika.core.record.RunMetrics
import com.wangzan101.mika.i18n.AppLanguage
import com.wangzan101.mika.record.RunStore
import com.wangzan101.mika.settings.FeatureFlags
import com.wangzan101.mika.settings.ThemeMode
import com.wangzan101.mika.ui.MainActivity
import com.wangzan101.mika.woowbot.push.BotPushSettingsActivity
import org.junit.After
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.util.concurrent.atomic.AtomicInteger

/**
 * Owner 2026-11-29: the chat and settings pages look like woowtechbot's site (chat-settings-alignment-spec). On the workflow's
 * phone emulator this seeds a conversation with a user message, a reply in Markdown, a failed turn (the error card) and a file,
 * plus a second conversation in another colour, in Traditional Chinese; then it walks the chat (top and bottom), the composer,
 * the settings sheet, one settings page and the About dialog, in dark and in light, checking each part is there and saving a
 * screenshot of each into files/tablet-shots for the owner.
 *
 * Waits go through the compose rule (its clock only moves while the test synchronises), as in BotTabletLayoutDeviceTest; while
 * activities swap there may be no resumed compose root, which counts as "not yet".
 */
@RunWith(AndroidJUnit4::class)
class BotChatSettingsDeviceTest {
    // HyperOS blocks the first ActivityScenario launch from an instrumented background process.
    // Start the test fixture in the foreground, as BotUiConversationDeviceTest does on real phones.
    @get:Rule(order = Int.MIN_VALUE) val foreground = org.junit.rules.TestRule { base, _ ->
        object : org.junit.runners.model.Statement() {
            override fun evaluate() {
                val i = InstrumentationRegistry.getInstrumentation()
                val command = "am start -W -n ${i.targetContext.packageName}/androidx.activity.ComponentActivity"
                android.os.ParcelFileDescriptor.AutoCloseInputStream(i.uiAutomation.executeShellCommand(command)).use { it.readBytes() }
                base.evaluate()
            }
        }
    }
    @get:Rule val compose = createEmptyComposeRule()
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context = instrumentation.targetContext
    private val app by lazy { context.applicationContext as MikaApp }
    private val flags by lazy { FeatureFlags.get(context) }
    private val shots by lazy { File(context.getExternalFilesDir(null), "tablet-shots").apply { mkdirs() } }
    private var service: BotService? = null
    private var scenario: ActivityScenario<MainActivity>? = null
    private var theme = ThemeMode.System
    private var language = AppLanguage.System
    private val main = "chat-qa-main"
    private val other = "chat-qa-other"
    private val longMessage = "chat-qa-long"

    @Before fun setUp() {
        assumeTrue(BuildConfig.WOOWTECHBOT_ENABLED)
        theme = flags.themeMode()
        language = AppLanguage.current(context)
        // The owner compares with the site in Traditional Chinese.
        instrumentation.runOnMainSync { AppLanguage.set(context, AppLanguage.TraditionalChinese) }
        // A saved service skips the welcome page (Q18) and a seen guide skips the phone step: the app opens on the inbox.
        service = BotServices.registry(context).add("Chat QA", "https://chat-qa.example.com")
        PhoneServices.of(context).setupPrompt.markGuideSeen()
        val now = System.currentTimeMillis()
        val day = 24 * 3_600_000L
        // Run records give older turns their start (the day lines) and how long they worked (the digest chip).
        val metrics = RunStore(context).metrics
        metrics.append(RunMetrics(runId = "chat-qa-run-0", goal = "compare", startedAtMs = now - 2 * day, totalMs = 12_400, ended = true))
        metrics.append(RunMetrics(runId = "chat-qa-run-1", goal = "plan", startedAtMs = now - day - 3_600_000L, totalMs = 6_300, ended = true,
            inputTokens = 8_200, outputTokens = 4_100))
        // A long first reply (table, quote, numbered list, rule) keeps the top of the chat well away from its end, so the
        // jump-to-latest button shows there on any phone height.
        app.conversations.append(main, Turn(
            "比較三個網路方案",
            "以下是三個方案的比較：\n\n| 方案 | 月費 | 速度 |\n| --- | --- | --- |\n| 基本 | NT$399 | 100M |\n| 進階 | NT$699 | 500M |\n" +
                "| 旗艦 | NT$999 | 1G |\n\n> 建議：家裡有多人同時看影片，選進階就夠了。\n\n1. 先確認合約到期日\n2. 打客服問續約優惠\n" +
                "3. 比較搬家時的移機費\n\n---\n\n需要的話，我可以把比較整理成表格寄給你，也可以提醒你合約到期前一個月再比一次價。",
            "succeeded", runId = "chat-qa-run-0",
        ))
        metrics.append(RunMetrics(runId = "chat-qa-run-2", goal = "riemann", startedAtMs = now - 600_000L, totalMs = 5_500, ended = true))
        metrics.append(RunMetrics(runId = "chat-qa-run-3", goal = "report", startedAtMs = now - 300_000L, totalMs = 83_000, ended = true))
        app.conversations.append(main, Turn(
            "幫我整理這週的行程",
            "好的，這週的重點如下：\n\n## 行程\n\n- **週一** 上午 10:00 團隊會議\n- **週三** 下午 2:00 與客戶簡報\n\n" +
                "提醒：週五前要交 `report-2026-11.pdf`。\n\n```text\nMeeting at 10:00, room 3\n```",
            "succeeded", runId = "chat-qa-run-1",
        ))
        app.conversations.append(main, Turn(
            "黎曼假設",
            "Your ChatGPT account (used by Codex) reached its Codex usage limit. It resets at Dec 4th, 2026 5:15 AM.",
            "failed", runId = "chat-qa-run-2",
        ))
        app.conversations.append(main, Turn("把月報匯出成 PDF", "已經匯出 **11 月月報**，存在下載資料夾。", "succeeded", runId = "chat-qa-run-3"),
            listOf(SharedFile("渥屋科技-2026年11月銷售簡報.pdf", 742_000, "Download/woowtech agent/渥屋科技-2026年11月銷售簡報.pdf", "content://com.wangzan101.mika.qa/none")))
        app.conversations.saveBotUiProfile(main, "週報助理", BotUiProfile(color = 1, palette = 2))
        app.conversations.append(other, Turn("關掉客廳的燈", "好的，客廳的燈已經關了。", "succeeded"))
        app.conversations.saveBotUiProfile(other, "客廳燈光", BotUiProfile(color = 3, palette = 2, expression = 1))
        instrumentation.runOnMainSync { app.chat.openConversation(main) }
    }

    @After fun tearDown() {
        scenario?.close()
        instrumentation.uiAutomation.setRotation(UiAutomation.ROTATION_UNFREEZE)
        flags.setThemeMode(theme)
        instrumentation.runOnMainSync { runCatching { AppLanguage.set(context, language) } }
        service?.let { s -> runCatching { BotServices.registry(context).remove(s.id) } }
        listOf(main, other, longMessage).forEach { id -> runCatching { app.conversations.delete(id) } }
    }

    private fun settle() {
        runCatching { compose.waitForIdle() }
        instrumentation.waitForIdleSync()
        SystemClock.sleep(1500)
    }

    private fun shot(name: String) {
        settle()
        val bitmap = instrumentation.uiAutomation.takeScreenshot() ?: return
        File(shots, "$name.png").outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
        // On a secondary Android user, adb cannot read another user's external app directory. Opt in to an internal
        // copy for run-as when collecting physical-device evidence; normal CI continues to use the external shots above.
        if (InstrumentationRegistry.getArguments().getString("copyShotsToAppData") == "true") {
            val internal = File(context.filesDir, "chat-settings-test-shots").apply { mkdirs() }
            File(internal, "$name.png").outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
        }
    }

    /** A string as the running activity shows it (its language). */
    private fun str(id: Int): String {
        var text = ""
        scenario!!.onActivity { text = it.getString(id) }
        return text
    }

    private fun exists(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes(atLeastOneRootRequired = false).isNotEmpty()

    private fun awaitTag(tag: String) = compose.waitUntil(20_000) { exists(tag) }

    private fun awaitGone(tag: String) = compose.waitUntil(20_000) { !exists(tag) }

    private fun awaitText(text: String, substring: Boolean = true) =
        compose.waitUntil(20_000) { compose.onAllNodesWithText(text, substring = substring).fetchSemanticsNodes(atLeastOneRootRequired = false).isNotEmpty() }

    private fun hideKeyboard() {
        scenario!!.onActivity { activity ->
            activity.getSystemService(InputMethodManager::class.java).hideSoftInputFromWindow(activity.window.decorView.windowToken, 0)
        }
        settle()
    }

    @Test fun chatAndSettingsLookLikeTheSite() {
        try {
            walk()
        } catch (t: Throwable) {
            // What was on screen and in the tree when it failed, for the run's evidence.
            runCatching { shot("chat-settings-fail") }
            runCatching { compose.onAllNodes(isRoot()).printToLog("ChatSettings") }
            throw t
        }
    }

    @Test fun longUserMessageCanBeExpandedAndCollapsed() {
        val words = (1..9).joinToString("\n") { "第 ${it} 行測試訊息" }
        app.conversations.append(longMessage, Turn(words, "收到", "succeeded"))
        instrumentation.runOnMainSync { app.chat.openConversation(longMessage) }
        scenario = ActivityScenario.launch(MainActivity::class.java)
        toChat()
        awaitTag("bot_ui_show_full")
        compose.onNodeWithTag("bot_ui_show_full").assertTextEquals(str(R.string.bot_ui_show_full)).performClick()
        compose.onNodeWithTag("bot_ui_show_full").performScrollTo().assertTextEquals(str(R.string.bot_ui_show_less)).performClick()
        compose.onNodeWithTag("bot_ui_show_full").assertTextEquals(str(R.string.bot_ui_show_full))
    }

    @Test fun robotSectionCanCollapseWithoutHidingSearchResults() {
        scenario = ActivityScenario.launch(MainActivity::class.java)
        toChat()
        compose.onNodeWithContentDescription(str(R.string.bot_ui_history)).performClick()
        awaitTag("bot_ui_robot_section")
        awaitText("客廳燈光", substring = false)
        compose.onNodeWithTag("bot_ui_robot_section").assertHasClickAction().performClick()
        compose.waitUntil(10_000) { compose.onAllNodesWithText("客廳燈光").fetchSemanticsNodes().isEmpty() }
        compose.onNodeWithTag("bot_ui_history_search").performTextReplacement("客廳燈光")
        awaitText("客廳燈光", substring = false)
        compose.onNodeWithTag("bot_ui_history_search").performTextClearance()
        awaitTag("bot_ui_robot_section")
        compose.onNodeWithTag("bot_ui_robot_section").performClick()
        awaitText("客廳燈光", substring = false)
    }

    @Test fun settingsPagesOpenAndReturnToTheSheet() {
        scenario = ActivityScenario.launch(MainActivity::class.java)
        toChat()
        compose.onNodeWithContentDescription(str(R.string.bot_ui_history)).performClick()
        awaitTag("bot_ui_history")
        val settings = str(R.string.settings_title)
        compose.onNodeWithContentDescription(settings).performClick()
        awaitText(settings, substring = false)
        compose.onNodeWithText(settings).performClick()
        awaitTag("bot_settings_sheet")
        for (id in listOf(
            R.string.settings_model, R.string.settings_phone_ops, R.string.settings_during_work,
            R.string.settings_language_appearance, R.string.settings_memory_data, R.string.settings_advanced,
        )) {
            val title = str(id)
            awaitText(title, substring = false)
            compose.onNodeWithText(title).performScrollTo().performClick()
            awaitTag("bot_settings_back")
            compose.onNodeWithTag("bot_settings_back").assertIsDisplayed().performClick()
            awaitGone("bot_settings_back")
            awaitTag("bot_settings_sheet")
        }
        compose.onNodeWithTag("bot_settings_close").performClick()
        awaitGone("bot_settings_sheet")
        awaitTag("bot_ui_history")
    }

    @Test fun primaryChatAndSettingsControlsExposeAccessibleActions() {
        scenario = ActivityScenario.launch(MainActivity::class.java)
        toChat()
        compose.onNodeWithTag("composer-plus").assertIsDisplayed().assertHasClickAction()
        compose.onNodeWithTag("composer-mic").assertIsDisplayed().assertHasClickAction()
        compose.onNodeWithTag("bot_ui_rename").assertIsDisplayed().assertHasClickAction()
        compose.onNodeWithContentDescription(str(R.string.bot_ui_history)).assertHasClickAction().performClick()
        awaitTag("bot_ui_history")
        val settings = str(R.string.settings_title)
        compose.onNodeWithContentDescription(settings).performClick()
        awaitText(settings, substring = false)
        compose.onNodeWithText(settings).performClick()
        awaitTag("bot_settings_close")
        compose.onNodeWithTag("bot_settings_close").assertIsDisplayed().assertHasClickAction()
    }

    @Test fun serviceAndNotificationSheetsKeepTheirActions() {
        for (mode in listOf(ThemeMode.Dark, ThemeMode.Light)) {
            flags.setThemeMode(mode)
            val suffix = if (mode == ThemeMode.Dark) "dark" else "light"
            ActivityScenario.launch(BotServicesActivity::class.java).use {
                awaitText("切換助理／服務", substring = false)
                awaitText("Chat QA", substring = false)
                compose.onNodeWithText("新增 woowtechbot 服務").assertIsDisplayed().assertHasClickAction()
                compose.onNodeWithContentDescription("管理登入／移除服務").assertHasClickAction()
                shot("service-settings-$suffix")
                val registry = BotServices.registry(context)
                val before = registry.state.value
                val launches = AtomicInteger()
                val monitor = ActivityLifecycleMonitorRegistry.getInstance()
                val callback = ActivityLifecycleCallback { activity, stage ->
                    if (activity is BotServiceActivity && stage == Stage.CREATED) launches.incrementAndGet()
                }
                instrumentation.runOnMainSync { monitor.addLifecycleCallback(callback) }
                PairingExchangeAudit.reset()
                try {
                    compose.onNodeWithText("新增 woowtechbot 服務").performClick()
                    awaitText(context.getString(R.string.bot_web_setup_title), substring = false)
                    compose.onNodeWithText(context.getString(R.string.bot_services_scan_qr)).assertHasClickAction()
                    val secret = "7KQ2M9XDH4TP" // Synthetic, never sent.
                    val link = "https://pairing.example/pair#code=$secret"
                    compose.onNodeWithContentDescription(context.getString(R.string.bot_web_pair_link)).performScrollTo().performTextReplacement(link)
                    compose.onNodeWithText(context.getString(R.string.bot_web_pair_continue)).performScrollTo().performClick()
                    awaitText(context.getString(R.string.bot_services_pair_confirm), substring = false)
                    compose.onNodeWithText("https://pairing.example", substring = true).assertIsDisplayed()
                    org.junit.Assert.assertTrue(compose.onAllNodesWithText(secret, substring = true, useUnmergedTree = true).fetchSemanticsNodes().isEmpty())
                    compose.onNodeWithText(context.getString(R.string.bot_services_cancel)).performClick()
                    awaitText(context.getString(R.string.bot_web_setup_title), substring = false)
                    org.junit.Assert.assertEquals(before, registry.state.value)
                    org.junit.Assert.assertEquals(0, launches.get())
                    org.junit.Assert.assertEquals(0 to 0, PairingExchangeAudit.counts())
                    val email = compose.onNodeWithText(context.getString(R.string.bot_web_email_open))
                    email.performScrollTo().assertHasClickAction()
                    compose.onNodeWithContentDescription(context.getString(R.string.bot_services_address)).performScrollTo()
                        .performTextReplacement("https://pairing.example")
                    email.performScrollTo().performClick()
                    awaitText(context.getString(R.string.bot_services_pair_confirm), substring = false)
                    compose.onNodeWithText("https://pairing.example", substring = true).assertIsDisplayed()
                    compose.onNodeWithText(context.getString(R.string.bot_web_email_confirm), substring = true).assertIsDisplayed()
                    compose.onNodeWithText(context.getString(R.string.bot_services_cancel)).performClick()
                    org.junit.Assert.assertEquals(before, registry.state.value)
                    org.junit.Assert.assertEquals(0, launches.get())
                    org.junit.Assert.assertEquals(0 to 0, PairingExchangeAudit.counts())
                    compose.onNodeWithText(context.getString(R.string.bot_services_cancel)).performClick()
                } finally { instrumentation.runOnMainSync { monitor.removeLifecycleCallback(callback) } }
            }
            ActivityScenario.launch(BotPushSettingsActivity::class.java).use {
                awaitText("機器人通知", substring = false)
                awaitText("Chat QA", substring = false)
                compose.onNodeWithContentDescription("允許機器人通知").assertIsDisplayed()
                compose.onNodeWithText("Android 通知設定").assertHasClickAction()
                shot("notification-settings-$suffix")
            }
        }
    }

    private fun walk() {
        instrumentation.uiAutomation.setRotation(UiAutomation.ROTATION_FREEZE_0)
        settle()
        scenario = ActivityScenario.launch(MainActivity::class.java)
        for (mode in listOf(ThemeMode.Dark, ThemeMode.Light)) {
            flags.setThemeMode(mode)
            look(if (mode == ThemeMode.Dark) "dark" else "light")
        }
    }

    private fun look(theme: String) {
        val prefix = "chat-settings-$theme"
        toChat()

        // The bottom of the conversation: the failed turn's error card, the file rows and the digest chips.
        awaitTag("bot_ui_files")
        awaitTag("bot_ui_digest")
        awaitTag("bot_ui_error_card")
        compose.onNodeWithTag("composer-mic").assertIsDisplayed()
        shot("$prefix-1-chat")

        // The top: the day line, the user's gradient bubble, the reply bubble with a table, and jump to latest.
        compose.onNodeWithTag("bot_ui_chat_list").performScrollToIndex(0)
        awaitTag("bot_ui_day")
        awaitTag("bot_ui_jump_latest")
        shot("$prefix-2-chat-top")
        compose.onNodeWithTag("bot_ui_jump_latest").performClick()
        awaitGone("bot_ui_jump_latest")

        // The composer with words in it: the send button in the conversation's colour.
        compose.onNodeWithTag("composer-field").performTextReplacement("明天早上九點提醒我開週會")
        awaitTag("composer-send")
        hideKeyboard()
        shot("$prefix-3-composer")
        compose.onNodeWithTag("composer-field").performTextClearance()
        hideKeyboard()
        awaitGone("composer-send")

        // Another conversation, in orange.
        instrumentation.runOnMainSync { app.chat.openConversation(other) }
        awaitText("關掉客廳的燈")
        shot("$prefix-4-other-colour")
        instrumentation.runOnMainSync { app.chat.openConversation(main) }
        awaitTag("bot_ui_files")

        // Settings from the inbox's gear: the sheet over the inbox.
        compose.onNodeWithContentDescription(str(R.string.bot_ui_history)).performClick()
        awaitTag("bot_ui_history")
        val settings = str(R.string.settings_title)
        compose.onNodeWithContentDescription(settings).performClick()
        awaitText(settings, substring = false)
        compose.onNodeWithText(settings).performClick()
        awaitTag("bot_settings_sheet")
        awaitTag("bot_settings_close")
        shot("$prefix-5-settings")

        // One settings page: switches and rows in the site's language, ‹ 設定 back.
        val duringWork = str(R.string.settings_during_work)
        awaitText(duringWork, substring = false)
        compose.onNodeWithText(duringWork).performClick()
        awaitTag("bot_settings_back")
        shot("$prefix-6-settings-page")
        compose.onNodeWithTag("bot_settings_back").performClick()
        awaitGone("bot_settings_back")

        // About: the site's dialog from the 說明 section.
        compose.onNodeWithTag("settings_about_row").performScrollTo().performClick()
        awaitTag("bot_ui_about")
        shot("$prefix-7-about")
        compose.onNodeWithTag("bot_ui_about_close").performClick()
        awaitGone("bot_ui_about")

        // ✕ closes the sheet; the inbox it was opened over is still there.
        compose.onNodeWithTag("bot_settings_close").performClick()
        awaitGone("bot_settings_sheet")
        awaitTag("bot_ui_history")
    }

    /** From the inbox (a phone shows it as a page) to the chat. */
    private fun toChat() {
        compose.waitUntil(20_000) { exists("bot_ui_history") || exists("composer-field") }
        val back = str(R.string.bot_ui_back)
        if (compose.onAllNodesWithText(back).fetchSemanticsNodes(atLeastOneRootRequired = false).isNotEmpty()) {
            compose.onNodeWithText(back).performClick()
        }
        awaitTag("composer-field")
        val inbox = str(R.string.bot_ui_history)
        compose.waitUntil(20_000) {
            compose.onAllNodesWithContentDescription(inbox).fetchSemanticsNodes(atLeastOneRootRequired = false).isNotEmpty()
        }
        settle()
    }
}
