// WOOWTECH fork: model onboarding ("連接 AI") flow, settings-audit-20261227 §5.3 (owner 2026-12-27 via cluster1, decision (c)8).
// Not part of upstream Mika; see docs-woowtech/FORK.md. Pure parts only here (JVM tests in ConnectFlowTest); the pages are
// WelcomeScreen.kt and ModelSetupScreen.kt.
package com.wangzan101.mika.ui

import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import com.wangzan101.mika.R
import com.wangzan101.mika.core.model.ListFailure
import com.wangzan101.mika.core.model.ModelError
import com.wangzan101.mika.i18n.tr
import com.wangzan101.mika.settings.Problem
import com.wangzan101.mika.settings.ProviderPresets
import com.wangzan101.mika.ui.components.LocalSettingsLook
import com.wangzan101.mika.ui.theme.LocalMikaColors
import com.wangzan101.mika.ui.theme.MikaIcons
import com.wangzan101.mika.ui.theme.MikaTheme
import com.wangzan101.mika.ui.theme.WoowSheetDarkColors
import com.wangzan101.mika.ui.theme.WoowSheetLightColors

/**
 * 「連接 AI」第 1 頁上的一個選擇。前三個是推薦路徑（卡片三列），後三個收在「其他連接方式」裡。
 * 「我已經有 woowtechbot 服務」不在這裡：它開的是另一個 Activity（BotServicesActivity），不進設定模型頁。
 */
enum class ConnectEntry { ChatGpt, OpenRouter, ApiKey, Xai, SelfHosted, CustomUrl }

/** 連不上時給一般人看的一句原因（設計 5.3 第 3 頁）；技術細節另外收在「詳細資訊」。 */
enum class ConnectFailure { BadKey, NotAllowed, Unreachable, Other }

/** 設定模型頁頂上那張狀態卡：正在測試、可以用了、沒連上。什麼都還沒做時為 null（不顯示）。 */
sealed interface ConnectProgress {
    data class Testing(val name: String) : ConnectProgress
    data class Connected(val name: String, val model: String) : ConnectProgress
    data class Failed(val failure: ConnectFailure, val detail: String) : ConnectProgress
}

/** 填 API Key 的精簡表單（設計 5.3 第 2 頁）這一刻要顯示哪些欄位，見 [ConnectFlow.quickFields]。 */
data class QuickFields(
    /** 13 家服務商的膠囊全列出來（選了「其他…」）。 */
    val allPresets: Boolean,
    /** 「貼上 API Key」一欄和主要鈕「連接」。 */
    val key: Boolean,
    /** 「進階」開關（網址、介面類型、模型名、不測試直接儲存收在裡面）。 */
    val advancedToggle: Boolean,
    val url: Boolean,
    val kind: Boolean,
    val name: Boolean,
    val model: Boolean,
    /** 「手動填寫模型名」。 */
    val manualToggle: Boolean,
    /** 「不測試，直接儲存」。 */
    val saveUntested: Boolean,
)

object ConnectFlow {
    /** 精簡表單裡「其他…」那一列的記號（不是服務商名）。 */
    const val OTHER = "\u0000other"

    /** 精簡表單先列的四家（再加「其他…」共五列）。名字要和 [ProviderPresets.all] 的 label 一樣。 */
    val QUICK_PRESETS = listOf("OpenAI", "Anthropic", "Gemini", "OpenRouter")

    /** 這個選擇要先打開哪一家的帳號登入說明面板；不是帳號登入的為 null。 */
    fun signInKind(entry: ConnectEntry?): SignInKind? = when (entry) {
        ConnectEntry.ChatGpt -> SignInKind.ChatGpt
        ConnectEntry.OpenRouter -> SignInKind.OpenRouter
        ConnectEntry.Xai -> SignInKind.Xai
        else -> null
    }

    /** 走精簡表單的選擇：填 Key、自己架的服務、自訂網址。帳號登入的照舊頁面（面板關掉後還看得到完整表單）。 */
    fun quickMode(entry: ConnectEntry?): Boolean =
        entry == ConnectEntry.ApiKey || entry == ConnectEntry.SelfHosted || entry == ConnectEntry.CustomUrl

