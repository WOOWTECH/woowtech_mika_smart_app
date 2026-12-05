package com.wangzan101.mika.woowbot

import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.After
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/** UiAutomation serviceInfo experiment only; not a TalkBack or real-service certification. */
@RunWith(AndroidJUnit4::class)
class BotWebScreenReaderLikeControlDeviceTest {
    private val fixture = BotWebFocusHostControlDeviceTest()
    @Before fun setUp() = fixture.setUp()
    @After fun tearDown() = fixture.tearDown()

    @Test fun vanillaTextareaScreenReaderLikeActionClick() = fixture.screenReaderLikeVanilla("訊息輸入", "composer")
    @Test fun vanillaEditorScreenReaderLikeActionClick() = fixture.screenReaderLikeVanilla("富文字輸入", "editor")
}
