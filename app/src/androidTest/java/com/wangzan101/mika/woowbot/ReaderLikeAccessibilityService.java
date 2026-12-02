package com.wangzan101.mika.woowbot;

import android.accessibilityservice.AccessibilityService;
import android.view.accessibility.AccessibilityEvent;

/** OS-bound test service, not TalkBack. Never records content or performs actions. */
public final class ReaderLikeAccessibilityService extends AccessibilityService {
    @Override public void onAccessibilityEvent(AccessibilityEvent event) { }
    @Override public void onInterrupt() { }
}
