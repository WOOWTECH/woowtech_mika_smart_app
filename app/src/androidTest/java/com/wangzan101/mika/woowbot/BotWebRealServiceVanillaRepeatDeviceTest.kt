package com.wangzan101.mika.woowbot

import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.After
import org.junit.AfterClass
import org.junit.Before
import org.junit.BeforeClass
import org.junit.Test
import org.junit.runner.RunWith

/** Raw platform controls. Known upstream failures stay failures, separate from product acceptance. */
@RunWith(AndroidJUnit4::class)
class BotWebRealServiceVanillaRepeatDeviceTest {
    private val fixture = BotWebRealServiceVanillaDeviceTest().apply { readerBinding = classBinding }
    @Before fun setUp() = fixture.setUp()
    @After fun tearDown() = fixture.tearDown()
    companion object {
        private val classBinding = ReaderLikeClassBinding("vanilla-repeat")
        @BeforeClass @JvmStatic fun bindReaderForClass() = classBinding.setUp()
        @AfterClass @JvmStatic fun restoreReaderAfterClass() = classBinding.tearDown()
    }
    @Test fun vanillaRepeatedTextareaActionClickPreservesComposition() = fixture.repeatedActivation("訊息輸入", "composer", false)
    @Test fun vanillaRepeatedEditorActionClickPreservesComposition() = fixture.repeatedActivation("富文字輸入", "editor", false)
    @Test fun vanillaFocusedTextareaActionClickReopensIme() = fixture.repeatedActivation("訊息輸入", "composer", true)
    @Test fun vanillaFocusedEditorActionClickReopensIme() = fixture.repeatedActivation("富文字輸入", "editor", true)
}
