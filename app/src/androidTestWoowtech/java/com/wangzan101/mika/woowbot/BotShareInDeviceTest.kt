package com.wangzan101.mika.woowbot

import android.app.Activity
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.SystemClock
import android.provider.MediaStore
import android.provider.OpenableColumns
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.performClick
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.runner.lifecycle.ActivityLifecycleCallback
import androidx.test.runner.lifecycle.ActivityLifecycleMonitorRegistry
import androidx.test.runner.lifecycle.Stage
import com.wangzan101.mika.BuildConfig
import com.wangzan101.mika.R
import com.wangzan101.mika.i18n.AppLanguage
import com.wangzan101.mika.ui.MainActivity
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference

/**
 * Owner 2026-12-25: "share" from another app goes to BotShareInActivity, which copies files at once and lets the user pick
 * this device's Mika or a saved woowtechbot service. This drives the real activity on a disposable emulator with synthetic
 * content only: text into the composer hand-off, two MediaStore files copied into the app cache, and the refusals (file://,
 * installers, over-long text cut, shares from this app itself). The website target is listed but never opened here.
 *
 * Another app is simulated with EXTRA_REFERRER (Activity.getReferrer reads it first); without it the launch comes from this
 * package and must be refused, which [ownSharesAndOtherActionsAreNotTakenIn] checks.
 *
 * Play port 2026-12-27 (from the direct line's 4f6198e1b). It lives in androidTestWoowtech: only the woowtech Play edition
 * declares the share entry (src/woowtech/AndroidManifest.xml); apporoplay has none, so this class is not built for it. The
 * Play edition takes no audio (owner 2026-12-27, Data safety): [audioIsNotOfferedAndAudioThatArrivesIsRefused] checks the
 * manifest offers no audio type for a single share and that an audio file arriving through a mixed share's wildcard is counted
 * as refused and never copied. Runs in .github/workflows/play-service-error-share-device.yml (play-native-pairing-device.py
 * --suite share-error).
 */
@RunWith(AndroidJUnit4::class)
class BotShareInDeviceTest {
    @get:Rule val compose = createEmptyComposeRule()
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context: Context = instrumentation.targetContext
    private val strings: Context by lazy { AppLanguage.wrap(context) }
    private val mediaUris = mutableListOf<Uri>()
    private val privateFiles = mutableListOf<File>()
    private var service: BotService? = null
    private var draftSnapshot: Map<String, *>? = null
    private val handoffs = CopyOnWriteArrayList<BotShareInMikaHandoff>()
    private var watcher: Job? = null

    @Before fun setUp() {
        check(BuildConfig.WOOWTECHBOT_ENABLED && BuildConfig.DEBUG)
        check(BuildConfig.PLAY_EDITION) { "this is the Play edition's copy of the test" }
        // Disposable emulators only: this test writes synthetic files to Downloads and opens the chat.
        check(Build.HARDWARE.contains("ranchu") || Build.HARDWARE.contains("goldfish")) { "emulator only: ${Build.HARDWARE}" }
        // The woowtech Play edition's debug build (-PdevInstall adds .dev); never the direct edition or a person's install.
        check(context.packageName in setOf("io.woowtech.assistant", "io.woowtech.assistant.dev")) { context.packageName }
        finishAll()
        BotShareInbox.resetForTest()
        draftSnapshot = drafts().all.toMap()
        // Every hand-off to this device's Mika, even one the chat takes at once.
        watcher = CoroutineScope(Dispatchers.Unconfined).launch {
            BotShareInbox.forMika.collect { handoff -> if (handoff != null) handoffs += handoff }
        }
    }

    @After fun tearDown() {
        var first: Throwable? = null
        fun step(action: () -> Unit) {
            try { action() } catch (t: Throwable) {
                val earlier = first
                if (earlier == null) first = t else earlier.addSuppressed(t)
            }
        }
        step { watcher?.cancel() }
        step { finishAll() }
        step { BotShareInbox.resetForTest() }
        step { draftSnapshot?.let { restoreDrafts(it) } }
        step { service?.let { BotServices.registry(context).remove(it.id) } }
        step { BotResumeEntry.returned(context) }
        for (uri in mediaUris) step { context.contentResolver.delete(uri, null, null) }
        for (file in privateFiles) step { file.delete() }
        first?.let { throw it }
    }

