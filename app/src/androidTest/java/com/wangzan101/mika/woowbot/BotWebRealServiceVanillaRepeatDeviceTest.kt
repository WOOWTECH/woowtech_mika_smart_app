package com.wangzan101.mika.woowbot

import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.After
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/** Raw platform controls. Known upstream failures stay failures, separate from product acceptance. */
@RunWith(AndroidJUnit4::class)
class BotWebRealServiceVanillaRepeatDeviceTest {
    private val fixture = BotWebRealServiceVanillaDeviceTest()
    @Before fun setUp() = fixture.setUp()
    @After fun tearDown() = fixture.tearDown()
    @Test fun vanillaRepeatedTextareaActionClickPreservesComposition() = fixture.repeatedActivation("訊息輸入", "composer", false)
    @Test fun vanillaRepeatedEditorActionClickPreservesComposition() = fixture.repeatedActivation("富文字輸入", "editor", false)
    @Test fun vanillaFocusedTextareaActionClickReopensIme() = fixture.repeatedActivation("訊息輸入", "composer", true)
    @Test fun vanillaFocusedEditorActionClickReopensIme() = fixture.repeatedActivation("富文字輸入", "editor", true)
}
