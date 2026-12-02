package com.wangzan101.mika.woowbot

import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.After
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/** Fresh product Activity/profile per case; kept separate from the original nine test IDs. */
@RunWith(AndroidJUnit4::class)
class BotAccessibleWebViewRegressionDeviceTest {
    private val fixture = BotWebImeAccessibilityDeviceTest()
    @Before fun setUp() = fixture.setUp()
    @After fun tearDown() = fixture.tearDown()

    @Test fun repeatedTextareaActionClickPreservesComposition() =
        fixture.repeatedActivationDuringComposition("訊息輸入", "composer")
    @Test fun repeatedEditorActionClickPreservesComposition() =
        fixture.repeatedActivationDuringComposition("富文字輸入", "editor")
    @Test fun nonEditableButtonActionClickActivatesExactlyOnce() = fixture.independentButtonActivation(false)
    @Test fun nonEditableButtonTouchActivatesExactlyOnce() = fixture.independentButtonActivation(true)
}
