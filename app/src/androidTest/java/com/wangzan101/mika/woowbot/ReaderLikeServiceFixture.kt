package com.wangzan101.mika.woowbot

import android.accessibilityservice.AccessibilityServiceInfo
import android.app.UiAutomation
import android.content.ComponentName
import android.os.Build
import android.os.Bundle
import android.os.Parcel
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import android.provider.Settings
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityManager
import androidx.test.platform.app.InstrumentationRegistry
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*

/** Only the opted-in, disposable CI emulator may change its secure service settings. */
internal class ReaderLikeServiceFixture {
    private val inst = InstrumentationRegistry.getInstrumentation()
    private val context = inst.targetContext
    val component = ComponentName(inst.context.packageName, ReaderLikeAccessibilityService::class.java.name)
    // Never call the zero-flag getter anywhere along this fixture's call path: it reconnects
    // UiAutomation with suppression and removes the real service from Chromium's view.
    val automation: UiAutomation get() = inst.getUiAutomation(AUTOMATION_FLAGS)
    private val saved = linkedMapOf<String, String?>()
    private var serviceInfo: AccessibilityServiceInfo? = null
    private var enabled = false

    fun setUp() {
        assertEquals("requires explicit disposable-emulator opt-in", "true",
            InstrumentationRegistry.getArguments().getString("enableReaderLikeService"))
        assertTrue("real-service fixture is restricted to emulator hardware: ${Build.HARDWARE}",
            Build.HARDWARE == "ranchu" || Build.HARDWARE == "goldfish")
        serviceInfo = copyInfo(automation.serviceInfo)
        val info = copyInfo(automation.serviceInfo)
        info.flags = info.flags or AccessibilityServiceInfo.FLAG_RETRIEVE_INTERACTIVE_WINDOWS or
            AccessibilityServiceInfo.FLAG_INCLUDE_NOT_IMPORTANT_VIEWS
        automation.serviceInfo = info
        for (key in listOf(Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES, Settings.Secure.ACCESSIBILITY_ENABLED)) {
            saved[key] = Settings.Secure.getString(context.contentResolver, key)
        }
        report("before")
        val previous = saved[Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES].orEmpty()
            .split(':').filter { it.isNotEmpty() }
        val services = if (previous.any { ComponentName.unflattenFromString(it) == component }) previous
            else previous + component.flattenToString()
        writeSetting(Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES, services.joinToString(":"))
        writeSetting(Settings.Secure.ACCESSIBILITY_ENABLED, "1")
        enabled = true
        assertVisible("before-WebView")
    }

    fun assertVisible(phase: String) {
        val deadline = SystemClock.elapsedRealtime() + 15_000
        while (SystemClock.elapsedRealtime() < deadline && !isVisible()) SystemClock.sleep(100)
        val observation = report(phase)
        assertTrue("real reader-like service must be visible to the app: $observation", isVisible())
    }

    private fun isVisible(): Boolean {
        val manager = context.getSystemService(AccessibilityManager::class.java)
        val mask = AccessibilityEvent.TYPE_VIEW_SELECTED or AccessibilityEvent.TYPE_VIEW_SCROLLED or
            AccessibilityEvent.TYPE_ANNOUNCEMENT
        return manager.isEnabled && manager.getEnabledAccessibilityServiceList(AccessibilityServiceInfo.FEEDBACK_ALL_MASK).any {
            ComponentName.unflattenFromString(it.id) == component &&
                it.eventTypes and mask == mask && it.feedbackType and AccessibilityServiceInfo.FEEDBACK_SPOKEN != 0 &&
                it.capabilities and AccessibilityServiceInfo.CAPABILITY_CAN_RETRIEVE_WINDOW_CONTENT != 0
        }
    }

    private fun report(phase: String): JSONObject {
        val manager = context.getSystemService(AccessibilityManager::class.java)
        val services = JSONArray()
        manager.getEnabledAccessibilityServiceList(AccessibilityServiceInfo.FEEDBACK_ALL_MASK).forEach {
            services.put(JSONObject().put("id", it.id).put("eventTypes", it.eventTypes)
                .put("feedbackType", it.feedbackType).put("flags", it.flags).put("capabilities", it.capabilities))
        }
        val result = JSONObject().put("phase", phase).put("requiredComponent", component.flattenToString())
            .put("automationFlags", AUTOMATION_FLAGS).put("managerEnabled", manager.isEnabled)
            .put("enabledServicesVisibleToApp", services)
            .put("keyboardEnvironment", JSONObject().put("api", Build.VERSION.SDK_INT).put("hardware", Build.HARDWARE)
                .put("keyboard", context.resources.configuration.keyboard)
                .put("keyboardHidden", context.resources.configuration.keyboardHidden)
                .put("hardKeyboardHidden", context.resources.configuration.hardKeyboardHidden)
                .put("showImeWithHardKeyboard", Settings.Secure.getString(context.contentResolver,
                    "show_ime_with_hard_keyboard") ?: JSONObject.NULL)
                .put("defaultInputMethod", Settings.Secure.getString(context.contentResolver,
                    Settings.Secure.DEFAULT_INPUT_METHOD) ?: JSONObject.NULL))
        inst.sendStatus(2, Bundle().apply { putString("real_service_configuration", result.toString()) })
        return result
    }