    /** 一進精簡表單就先選好的服務商預設；為 null 是不先選（「我有 API Key」要使用者自己點一家）。 */
    fun presetFor(entry: ConnectEntry?): String? = when (entry) {
        ConnectEntry.SelfHosted -> "Ollama"
        ConnectEntry.CustomUrl -> ProviderPresets.custom.label
        else -> null
    }

    /** 精簡表單一開始點中的那一列：自己架、自訂網址直接是「其他…」（完整欄位）；「我有 API Key」什麼都沒點。 */
    fun initialChoice(entry: ConnectEntry?): String? = if (presetFor(entry) != null) OTHER else null

    /**
     * 精簡表單的欄位。[chosen] 是點中的那一列（四家之一、[OTHER] 或 null），[advanced] 是「進階」開了沒有。
     * - 還沒點：只有五列。
     * - 點了四家之一：Key 欄＋「連接」；網址等收進「進階」。這四家的網址固定，所以「進階」裡只有模型名和不測試直接儲存。
     *   沒列出模型（[noList]）或已經手動填模型名（[manual]）時，模型名一欄不收起來——不填就連不上。
     * - 點了「其他…」：照舊的完整表單（全部膠囊、該有的網址／介面類型／名字），不再收起。
     */
    fun quickFields(
        chosen: String?, advanced: Boolean,
        urlEditable: Boolean, isCustom: Boolean, noList: Boolean, manual: Boolean,
    ): QuickFields {
        val showModel = noList || manual
        return when (chosen) {
            null -> QuickFields(
                allPresets = false, key = false, advancedToggle = false, url = false, kind = false, name = false,
                model = false, manualToggle = false, saveUntested = false,
            )
            OTHER -> QuickFields(
                allPresets = true, key = true, advancedToggle = false, url = urlEditable, kind = isCustom, name = isCustom,
                model = showModel, manualToggle = !noList, saveUntested = true,
            )
            else -> QuickFields(
                allPresets = false, key = true, advancedToggle = true, url = advanced && urlEditable, kind = advanced && isCustom,
                name = advanced && isCustom, model = showModel, manualToggle = advanced && !noList, saveUntested = advanced,
            )
        }
    }

    /**
     * 狀態卡要說什麼。[test] 是表單的測試進度；[mainName]、[mainModel] 是現在的主模型（沒有為 null）。
     * 正在測試、測試失敗優先（剛按了「連接」，要看到結果）；否則有主模型就是「可以用了」。
     */
    fun progress(test: ListState, providerName: String, mainName: String?, mainModel: String?): ConnectProgress? = when {
        test == ListState.Running -> ConnectProgress.Testing(providerName)
        test is ListState.Failed -> ConnectProgress.Failed(test.failure, test.message)
        mainModel != null -> ConnectProgress.Connected(mainName?.takeIf { it.isNotBlank() } ?: mainModel, mainModel)
        else -> null
    }

    /**
     * 金鑰裡有放不進 HTTP 標頭的字元時的錯誤型別名（12/27 BadKey 對應修正）。這兩個型別是上游第一批
     * （claude/upstream-fixes-batch1-1227，上游 fa7375bcb）才加的：`ModelError.IllegalHeader`、`ListFailure.IllegalKey`。
     * 這條分支單獨時還沒有它們，不能直接寫 `is ModelError.IllegalHeader`（編不過），所以用名字認；兩條合併後
     * 可以改成直接比對型別，ConnectFlowTest 的 upstreamKeyCharErrors* 兩個測試照樣守著。
     * 沒有對應時它們會掉進 `else` 變成「其他錯誤」，使用者看不出是金鑰貼錯。
     */
    private const val ILLEGAL_HEADER_ERROR = "IllegalHeader"
    private const val ILLEGAL_KEY_LIST_FAILURE = "IllegalKey"