    // ---- 1. Text to this device's Mika ----

    @Test fun sharedTextShowsBothTargetsAndGoesIntoTheComposerHandOff() {
        service = BotServices.registry(context).add("Synthetic share target", "https://share-in-fixture.invalid")
        val before = sessions()
        val subject = "Synthetic subject ${SystemClock.uptimeMillis()}"
        val body = "Synthetic shared text for the share-in device test."
        launchShare(Intent(Intent.ACTION_SEND).setType("text/plain")
            .putExtra(Intent.EXTRA_SUBJECT, subject).putExtra(Intent.EXTRA_TEXT, body))

        awaitStatus(strings.getString(R.string.bot_share_in_has_text))
        // The picker: this device's assistant first, then the saved service (listed, not opened here).
        mikaRow().assertIsDisplayed().assertIsEnabled()
        compose.onNode(hasText("Synthetic share target") and hasClickAction()).assertIsDisplayed()
        assertNoNewSession(before, "Text alone is never copied into the share store")
        assertTrue("Nothing may be handed over before the pick", handoffs.isEmpty())

        mikaRow().performClick()
        awaitResumed("the chat") { it is MainActivity }
        val handoff = awaitHandoff()
        assertEquals("$subject\n$body", handoff.text)
        assertTrue(handoff.files.isEmpty())
        awaitComposerOrWaiting(handoff, body)
        assertNoNewSession(before)
    }

    // ---- 2. Two files from another app's content:// URIs ----

    @Test fun twoSharedFilesAreCopiedIntoTheAppCacheAndDroppedWhenClosedWithoutATarget() {
        val stamp = SystemClock.uptimeMillis()
        val first = "share-in-a-$stamp.txt".let { it to "Synthetic file A $stamp\n".toByteArray() }
        val second = "share-in-b-$stamp.txt".let { it to "Synthetic file B $stamp, a little longer\n".toByteArray() }
        val uriA = mediaFile(first.first, "text/plain", first.second)
        val uriB = mediaFile(second.first, "text/plain", second.second)
        val names = listOf(displayName(uriA), displayName(uriB))
        val before = sessions()
        launchShare(Intent(Intent.ACTION_SEND_MULTIPLE).setType("text/plain")
            .putParcelableArrayListExtra(Intent.EXTRA_STREAM, arrayListOf(uriA, uriB)))

        awaitStatus(strings.resources.getQuantityString(R.plurals.bot_share_in_files, 2, 2))
        mikaRow().assertIsEnabled()
        assertNoText(strings.resources.getQuantityString(R.plurals.bot_share_in_refused, 1, 1))
        val added = sessions() - before
        assertEquals("exactly one new share session: $added", 1, added.size)
        val dir = File(BotShareInProvider.root(context), added.single())
        assertTrue(dir.canonicalPath.startsWith(context.cacheDir.canonicalPath + File.separator))
        val copies = (0..1).map { index ->
            val files = File(dir, index.toString()).listFiles().orEmpty().filter { it.isFile }
            assertEquals("one copy in slot $index: ${files.map { it.name }}", 1, files.size)
            files.single()
        }
        assertEquals(names, copies.map { it.name })
        assertArrayEquals(first.second, copies[0].readBytes())
        assertArrayEquals(second.second, copies[1].readBytes())
        assertFalse("No target was picked yet", dir.listFiles().orEmpty().any { it.name.startsWith(".target-") })
        assertTrue(handoffs.isEmpty())

        // Closing the picker without a target removes the copies.
        val share = awaitResumed("the share picker") { it is BotShareInActivity } as BotShareInActivity
        instrumentation.runOnMainSync { share.onBackPressedDispatcher.onBackPressed() }
        awaitGone(dir)
        assertTrue(handoffs.isEmpty())
    }

    // ---- 3. Refusals ----

