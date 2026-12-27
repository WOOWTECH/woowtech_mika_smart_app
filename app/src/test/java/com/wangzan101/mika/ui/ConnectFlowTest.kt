package com.wangzan101.mika.ui

import com.wangzan101.mika.core.model.ListFailure
import com.wangzan101.mika.core.model.ModelError
import com.wangzan101.mika.core.net.ProxyFailure
import com.wangzan101.mika.settings.Problem
import com.wangzan101.mika.settings.ProviderPresets
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** WOOWTECH fork (model onboarding 12/27): 「連接 AI」流程裡的純函式(settings-audit-20261227 §5.3)。未執行過,見 model-onboarding-1227.md。 */
class ConnectFlowTest {
    @Test fun signInEntriesOpenTheirSheet() {
        assertEquals(SignInKind.ChatGpt, ConnectFlow.signInKind(ConnectEntry.ChatGpt))
        assertEquals(SignInKind.OpenRouter, ConnectFlow.signInKind(ConnectEntry.OpenRouter))
        assertEquals(SignInKind.Xai, ConnectFlow.signInKind(ConnectEntry.Xai))
        assertNull(ConnectFlow.signInKind(ConnectEntry.ApiKey))
        assertNull(ConnectFlow.signInKind(null))
    }

    @Test fun keyEntriesUseTheQuickForm() {
        assertTrue(ConnectFlow.quickMode(ConnectEntry.ApiKey))
        assertTrue(ConnectFlow.quickMode(ConnectEntry.SelfHosted))
        assertTrue(ConnectFlow.quickMode(ConnectEntry.CustomUrl))
        assertFalse(ConnectFlow.quickMode(ConnectEntry.ChatGpt))
        assertFalse(ConnectFlow.quickMode(null))
    }

    @Test fun presetsAndFirstChoice() {
        assertNull(ConnectFlow.presetFor(ConnectEntry.ApiKey))
        assertNull(ConnectFlow.initialChoice(ConnectEntry.ApiKey))
        assertEquals("Ollama", ConnectFlow.presetFor(ConnectEntry.SelfHosted))
        assertEquals(ProviderPresets.custom.label, ConnectFlow.presetFor(ConnectEntry.CustomUrl))
        assertEquals(ConnectFlow.OTHER, ConnectFlow.initialChoice(ConnectEntry.SelfHosted))
        assertEquals(ConnectFlow.OTHER, ConnectFlow.initialChoice(ConnectEntry.CustomUrl))
    }

    /** 四家常見的名字要真的是預設裡的 label,點了才選得上。 */
    @Test fun quickPresetsExist() {
        val labels = ProviderPresets.all.map { it.label }
        ConnectFlow.QUICK_PRESETS.forEach { assertTrue(it, it in labels) }
        assertTrue("Ollama" in labels)
    }

    @Test fun nothingPickedShowsOnlyTheList() {
        val f = ConnectFlow.quickFields(null, advanced = false, urlEditable = false, isCustom = false, noList = false, manual = false)
        assertFalse(f.key)
        assertFalse(f.allPresets)
        assertFalse(f.advancedToggle)
        assertFalse(f.saveUntested)
    }

    @Test fun knownProviderShowsKeyAndHidesTheRestUntilAdvanced() {
        val closed = ConnectFlow.quickFields("OpenAI", advanced = false, urlEditable = false, isCustom = false, noList = false, manual = false)
        assertTrue(closed.key)
        assertTrue(closed.advancedToggle)
        assertFalse(closed.url)
        assertFalse(closed.model)
        assertFalse(closed.manualToggle)
        assertFalse(closed.saveUntested)
        val open = ConnectFlow.quickFields("OpenAI", advanced = true, urlEditable = false, isCustom = false, noList = false, manual = false)
        assertTrue(open.manualToggle)
        assertTrue(open.saveUntested)
        // 這四家網址固定,進階裡也沒有網址
        assertFalse(open.url)
    }

    /** 沒列出模型、或已經手填模型名時,模型名一欄不能收起來(不填連不上)。 */
    @Test fun modelFieldStaysWhenNeeded() {
        assertTrue(ConnectFlow.quickFields("Gemini", false, false, false, noList = true, manual = false).model)
        assertTrue(ConnectFlow.quickFields("Gemini", false, false, false, noList = false, manual = true).model)
    }

    @Test fun otherShowsTheFullForm() {
        val custom = ConnectFlow.quickFields(ConnectFlow.OTHER, advanced = false, urlEditable = true, isCustom = true, noList = false, manual = false)
        assertTrue(custom.allPresets)
        assertTrue(custom.key)
        assertTrue(custom.url)
        assertTrue(custom.kind)
        assertTrue(custom.name)
        assertTrue(custom.manualToggle)
        assertTrue(custom.saveUntested)
        assertFalse(custom.advancedToggle)
        val selfHosted = ConnectFlow.quickFields(ConnectFlow.OTHER, false, urlEditable = true, isCustom = false, noList = false, manual = false)
        assertTrue(selfHosted.url)
        assertFalse(selfHosted.kind)
    }