    /** 試調用出錯的白話分類。 */
    fun failureOf(e: ModelError): ConnectFailure = when {
        e is ModelError.Auth || e is ModelError.SignInExpired -> ConnectFailure.BadKey
        e.javaClass.simpleName == ILLEGAL_HEADER_ERROR -> ConnectFailure.BadKey
        e is ModelError.QuotaExceeded || e is ModelError.ModelNotAvailable || e is ModelError.ModelNotFound ||
            e is ModelError.ToolsUnsupported || e is ModelError.AccountPlanNotAllowed || e is ModelError.ChatGptNotEligible ||
            e is ModelError.ChatGptLimitReached -> ConnectFailure.NotAllowed
        e is ModelError.Network || e is ModelError.Proxy -> ConnectFailure.Unreachable
        else -> ConnectFailure.Other
    }

    /** 列模型出錯的白話分類。 */
    fun failureOf(r: ListFailure): ConnectFailure = when {
        r == ListFailure.Auth || r.name == ILLEGAL_KEY_LIST_FAILURE -> ConnectFailure.BadKey
        r == ListFailure.Quota -> ConnectFailure.NotAllowed
        r == ListFailure.Network || r == ListFailure.ProxyUnreachable || r == ListFailure.ProxyAuth ||
            r == ListFailure.BadUrl -> ConnectFailure.Unreachable
        else -> ConnectFailure.Other
    }

    /**
     * 金鑰 [key] 有放不進 HTTP 標頭的字元（換行、其他控制字元、非 ASCII，如中文、全形符號、表情）。
     * 規則和 OkHttp 4.12 的 `Headers.checkValue` 一樣：只收制表符和 U+0020..U+007E（上游第一批的 `ApiKeyText.isHeaderLegal` 同規則）。
     * 查的是要拿去發請求的那段（呼叫方已經 trim 過，首尾的換行不算）。
     */
    fun keyHasIllegalChars(key: String?): Boolean = key != null && key.any { c -> c != '\t' && c.code !in 0x20..0x7E }

    /**
     * 表單測試失敗時再看一次金鑰本身：金鑰放不進標頭，請求根本發不出去，不管錯誤被包成什麼型別
     * （這條分支單獨時 OkHttp 的 IllegalArgumentException 會被試調用包成 BadResponse；合併上游後是 IllegalHeader／IllegalKey），
     * 都說「金鑰有誤」。金鑰沒問題時照原本的分類。
     */
    fun failureFor(failure: ConnectFailure, key: String?): ConnectFailure =
        if (keyHasIllegalChars(key)) ConnectFailure.BadKey else failure

    /**
     * 對話裡「還不能開始任務」那張卡：只缺 AI 時按鈕改成「連接 AI」，直接開第 1 頁，不經過設定首頁。
     * 同時還缺別的（例如無障礙沒開）照舊「去設定」：設定首頁一次看得到全部問題，連好 AI 後不會再被擋一次（審查修正 12/27）。
     */
    fun blockedNeedsAi(problems: List<Problem>?): Boolean = problems != null && problems.toSet() == setOf(Problem.NoModel)

    /** 輸入列上方「連一個 AI 才能開始」小卡：選過「稍後設定」、還沒有主模型、也沒存 woowtechbot 服務時才出現。 */
    fun showNudge(hasMainModel: Boolean, botServicesSaved: Boolean, setupDeferred: Boolean): Boolean =
        setupDeferred && !hasMainModel && !botServicesSaved
}