    fun tearDown() {
        val failures = mutableListOf<Throwable>()
        fun attempt(step: String, action: () -> Unit) {
            try { action() } catch (failure: Throwable) {
                failures += AssertionError("reader-like cleanup failed: $step").apply { initCause(failure) }
            }
        }
        attempt("service visibility before restore") {
            if (enabled) assertVisible("after-test-before-restore")
        }
        // Each write and verification is independent: one failed shell operation or
        // readback must not prevent restoring the other key or UiAutomation serviceInfo.
        for ((key, value) in saved) {
            attempt("restore $key") { writeSetting(key, value) }
        }
        for ((key, value) in saved) {
            attempt("verify $key") {
                assertEquals("secure setting not restored: $key", value,
                    Settings.Secure.getString(context.contentResolver, key))
            }
        }
        attempt("test service unbound") {
            if (enabled && saved[Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES].orEmpty()
                    .split(':').none { ComponentName.unflattenFromString(it) == component }) {
                val deadline = SystemClock.elapsedRealtime() + 10_000
                while (isVisible() && SystemClock.elapsedRealtime() < deadline) SystemClock.sleep(100)
                assertFalse("test service still bound after restore", isVisible())
            }
        }
        attempt("report restored state") {
            if (saved.isNotEmpty()) report("restored")
        }
        attempt("restore UiAutomation serviceInfo") {
            serviceInfo?.let { automation.serviceInfo = it }
        }
        if (failures.isNotEmpty()) {
            throw AssertionError("reader-like cleanup failed in ${failures.size} step(s)").apply {
                failures.forEach { addSuppressed(it) }
            }
        }
    }

    private fun shellScript(command: String): String {
        // UiAutomationConnection passes the command to Runtime.exec(String), without a
        // shell parser. Start a fixed executable and send the quoted script via stdin;
        // quoting the arguments of executeShellCommand itself writes literal quote bytes.
        val pipes = automation.executeShellCommandRw("/system/bin/sh")
        val marker = "READER_LIKE_EXIT="
        try {
            ParcelFileDescriptor.AutoCloseOutputStream(pipes[1]).bufferedWriter().use {
                it.write("$command 2>&1\nreader_status=${'$'}?\nprintf '\\n$marker%s\\n' \"${'$'}reader_status\"\nexit \"${'$'}reader_status\"\n")
            }
            val output = ParcelFileDescriptor.AutoCloseInputStream(pipes[0]).bufferedReader().use { it.readText() }
            val status = output.trimEnd().lineSequence().lastOrNull()?.takeIf { it.startsWith(marker) }
                ?.removePrefix(marker)?.toIntOrNull()
            assertEquals("settings shell command failed (missing/nonzero exit marker): $output", 0, status)
            return output.substringBeforeLast(marker).trimEnd()
        } finally {
            pipes.forEach { runCatching { it.close() } }
        }
    }

    private fun writeSetting(key: String, value: String?) {
        fun quote(s: String) = "'" + s.replace("'", "'\"'\"'") + "'"
        val command = if (value == null) "settings --user current delete secure ${quote(key)}"
            else "settings --user current put secure ${quote(key)} ${quote(value)}"
        val output = shellScript(command)
        val deadline = SystemClock.elapsedRealtime() + 5_000
        var actual = Settings.Secure.getString(context.contentResolver, key)
        while (actual != value && SystemClock.elapsedRealtime() < deadline) {
            SystemClock.sleep(100)
            actual = Settings.Secure.getString(context.contentResolver, key)
        }
        assertEquals("secure setting write failed: $key; shell output=$output", value, actual)
    }

    private fun copyInfo(info: AccessibilityServiceInfo): AccessibilityServiceInfo {
        val parcel = Parcel.obtain()
        return try {
            info.writeToParcel(parcel, 0)
            parcel.setDataPosition(0)
            AccessibilityServiceInfo.CREATOR.createFromParcel(parcel)
        } finally { parcel.recycle() }
    }

    companion object { const val AUTOMATION_FLAGS = UiAutomation.FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES }
}
