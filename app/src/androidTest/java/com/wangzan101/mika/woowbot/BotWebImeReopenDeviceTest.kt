package com.wangzan101.mika.woowbot

import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.After
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/** New default-automation regressions, reported separately from the unchanged original 9/4. */
@RunWith(AndroidJUnit4::class)
class BotWebImeReopenDeviceTest {
    private val fixture = BotWebImeAccessibilityDeviceTest()
    @Before fun setUp() = fixture.setUp()
    @After fun tearDown() = fixture.tearDown()
    @Test fun focusedTextareaActionClickReopensIme() = fixture.focusedActionClickReopensIme("訊息輸入", "composer")
    @Test fun focusedEditorActionClickReopensIme() = fixture.focusedActionClickReopensIme("富文字輸入", "editor")
}
