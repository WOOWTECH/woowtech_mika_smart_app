package com.wangzan101.mika.woowbot

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.os.Build
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextInput
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.runner.lifecycle.ActivityLifecycleCallback
import androidx.test.runner.lifecycle.ActivityLifecycleMonitorRegistry
import androidx.test.runner.lifecycle.Stage
import com.wangzan101.mika.BuildConfig
import com.wangzan101.mika.R
import com.wangzan101.mika.i18n.AppLanguage
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/** Website setup cancellation on disposable debug emulators only. No pairing, website navigation or camera use. */
@RunWith(AndroidJUnit4::class)
class NativeServiceCancelDeviceTest {
    @get:Rule val compose = createEmptyComposeRule()
    private val instrumentation = InstrumentationRegistry.getInstrumentation()

    private fun qaContext(): Context {
        check(BuildConfig.WOOWTECHBOT_ENABLED && BuildConfig.DEBUG)
        check(Build.HARDWARE.contains("ranchu") || Build.HARDWARE.contains("goldfish"))
        check(instrumentation.targetContext.packageName in setOf("io.woowtech.agent", "io.woowtech.agent.pocomediaqa"))
        return AppLanguage.wrap(instrumentation.targetContext)
    }

    private fun waitText(context: Context, id: Int) {
        compose.waitUntil(10_000) {
            compose.onAllNodesWithText(context.getString(id)).fetchSemanticsNodes().isNotEmpty()
        }
        compose.onNodeWithText(context.getString(id)).assertIsDisplayed()
    }

    private fun cancelSetup(context: Context) {
        compose.onNodeWithText(context.getString(R.string.bot_services_cancel)).performClick()
        compose.waitUntil(10_000) {
            compose.onAllNodesWithText(context.getString(R.string.bot_web_setup_title)).fetchSemanticsNodes().isEmpty()
        }
    }

    /** Launch the real product form; cancelling must not open a website or change either store. */
    private fun websiteSetup(context: Context, cancel: () -> Unit) {
        var isolationSupported = false
        instrumentation.runOnMainSync { isolationSupported = BotServices.supportsIsolation() }
        check(isolationSupported)
        val store = BotNativeStore(context)
        val before = store.allForPairingEntry()
        val retiredBefore = store.retired()
        val registry = BotServices.registry(context)
        // Earlier WebView cases can leave loaded profiles pending deletion until
        // the next process start. Settle the same maintenance the real screen
        // performs before taking our baseline; never acknowledge those profiles
        // just to make this cancellation fixture empty.
        instrumentation.runOnMainSync { BotServices.cleanRetired(registry) }
        val servicesBefore = registry.state.value
        val monitor = instrumentation.addMonitor(BotServiceActivity::class.java.name, null, false)
        PairingExchangeAudit.reset()
        var primary: Throwable? = null
        try {
            ActivityScenario.launch<BotServicesActivity>(BotServicesActivity.intent(context)
                .putExtra(BotServicesActivity.EXTRA_ADD, true)).use {
                waitText(context, R.string.bot_web_setup_title)
                cancel()
                compose.waitForIdle()
                assertTrue(compose.onAllNodesWithText(context.getString(R.string.bot_web_setup_title)).fetchSemanticsNodes().isEmpty())
                assertTrue(compose.onAllNodesWithText(context.getString(R.string.bot_services_pair_confirm)).fetchSemanticsNodes().isEmpty())
                assertEquals(0, monitor.hits)
                assertEquals(0 to 0, PairingExchangeAudit.counts())
                assertEquals(before, store.allForPairingEntry())
                assertEquals(retiredBefore, store.retired())
                assertEquals(servicesBefore, registry.state.value)
            }
        } catch (failure: Throwable) { primary = failure; throw failure }
        finally { cleanUp(primary, { instrumentation.removeMonitor(monitor) }) }
    }

    @Test fun websiteSetupCancellationPreservesSavedConnectionsAndServices() {
        val context = qaContext()
        val store = BotNativeStore(context)
        val saved = store.add("https://saved-website-fixture.invalid", BotPairingSession("fixture-token", "{}"))
        var primary: Throwable? = null
        try {
            websiteSetup(context) {
                compose.onNodeWithContentDescription(context.getString(R.string.bot_services_name))
                    .performScrollTo().performTextInput("Unsaved synthetic website")
                cancelSetup(context)
            }
            assertTrue(store.all().contains(saved))
        } catch (failure: Throwable) { primary = failure; throw failure }
        finally { cleanUp(primary, { store.retire(saved.id) }, { store.forgetRetired(saved.id) }) }
    }