    @Test fun progressPrefersTheRunningTestThenFailureThenConnected() {
        assertEquals(ConnectProgress.Testing("OpenAI"), ConnectFlow.progress(ListState.Running, "OpenAI", "DeepSeek", "deepseek-chat"))
        assertEquals(
            ConnectProgress.Failed(ConnectFailure.BadKey, "boom"),
            ConnectFlow.progress(ListState.Failed("boom", ConnectFailure.BadKey), "OpenAI", "DeepSeek", "deepseek-chat"),
        )
        assertEquals(ConnectProgress.Connected("DeepSeek", "deepseek-chat"), ConnectFlow.progress(ListState.Idle, "OpenAI", "DeepSeek", "deepseek-chat"))
        // 沒有名字時用模型名
        assertEquals(ConnectProgress.Connected("m", "m"), ConnectFlow.progress(ListState.Idle, "x", "", "m"))
        assertNull(ConnectFlow.progress(ListState.Idle, "OpenAI", null, null))
    }

    /** 失敗的分類不影響相等:原本比對 ListState.Failed(訊息) 的測試照舊成立。 */
    @Test fun failureKindIsNotPartOfEquality() {
        assertEquals(ListState.Failed("x"), ListState.Failed("x", ConnectFailure.Unreachable))
        assertEquals(ConnectFailure.Other, ListState.Failed("x").failure)
        assertEquals(ConnectFailure.Unreachable, ListState.Failed("x", ConnectFailure.Unreachable).failure)
    }

    @Test fun modelErrorsInPlainWords() {
        assertEquals(ConnectFailure.BadKey, ConnectFlow.failureOf(ModelError.Auth()))
        assertEquals(ConnectFailure.BadKey, ConnectFlow.failureOf(ModelError.SignInExpired()))
        assertEquals(ConnectFailure.NotAllowed, ConnectFlow.failureOf(ModelError.QuotaExceeded()))
        assertEquals(ConnectFailure.NotAllowed, ConnectFlow.failureOf(ModelError.ModelNotAvailable("m")))
        assertEquals(ConnectFailure.NotAllowed, ConnectFlow.failureOf(ModelError.ModelNotFound("m")))
        assertEquals(ConnectFailure.NotAllowed, ConnectFlow.failureOf(ModelError.AccountPlanNotAllowed("xAI")))
        assertEquals(ConnectFailure.Unreachable, ConnectFlow.failureOf(ModelError.Network()))
        assertEquals(ConnectFailure.Unreachable, ConnectFlow.failureOf(ModelError.Proxy(ProxyFailure.Unreachable)))
        assertEquals(ConnectFailure.Other, ConnectFlow.failureOf(ModelError.Server(502)))
        assertEquals(ConnectFailure.Other, ConnectFlow.failureOf(ModelError.RateLimited(null)))
    }

    @Test fun listFailuresInPlainWords() {
        assertEquals(ConnectFailure.BadKey, ConnectFlow.failureOf(ListFailure.Auth))
        assertEquals(ConnectFailure.NotAllowed, ConnectFlow.failureOf(ListFailure.Quota))
        assertEquals(ConnectFailure.Unreachable, ConnectFlow.failureOf(ListFailure.Network))
        assertEquals(ConnectFailure.Unreachable, ConnectFlow.failureOf(ListFailure.BadUrl))
        assertEquals(ConnectFailure.Other, ConnectFlow.failureOf(ListFailure.Server))
        assertEquals(ConnectFailure.Other, ConnectFlow.failureOf(ListFailure.BadResponse))
    }

    @Test fun blockedCardGoesToConnectOnlyWhenTheAiIsMissing() {
        assertTrue(ConnectFlow.blockedNeedsAi(listOf(Problem.NoModel)))
        assertFalse(ConnectFlow.blockedNeedsAi(listOf(Problem.NotificationsOff)))
        assertFalse(ConnectFlow.blockedNeedsAi(null))
        assertFalse(ConnectFlow.blockedNeedsAi(emptyList()))
    }

    /** 審查修正 12/27: 同時還缺別的時照舊「去設定」(設定首頁一次看到全部問題),不要連好 AI 後又被擋一次。 */
    @Test fun blockedCardKeepsSettingsWhenMoreThanTheAiIsMissing() {
        assertFalse(ConnectFlow.blockedNeedsAi(listOf(Problem.NoModel, Problem.SystemTooOld)))
        assertFalse(ConnectFlow.blockedNeedsAi(listOf(Problem.SystemTooOld, Problem.NoModel)))
        assertTrue(ConnectFlow.blockedNeedsAi(listOf(Problem.NoModel, Problem.NoModel)))
    }

    @Test fun nudgeOnlyForDeferredWithoutAi() {
        assertTrue(ConnectFlow.showNudge(hasMainModel = false, botServicesSaved = false, setupDeferred = true))
        assertFalse(ConnectFlow.showNudge(hasMainModel = true, botServicesSaved = false, setupDeferred = true))
        assertFalse(ConnectFlow.showNudge(hasMainModel = false, botServicesSaved = true, setupDeferred = true))
        assertFalse(ConnectFlow.showNudge(hasMainModel = false, botServicesSaved = false, setupDeferred = false))
    }
}
