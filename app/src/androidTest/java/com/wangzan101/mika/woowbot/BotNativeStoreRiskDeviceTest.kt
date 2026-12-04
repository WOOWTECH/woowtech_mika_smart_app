package com.wangzan101.mika.woowbot

import android.content.Context
import android.content.ContextWrapper
import android.os.Build
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.wangzan101.mika.BuildConfig
import com.wangzan101.mika.R
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.security.KeyStore
import java.util.UUID
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/** A clean disposable emulator only; no server, real credentials, or existing user data. */
@RunWith(AndroidJUnit4::class)
class BotNativeStoreRiskDeviceTest {
    @get:Rule val compose = createEmptyComposeRule()

    @Test fun keyIsReadyBeforeExchangeAndPartialRecoveryIsUnknown() {
        check(Build.HARDWARE.contains("ranchu") || Build.HARDWARE.contains("goldfish"))
        check(BuildConfig.DEBUG && BuildConfig.WOOWTECHBOT_ENABLED)
        val target = InstrumentationRegistry.getInstrumentation().targetContext
        check(target.packageName == "io.woowtech.agent.pocomediaqa")
        val directory = File(target.cacheDir, "synthetic-store-risk-${UUID.randomUUID()}").apply { check(mkdirs()) }
        var primary: Throwable? = null
        try {
            val isolated = object : ContextWrapper(target) { override fun getNoBackupFilesDir(): File = directory }
            val alias = "mika-woowbot-native-pairings-v1"
            fun keystore() = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
            check(!keystore().containsAlias(alias)) { "fixture requires a clean emulator keystore" }
            PairingExchangeAudit.reset()
            val store = BotNativeStore(isolated)
            var calls = 0
            val first = store.redeemAndAdd("https://fixture.example") {
                calls++
                assertNotNull(keystore().getKey(alias, null))
                BotPairingSession("synthetic-first", "{}")
            }
            assertEquals(1, calls)
            assertEquals(first, BotNativeStore(isolated).pending().single())
            val base = File(directory, "woowbot-native-connections.enc")
            val before = base.readBytes()
            // Positive control for the public read-only refresh, before injecting damage.
            assertEquals(listOf(first), store.refreshLocalAfterUnknown().getOrThrow())
            assertEquals(1, calls)
            assertArrayEquals(before, base.readBytes())
            assertEquals(0 to 0, PairingExchangeAudit.counts())
            val io = object : BotNativeStoreFileIo by BotNativeStoreSystemFileIo {
                override fun open(file: File): FileOutputStream {
                    if (file.name.endsWith(".staging")) throw IOException("synthetic staging failure")
                    if (file.name.contains(".recovery-")) return object : FileOutputStream(file) {
                        override fun write(bytes: ByteArray) { super.write(bytes, 0, 3); throw IOException("synthetic partial") }
                    }
                    return BotNativeStoreSystemFileIo.open(file)
                }
            }
            val failure = runCatching { BotNativeStore(isolated, io).redeemAndAdd("https://fixture.example") {
                calls++; BotPairingSession("synthetic-second", "{}")
            } }.exceptionOrNull()
            assertTrue(failure is BotNativeStoreOutcomeUnknown)
            assertEquals(2, calls)
            assertArrayEquals(before, base.readBytes())
            assertEquals(3L, directory.listFiles()!!.single { it.name.startsWith(base.name + ".recovery-") }.length())
            assertTrue(runCatching { store.all() }.exceptionOrNull() is BotNativeStoreRecoveryRequired)
            val partialBefore = dataFiles(directory).associateWith { it.readBytes() }
            val beforeRefresh = PairingExchangeAudit.counts()
            assertTrue(store.refreshLocalAfterUnknown().exceptionOrNull() is BotNativeStoreRecoveryRequired)
            assertEquals(2, calls) // Refresh cannot invoke the synthetic redemption again.
            assertEquals(beforeRefresh, PairingExchangeAudit.counts())
            assertEquals(0 to 0, beforeRefresh)
            assertFilesUnchanged(directory, partialBefore)

            recoveryEntryForPartialFault(target, io)
        } catch (failure: Throwable) { primary = failure; throw failure }
        finally { cleanUp(primary, { check(directory.deleteRecursively()) { "Synthetic cache cleanup failed" } }) }
    }

