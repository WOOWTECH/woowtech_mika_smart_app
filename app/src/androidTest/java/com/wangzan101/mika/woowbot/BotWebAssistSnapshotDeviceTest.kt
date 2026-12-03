package com.wangzan101.mika.woowbot

import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.After
import org.junit.AfterClass
import org.junit.Before
import org.junit.BeforeClass
import org.junit.Test
import org.junit.runner.RunWith

/** Separate Activity/profile/process cohort: never warms the input acceptance methods. */
@RunWith(AndroidJUnit4::class)
class BotWebAssistSnapshotDeviceTest {
    private val fixture = BotWebImeAccessibilityDeviceTest().apply {
        automationFlags = ReaderLikeServiceFixture.AUTOMATION_FLAGS
        expectedWebViewClass = BotInputPreservingWebView::class.java
    }

    @Before fun setUp() {
        classBinding.beforeMethod()
        fixture.setUp()
        fixture.requireExpectedHost()
    }

    @After fun tearDown() = classBinding.afterMethod("close Assist fixture" to { fixture.tearDown() })

    @Test fun syntheticAssistSnapshotContainsEditableControlsAndButtons() = fixture.assertSyntheticAssistSnapshot()

    companion object {
        private val classBinding = ReaderLikeClassBinding("assist-positive-control")
        @BeforeClass @JvmStatic fun bindReaderForClass() = classBinding.setUp()
        @AfterClass @JvmStatic fun restoreReaderAfterClass() = classBinding.tearDown()
    }
}