    @Test fun websiteAddressConfirmationCanBeCancelledWithoutOpeningOrSaving() {
        val context = qaContext()
        websiteSetup(context) {
            compose.onNodeWithContentDescription(context.getString(R.string.bot_services_address))
                .performScrollTo().performTextInput("https://website-cancel-fixture.invalid")
            compose.onNodeWithText(context.getString(R.string.bot_web_email_open)).performScrollTo().performClick()
            waitText(context, R.string.bot_services_pair_confirm)
            compose.onNodeWithText(context.getString(R.string.bot_services_cancel)).performClick()
            waitText(context, R.string.bot_web_setup_title)
            cancelSetup(context)
        }
    }

    @Test fun websitePairingLinkConfirmationCanBeCancelledWithoutOpeningOrSaving() {
        val context = qaContext()
        websiteSetup(context) {
            val secret = "7KQ2M9XDH4TP" // Synthetic; the confirmation is never accepted.
            compose.onNodeWithContentDescription(context.getString(R.string.bot_web_pair_link)).performScrollTo()
                .performTextInput("https://website-cancel-fixture.invalid/pair#code=$secret")
            compose.onNodeWithText(context.getString(R.string.bot_web_pair_continue)).performScrollTo().performClick()
            waitText(context, R.string.bot_services_pair_confirm)
            assertTrue(compose.onAllNodesWithText(secret, substring = true, useUnmergedTree = true).fetchSemanticsNodes().isEmpty())
            compose.onNodeWithText(context.getString(R.string.bot_services_cancel)).performClick()
            waitText(context, R.string.bot_web_setup_title)
            cancelSetup(context)
        }
    }

    /** Keep the retired bare entry rejected; recoveryIntent is not a way to restore its pairing UI. */
    @Test fun bareNativeEntryIsRejectedWithoutChangingStores() {
        val context = qaContext()
        val store = BotNativeStore(context)
        val before = store.allForPairingEntry()
        val retiredBefore = store.retired()
        val registry = BotServices.registry(context)
        val servicesBefore = registry.state.value
        val bare = Intent(context, BotNativeActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        assertFalse(BotNativeActivity.recoveryEntryAllowed(bare))
        val created = CountDownLatch(1)
        val destroyed = CountDownLatch(1)
        val launched = AtomicReference<Activity?>()
        val resumed = AtomicInteger()
        val monitor = ActivityLifecycleMonitorRegistry.getInstance()
        val callback = ActivityLifecycleCallback { activity, stage ->
            if (activity is BotNativeActivity) {
                if (stage == Stage.CREATED) { launched.set(activity); created.countDown() }
                if (stage == Stage.RESUMED) resumed.incrementAndGet()
                if (stage == Stage.DESTROYED && launched.get() === activity) destroyed.countDown()
            }
        }
        instrumentation.runOnMainSync { monitor.addLifecycleCallback(callback) }
        PairingExchangeAudit.reset()
        var primary: Throwable? = null
        try {
            context.startActivity(bare)
            assertTrue("bare native Activity did not launch", created.await(10, TimeUnit.SECONDS))
            assertTrue("bare native Activity was not rejected", destroyed.await(10, TimeUnit.SECONDS))
            assertEquals(0, resumed.get())
            assertEquals(before, store.allForPairingEntry())
            assertEquals(retiredBefore, store.retired())
            assertEquals(servicesBefore, registry.state.value)
            assertEquals(0 to 0, PairingExchangeAudit.counts())
        } catch (failure: Throwable) { primary = failure; throw failure }
        finally {
            cleanUp(primary,
                { instrumentation.runOnMainSync { monitor.removeLifecycleCallback(callback) } },
                { instrumentation.runOnMainSync { launched.get()?.let { if (!it.isDestroyed) it.finish() } } })
        }
    }

    private fun cleanUp(primary: Throwable?, vararg actions: () -> Unit) {
        var first = primary
        for (action in actions) try { action() } catch (failure: Throwable) {
            if (first == null) first = failure else if (first !== failure) first.addSuppressed(failure)
        }
        if (primary == null) first?.let { throw it }
    }
}