    /** The Activity reads the real target store; a partial copy admits recovery, never pairing.
     * UNKNOWN is the write outcome above. A subsequent read correctly reports RECOVERY_REQUIRED.
     */
    private fun recoveryEntryForPartialFault(target: Context, io: BotNativeStoreFileIo) {
        val directory = target.noBackupFilesDir
        check(dataFiles(directory).isEmpty()) { "Recovery UI fixture requires an empty target store" }
        val store = BotNativeStore(target)
        var redeemCalls = 0
        var primary: Throwable? = null
        try {
            val failure = runCatching { BotNativeStore(target, io).redeemAndAdd("https://store-fixture.invalid") {
                redeemCalls++
                BotPairingSession("synthetic-ui-recovery", "{}") // No HTTP or pairing client.
            } }.exceptionOrNull()
            assertTrue(failure is BotNativeStoreOutcomeUnknown)
            assertEquals(1, redeemCalls)
            val before = dataFiles(directory).associateWith { it.readBytes() }
            assertTrue(before.isNotEmpty())
            assertEquals(3L, before.keys.single { it.name.contains(".recovery-") }.length())
            assertTrue(runCatching { store.allForPairingEntry() }.exceptionOrNull() is BotNativeStoreRecoveryRequired)
            val context = com.wangzan101.mika.i18n.AppLanguage.wrap(target)
            fun waitText(id: Int) = compose.waitUntil(10_000) {
                compose.onAllNodesWithText(context.getString(id)).fetchSemanticsNodes().isNotEmpty()
            }
            ActivityScenario.launch<BotNativeActivity>(BotNativeActivity.recoveryIntent(context)).use {
                waitText(R.string.bot_native_recovery_review)
                assertTrue(compose.onAllNodesWithText(context.getString(R.string.bot_native_continue)).fetchSemanticsNodes().isEmpty())
                compose.onNodeWithText(context.getString(R.string.bot_native_recovery_review)).performScrollTo().performClick()
                waitText(R.string.bot_native_recovery_unavailable)
                assertTrue(compose.onAllNodesWithText(context.getString(R.string.bot_native_recovery_archive)).fetchSemanticsNodes().isEmpty())
                assertTrue(compose.onAllNodesWithText(context.getString(R.string.bot_native_recovery_done)).fetchSemanticsNodes().isEmpty())
                // Exercise the actual refresh method without inventing an UNKNOWN-only UI button.
                assertTrue(store.refreshLocalAfterUnknown().exceptionOrNull() is BotNativeStoreRecoveryRequired)
                assertEquals(1, redeemCalls)
                assertEquals(0 to 0, PairingExchangeAudit.counts())
                assertFilesUnchanged(directory, before)
            }
            assertFilesUnchanged(directory, before)
        } catch (failure: Throwable) { primary = failure; throw failure }
        finally {
            // Only this fresh QA fixture's data; retain the product's stable lock inodes.
            cleanUp(primary, {
                cleanUp(null, *dataFiles(directory).map { file ->
                    { check(file.isFile && file.delete()) { "Synthetic target-store cleanup failed" }; Unit }
                }.toTypedArray())
            })
        }
    }

    private fun dataFiles(directory: File): List<File> = checkNotNull(directory.listFiles()).filter {
        it.name.startsWith("woowbot-native-") && it.name !in setOf(
            "woowbot-native-connections.lock", "woowbot-native-publication.lock")
    }

    private fun assertFilesUnchanged(directory: File, before: Map<File, ByteArray>) {
        assertEquals(before.keys, dataFiles(directory).toSet())
        before.forEach { (file, bytes) -> assertArrayEquals(bytes, file.readBytes()) }
    }

    private fun cleanUp(primary: Throwable?, vararg actions: () -> Unit) {
        var first = primary
        for (action in actions) try { action() } catch (failure: Throwable) {
            if (first == null) first = failure else if (first !== failure) first.addSuppressed(failure)
        }
        if (primary == null) first?.let { throw it }
    }
}
