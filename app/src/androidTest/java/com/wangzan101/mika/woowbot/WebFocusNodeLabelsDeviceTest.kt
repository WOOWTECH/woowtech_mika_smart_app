package com.wangzan101.mika.woowbot

import android.os.Build
import android.view.accessibility.AccessibilityNodeInfo
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class WebFocusNodeLabelsDeviceTest {
    @Test fun supplementalLabelUsesPlatformOrCompatField() {
        val node = AccessibilityNodeInfo()
        if (Build.VERSION.SDK_INT >= 36) node.supplementalDescription = "訊息輸入"
        else node.extras.putCharSequence(WebFocusNodeLabels.SUPPLEMENTAL_KEY, "訊息輸入")
        assertTrue(WebFocusNodeLabels.ownLabel(node, "訊息輸入"))
        assertFalse(WebFocusNodeLabels.ownLabel(node, "富文字輸入"))
    }

    @Test fun textDescriptionAndHintRemainExact() {
        val node = AccessibilityNodeInfo()
        node.text = "text"; node.contentDescription = "description"; node.hintText = "hint"
        for (label in listOf("text", "description", "hint")) assertTrue(WebFocusNodeLabels.ownLabel(node, label))
        for (label in listOf("tex", " text", "HINT")) assertFalse(WebFocusNodeLabels.ownLabel(node, label))
    }

    @Test fun unrelatedExtrasAndAbsentLabelsDoNotMatch() {
        val node = AccessibilityNodeInfo()
        node.extras.putCharSequence("unrelated", "訊息輸入")
        assertFalse(WebFocusNodeLabels.ownLabel(node, "訊息輸入"))
        assertNull(WebFocusNodeLabels.supplemental(node))
    }
}