    @Test fun fileUrisAndInstallersAreRefusedAndNeverReachTheStore() {
        val before = sessions()
        val privateFile = File(context.cacheDir, "share-in-private-${SystemClock.uptimeMillis()}.txt").apply {
            writeText("Synthetic private file that must not be copied")
        }
        privateFiles += privateFile
        // file:// (another app's path or ours): refused before anything is read.
        launchShare(Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_STREAM, Uri.fromFile(privateFile)))
        expectNothingUsable(refused = 1)
        assertNoNewSession(before)
        closePicker()

        // An installer, by name and type, from a content:// provider that is otherwise accepted.
        val apk = mediaFile("share-in-installer-${SystemClock.uptimeMillis()}.apk", "application/vnd.android.package-archive",
            "Synthetic bytes, not a real package".toByteArray())
        launchShare(Intent(Intent.ACTION_SEND).setType("application/vnd.android.package-archive").putExtra(Intent.EXTRA_STREAM, apk))
        expectNothingUsable(refused = 1)
        assertNoNewSession(before)
        closePicker()

        // Mixed: the text file is copied, the installer and the file:// entry are counted as refused.
        val stamp = SystemClock.uptimeMillis()
        val okBytes = "Synthetic accepted file $stamp\n".toByteArray()
        val ok = mediaFile("share-in-ok-$stamp.txt", "text/plain", okBytes)
        launchShare(Intent(Intent.ACTION_SEND_MULTIPLE).setType("*/*")
            .putParcelableArrayListExtra(Intent.EXTRA_STREAM, arrayListOf(Uri.fromFile(privateFile), apk, ok)))
        awaitStatus(strings.resources.getQuantityString(R.plurals.bot_share_in_files, 1, 1))
        awaitText(strings.resources.getQuantityString(R.plurals.bot_share_in_refused, 2, 2))
        val added = sessions() - before
        assertEquals(1, added.size)
        val stored = File(BotShareInProvider.root(context), added.single()).walkTopDown().filter { it.isFile && !it.name.startsWith(".") }.toList()
        assertEquals("only the accepted file is stored: ${stored.map { it.name }}", 1, stored.size)
        assertArrayEquals(okBytes, stored.single().readBytes())
        assertTrue(handoffs.isEmpty())
        closePicker()
        awaitGone(File(BotShareInProvider.root(context), added.single()))
    }

    /** Text over the limit is not refused outright: it is cut at the limit, the picker says so, and only the cut text goes on. */
    @Test fun textOverTheLimitIsCutWithANoticeAndNeverStored() {
        val before = sessions()
        val limit = BotShareInPolicy.MAX_TEXT_CHARS
        val body = buildString { append("share-in-cut-"); while (length < limit + 500) append("synthetic text ") }
        launchShare(Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, body))
        awaitStatus(strings.getString(R.string.bot_share_in_has_text))
        awaitText(strings.getString(R.string.bot_share_in_text_cut, limit))
        assertNoNewSession(before)

        mikaRow().performClick()
        awaitResumed("the chat") { it is MainActivity }
        val handoff = awaitHandoff()
        assertEquals(limit, handoff.text.length)
        assertEquals(body.trim().substring(0, limit), handoff.text)
        assertNoNewSession(before)
    }

    /** A share that started in this app (the referrer is this package) and any other action finish without a picker. */
    @Test fun ownSharesAndOtherActionsAreNotTakenIn() {
        val before = sessions()
        val own = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, "Synthetic own share")
        expectRejectedAtLaunch(own.setClass(context, BotShareInActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        val view = Intent(Intent.ACTION_VIEW).putExtra(Intent.EXTRA_TEXT, "Synthetic view")
            .putExtra(Intent.EXTRA_REFERRER, Uri.parse("android-app://$OTHER_APP"))
        expectRejectedAtLaunch(view.setClass(context, BotShareInActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        assertNoNewSession(before)
        assertTrue(handoffs.isEmpty())
        assertNull(BotShareInbox.forMika.value)
    }

    // ---- 4. Play edition: no audio ----

    @Test fun audioIsNotOfferedAndAudioThatArrivesIsRefused() {
        // The manifest: a single share of audio does not list this app; text still does. SEND_MULTIPLE keeps a */* entry for
        // mixed selections, and */* matches any type (an audio-only multiple share too), so the per-file check below is what
        // keeps audio out there; it is deliberately not asserted here either way.
        assertTrue("a single text share lists the share entry", offersShareEntry(Intent.ACTION_SEND, "text/plain"))
        assertFalse("a single audio share must not list the share entry", offersShareEntry(Intent.ACTION_SEND, "audio/mpeg"))
        assertTrue("a mixed selection (*/*) still lists the share entry", offersShareEntry(Intent.ACTION_SEND_MULTIPLE, "*/*"))

        val before = sessions()
        val stamp = SystemClock.uptimeMillis()
        val audio = mediaFile("share-in-audio-$stamp.mp3", "audio/mpeg", "Synthetic bytes, not real audio".toByteArray())
        // Sent to the activity directly (as a mixed share's wildcard would let it through): refused, nothing stored.
        launchShare(Intent(Intent.ACTION_SEND).setType("audio/mpeg").putExtra(Intent.EXTRA_STREAM, audio))
        expectNothingUsable(refused = 1)
        assertNoNewSession(before)
        closePicker()

        // Mixed: the text file is copied; the audio file is counted as refused and never copied.
        val okBytes = "Synthetic accepted file beside audio $stamp\n".toByteArray()
        val ok = mediaFile("share-in-beside-audio-$stamp.txt", "text/plain", okBytes)
        launchShare(Intent(Intent.ACTION_SEND_MULTIPLE).setType("*/*")
            .putParcelableArrayListExtra(Intent.EXTRA_STREAM, arrayListOf(audio, ok)))
        awaitStatus(strings.resources.getQuantityString(R.plurals.bot_share_in_files, 1, 1))
        awaitText(strings.resources.getQuantityString(R.plurals.bot_share_in_refused, 1, 1))
        val added = sessions() - before
        assertEquals(1, added.size)
        val stored = File(BotShareInProvider.root(context), added.single()).walkTopDown().filter { it.isFile && !it.name.startsWith(".") }.toList()
        assertEquals("only the text file is stored: ${stored.map { it.name }}", 1, stored.size)
        assertArrayEquals(okBytes, stored.single().readBytes())
        assertFalse(stored.single().name.endsWith(".mp3"))
        assertTrue(handoffs.isEmpty())
        closePicker()
        awaitGone(File(BotShareInProvider.root(context), added.single()))
    }

    // ---- helpers ----

    /** Whether the system would list this app's share entry for [action] with [type] (the installed manifest, not the source). */
    private fun offersShareEntry(action: String, type: String): Boolean =
        context.packageManager.queryIntentActivities(Intent(action).setType(type).setPackage(context.packageName),
            PackageManager.MATCH_DEFAULT_ONLY).any { it.activityInfo.name == BotShareInActivity::class.java.name }

    private fun launchShare(intent: Intent) {
        context.startActivity(intent.setClass(context, BotShareInActivity::class.java)
            .putExtra(Intent.EXTRA_REFERRER, Uri.parse("android-app://$OTHER_APP"))
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        awaitResumed("the share picker") { it is BotShareInActivity }
    }

    private fun expectRejectedAtLaunch(intent: Intent) {
        val created = CountDownLatch(1)
        val destroyed = CountDownLatch(1)
        val launched = AtomicReference<Activity?>()
        val resumed = AtomicInteger()
        val monitor = ActivityLifecycleMonitorRegistry.getInstance()
        val callback = ActivityLifecycleCallback { activity, stage ->
            if (activity is BotShareInActivity) {
                if (stage == Stage.CREATED) { launched.set(activity); created.countDown() }
                if (stage == Stage.RESUMED) resumed.incrementAndGet()
                if (stage == Stage.DESTROYED && launched.get() === activity) destroyed.countDown()
            }
        }
        instrumentation.runOnMainSync { monitor.addLifecycleCallback(callback) }
        try {
            context.startActivity(intent)
            assertTrue("share entry did not launch", created.await(10, TimeUnit.SECONDS))
            assertTrue("share entry was not closed", destroyed.await(10, TimeUnit.SECONDS))
            assertEquals("the picker must not be shown", 0, resumed.get())
        } finally {
            instrumentation.runOnMainSync { monitor.removeLifecycleCallback(callback) }
        }
    }

    private fun expectNothingUsable(refused: Int) {
        awaitStatus(strings.getString(R.string.bot_share_in_nothing))
        awaitText(strings.resources.getQuantityString(R.plurals.bot_share_in_refused, refused, refused))
        mikaRow().assertIsNotEnabled()
        assertTrue(handoffs.isEmpty())
    }

    private fun closePicker() {
        val share = awaitResumed("the share picker") { it is BotShareInActivity } as BotShareInActivity
        instrumentation.runOnMainSync { share.onBackPressedDispatcher.onBackPressed() }
        await("the share picker to close") { share.isDestroyed }
    }

    private fun mikaRow() = compose.onNode(hasText(strings.getString(R.string.app_name)) and hasClickAction())

    /** The status line (testTag share_in_status) of the picker. */
    private fun status(): String? = runCatching {
        compose.onAllNodesWithTag("share_in_status", useUnmergedTree = true).fetchSemanticsNodes()
            .firstOrNull()?.config?.getOrNull(SemanticsProperties.Text)?.joinToString("") { it.text }
    }.getOrNull()

    private fun awaitStatus(expected: String) {
        val end = SystemClock.elapsedRealtime() + 20_000
        while (SystemClock.elapsedRealtime() < end) {
            if (status() == expected) return
            if (status() == strings.getString(R.string.bot_share_in_failed)) fail("share picker failed to read the share")
            SystemClock.sleep(100)
        }
        fail("status was \"${status()}\", expected \"$expected\"")
    }

    private fun textNodes(text: String, substring: Boolean = false) = runCatching {
        compose.onAllNodes(hasText(text, substring = substring), useUnmergedTree = true).fetchSemanticsNodes()
    }.getOrDefault(emptyList())

    private fun awaitText(text: String) = await("\"$text\"") { textNodes(text).isNotEmpty() }

    private fun assertNoText(text: String) = assertTrue("unexpected \"$text\"", textNodes(text).isEmpty())

    private fun awaitHandoff(): BotShareInMikaHandoff {
        await("the hand-off to this device's Mika") { handoffs.isNotEmpty() }
        assertEquals("one hand-off per pick", 1, handoffs.size)
        return handoffs.single()
    }

    /**
     * The chat takes the hand-off into the composer, or keeps it waiting in the inbox (first-run setup or a running task).
     * The composer saves its draft in chat_draft as it changes (ChatDraftState), and the base page has no semantics while a
     * setup sheet is on top, so the draft is what is checked. Taken from the inbox but in no draft would be a lost share.
     */
    private fun awaitComposerOrWaiting(handoff: BotShareInMikaHandoff, needle: String) {
        fun inDraft() = drafts().all.values.any { it is String && it.contains(needle) }
        val end = SystemClock.elapsedRealtime() + 15_000
        var takenAt = 0L
        while (SystemClock.elapsedRealtime() < end) {
            runCatching { compose.waitForIdle() }
            if (inDraft()) return
            if (BotShareInbox.forMika.value?.id != handoff.id) {
                val now = SystemClock.elapsedRealtime()
                if (takenAt == 0L) takenAt = now
                else if (now - takenAt > 3_000) fail("the chat took the hand-off but the shared text is in no chat draft")
            }
            SystemClock.sleep(100)
        }
        if (inDraft()) return
        if (takenAt != 0L) {
            SystemClock.sleep(3_000)
            assertTrue("the chat took the hand-off but the shared text is in no chat draft", inDraft())
        } else {
            assertEquals("a hand-off the chat does not take yet keeps waiting", handoff.id, BotShareInbox.forMika.value?.id)
        }
    }

    private fun resumed(): List<Activity> {
        var found: List<Activity> = emptyList()
        instrumentation.runOnMainSync {
            found = ActivityLifecycleMonitorRegistry.getInstance().getActivitiesInStage(Stage.RESUMED).toList()
        }
        return found
    }

    private fun awaitResumed(what: String, test: (Activity) -> Boolean): Activity? {
        var match: Activity? = null
        await(what) { match = resumed().firstOrNull(test); match != null }
        return match
    }

    private fun await(what: String, timeoutMs: Long = 30_000, test: () -> Boolean) {
        val end = SystemClock.elapsedRealtime() + timeoutMs
        while (SystemClock.elapsedRealtime() < end) {
            // The compose clock only moves while the test synchronises (sheet animations, the chat taking the hand-off).
            runCatching { compose.waitForIdle() }
            if (test()) return
            SystemClock.sleep(100)
        }
        fail("Timed out waiting for $what; in front: ${resumed()}")
    }

    private fun awaitGone(dir: File) = await("the share copies to be removed: ${dir.name}") { !dir.exists() }

    /** Older sessions may be swept meanwhile (BotShareInStore.sweep); only a new one would mean something was stored. */
    private fun assertNoNewSession(before: Set<String>, message: String = "nothing may be stored") =
        assertEquals(message, emptySet<String>(), sessions() - before)

    private fun sessions(): Set<String> =
        BotShareInProvider.root(context).listFiles().orEmpty().filter { it.isDirectory }.map { it.name }.toSet()

    private fun finishAll() {
        instrumentation.runOnMainSync {
            val registry = ActivityLifecycleMonitorRegistry.getInstance()
            for (stage in listOf(Stage.PRE_ON_CREATE, Stage.CREATED, Stage.STARTED, Stage.RESUMED, Stage.PAUSED, Stage.STOPPED, Stage.RESTARTED))
                registry.getActivitiesInStage(stage).forEach { if (!it.isFinishing) it.finish() }
        }
        await("every activity to close", 15_000) {
            var alive = 0
            instrumentation.runOnMainSync {
                val registry = ActivityLifecycleMonitorRegistry.getInstance()
                alive = listOf(Stage.PRE_ON_CREATE, Stage.CREATED, Stage.STARTED, Stage.RESUMED, Stage.PAUSED, Stage.STOPPED, Stage.RESTARTED)
                    .sumOf { registry.getActivitiesInStage(it).size }
            }
            alive == 0
        }
    }

    /** A synthetic file in Downloads, owned by the app: a content:// URI of another package (the media provider). */
    private fun mediaFile(name: String, mime: String, bytes: ByteArray): Uri {
        val resolver = context.contentResolver
        val values = ContentValues().apply {
            put(MediaStore.Downloads.DISPLAY_NAME, name)
            put(MediaStore.Downloads.MIME_TYPE, mime)
            put(MediaStore.Downloads.RELATIVE_PATH, "${Environment.DIRECTORY_DOWNLOADS}/WoowShareInDeviceTest/")
            put(MediaStore.Downloads.IS_PENDING, 1)
        }
        val uri = checkNotNull(resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)) { "MediaStore insert failed" }
        mediaUris += uri
        checkNotNull(resolver.openOutputStream(uri)).use { it.write(bytes) }
        resolver.update(uri, ContentValues().apply { put(MediaStore.Downloads.IS_PENDING, 0) }, null, null)
        return uri
    }

    private fun displayName(uri: Uri): String =
        checkNotNull(context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)).use {
            check(it.moveToFirst()); it.getString(0)
        }

    private fun drafts(): SharedPreferences = context.getSharedPreferences("chat_draft", Context.MODE_PRIVATE)

    /** The chat saves its draft as it changes: put the composer back as it was before this test. */
    private fun restoreDrafts(snapshot: Map<String, *>) {
        val edit = drafts().edit().clear()
        for ((key, value) in snapshot) when (value) {
            is String -> edit.putString(key, value)
            is Boolean -> edit.putBoolean(key, value)
            is Long -> edit.putLong(key, value)
            is Int -> edit.putInt(key, value)
            is Float -> edit.putFloat(key, value)
            is Set<*> -> edit.putStringSet(key, value.filterIsInstance<String>().toSet())
        }
        check(edit.commit())
    }

    private companion object {
        /** A package name that is not installed; only used as the simulated sender. */
        const val OTHER_APP = "io.woowtech.testing.sharein.sender"
    }
}