/** 「連接 AI」流程的文字。 */
object ConnectCopy {
    val TITLE: String get() = tr(R.string.connect_title)
    val SETUP_TITLE: String get() = tr(R.string.connect_setup_title)
    val SETUP_LEAD: String get() = tr(R.string.connect_setup_lead)
    val LEAD: String get() = tr(R.string.connect_lead)
    val CHATGPT: String get() = tr(R.string.connect_chatgpt)
    val CHATGPT_NOTE: String get() = tr(R.string.connect_chatgpt_note)
    val OPENROUTER: String get() = tr(R.string.connect_openrouter)
    val OPENROUTER_NOTE: String get() = tr(R.string.connect_openrouter_note)
    val API_KEY: String get() = tr(R.string.connect_api_key)
    val API_KEY_NOTE: String get() = tr(R.string.connect_api_key_note)
    val OTHER_WAYS: String get() = tr(R.string.connect_other_ways)
    val HIDE_OTHER_WAYS: String get() = tr(R.string.connect_hide_other_ways)
    val XAI: String get() = tr(R.string.connect_xai)
    val SELF_HOSTED: String get() = tr(R.string.connect_self_hosted)
    val SELF_HOSTED_NOTE: String get() = tr(R.string.connect_self_hosted_note)
    val CUSTOM_URL: String get() = tr(R.string.connect_custom_url)
    val HAVE_SERVICE: String get() = tr(R.string.connect_have_service)
    val HAVE_SERVICE_NOTE: String get() = tr(R.string.connect_have_service_note)
    val LATER: String get() = tr(R.string.connect_later)
    val PICK_PROVIDER: String get() = tr(R.string.connect_pick_provider)
    val OTHER_PROVIDER: String get() = tr(R.string.connect_other_provider)
    val PASTE_KEY: String get() = tr(R.string.connect_paste_key)
    val CONNECT: String get() = tr(R.string.connect_connect)
    val ADVANCED: String get() = tr(R.string.connect_advanced)
    val TRY_AGAIN: String get() = tr(R.string.connect_try_again)
    val ANOTHER_WAY: String get() = tr(R.string.connect_another_way)
    val DETAILS: String get() = tr(R.string.connect_details)
    val START_CHAT: String get() = tr(R.string.connect_start_chat)
    val DONE: String get() = tr(R.string.connect_done)
    val CONNECT_AI: String get() = tr(R.string.connect_ai)
    val CHANGE_AI: String get() = tr(R.string.connect_change_ai)
    val NOT_CONNECTED: String get() = tr(R.string.connect_not_connected)
    val NUDGE: String get() = tr(R.string.connect_nudge)

    fun testing(name: String) = tr(R.string.connect_testing, name)
    fun working(name: String) = tr(R.string.connect_working, name)
    fun connected(name: String) = tr(R.string.connect_connected, name)

    fun failure(f: ConnectFailure): String = tr(
        when (f) {
            ConnectFailure.BadKey -> R.string.connect_fail_key
            ConnectFailure.NotAllowed -> R.string.connect_fail_plan
            ConnectFailure.Unreachable -> R.string.connect_fail_network
            ConnectFailure.Other -> R.string.connect_fail_other
        },
    )
}

/**
 * 「連接 AI」頁的長相：woowtech 版（[botUi]）用設定面板的色票和設定元件（卡片 12 圓角、列 44、32 圓圖示、墨色膠囊按鈕，
 * 見 [LocalSettingsLook]），和從設定裡打開的模型頁一致；其他品牌照舊。
 */
@Composable
internal fun ConnectLook(botUi: Boolean, content: @Composable () -> Unit) {
    if (!botUi) return content()
    val colors = if (MikaTheme.colors.isDark) WoowSheetDarkColors else WoowSheetLightColors
    CompositionLocalProvider(LocalMikaColors provides colors, LocalSettingsLook provides true, content = content)
}

/** 輸入列上方的小卡：「連一個 AI 才能開始」＋「連接 AI」，不擋住瀏覽（設計 5.3「之後」）。 */
@Composable
internal fun ConnectAiLine(onOpen: () -> Unit) {
    if (botUiEnabled(androidx.compose.ui.platform.LocalContext.current)) {
        BotUiInfoCard(MikaIcons.Spark, MikaTheme.colors.warn, ConnectCopy.NUDGE, titleStyle = BotUiType.Body13) {
            BotUiInfoAction(ConnectCopy.CONNECT_AI, onOpen, Modifier.testTag("connect-ai-open"), accent = true)
        }
        return
    }
    com.wangzan101.mika.ui.components.GroupCard {
        com.wangzan101.mika.ui.components.ListRow(
            MikaIcons.Spark, ConnectCopy.NUDGE, first = true, onClick = onOpen,
        ) {
            com.wangzan101.mika.ui.components.RowValue(ConnectCopy.CONNECT_AI, com.wangzan101.mika.ui.components.ValueTone.Link)
        }
    }
}
