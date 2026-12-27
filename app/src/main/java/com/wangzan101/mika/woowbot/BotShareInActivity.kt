package com.wangzan101.mika.woowbot

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.OpenableColumns
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.wangzan101.mika.BuildConfig
import com.wangzan101.mika.R
import com.wangzan101.mika.cap.sandbox.Attachments
import com.wangzan101.mika.i18n.AppLanguage
import com.wangzan101.mika.ui.BotUiHomeRow
import com.wangzan101.mika.ui.BotUiSectionLabel
import com.wangzan101.mika.ui.BotUiSheet
import com.wangzan101.mika.ui.MainActivity
import com.wangzan101.mika.ui.theme.MikaIcons
import com.wangzan101.mika.ui.theme.MikaTheme
import com.wangzan101.mika.ui.theme.appearanceDark
import com.wangzan101.mika.ui.theme.systemBarsFor
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.util.UUID

/**
 * "Share" from another app (owner 2026-12-25). The only exported entry for ACTION_SEND / ACTION_SEND_MULTIPLE (woowtech
 * manifest); anything else finishes at once, explicit component launches included. Text is cleaned and capped, files are
 * copied right away into the app's own cache (the caller's grant lasts only while this screen is open), then the user picks
 * where they go: this device's Mika (into the composer, not sent) or a saved woowtechbot service (its website; text on the
 * clipboard, files offered once at the next file chooser). Nothing leaves before that pick. Not compiled or run yet.
 */
class BotShareInActivity : ComponentActivity() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var staged by mutableStateOf<Staged?>(null)
    private var failed by mutableStateOf(false)
    private var routed = false

    internal class Staged(val sessionId: String?, val text: String, val textCut: Boolean, val files: List<BotShareInFile>, val refused: Int) {
        val empty get() = text.isEmpty() && files.isEmpty()
    }
    private class Incoming(val text: BotShareInPolicy.Text, val uris: List<Uri>, val intentType: String?, val overLimit: Int)

    override fun attachBaseContext(newBase: Context) = super.attachBaseContext(AppLanguage.wrap(newBase))

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val action = intent.action
        if (!BuildConfig.WOOWTECHBOT_ENABLED || (action != Intent.ACTION_SEND && action != Intent.ACTION_SEND_MULTIPLE)) { finish(); return }
        // A share started inside this app must not come back in (every chooser here excludes this entry, BotShareOut; this is
        // the second line for a chooser or launcher that ignores the exclusion). A caller can only fake this to be refused.
        if (fromThisApp()) {
            Toast.makeText(applicationContext, R.string.bot_share_in_from_self, Toast.LENGTH_LONG).show()
            finish(); return
        }
        // A recreated screen reads the same intent again; the earlier copy is swept with its session.
        val incoming = runCatching { read(intent) }.getOrNull()
        if (incoming == null) failed = true
        else scope.launch {
            runCatching { stage(incoming) }.onSuccess { staged = it }.onFailure { failed = true }
        }
        setContent {
            val dark = appearanceDark()
            SideEffect { systemBarsFor(dark) }
            MikaTheme(dark = dark) {
                val registry = remember { runCatching { BotServices.registry(this) }.getOrNull() }
                ShareInSheet(staged, failed, registry, onMika = ::toMika, onService = ::toService, onClose = { finish() })
            }
        }
    }

    override fun onDestroy() {
        scope.cancel()
        // Closed without a target: the copies go now (an unfinished copy is swept with its unclaimed session).
        if (!routed && isFinishing) staged?.sessionId?.let { id -> runCatching { BotShareInStore(BotShareInProvider.root(this)).discard(id) } }
        super.onDestroy()
    }

    /**
     * The chooser starts the target as the original caller, so the referrer names the app that shared; callingPackage is
     * only set for a result-expecting launch. Either one naming this package means the share started here.
     */
    private fun fromThisApp(): Boolean {
        val ref = runCatching { referrer }.getOrNull()
        val referrerPackage = ref?.takeIf { it.scheme == "android-app" }?.host
        return callingPackage == packageName || referrerPackage == packageName
    }

    /** Main thread, quick: only the intent's own values. Grants are used in [stage]. */
    private fun read(intent: Intent): Incoming {
        val text = BotShareInPolicy.text(intent.getCharSequenceExtra(Intent.EXTRA_SUBJECT), intent.getCharSequenceExtra(Intent.EXTRA_TEXT))
        val streams: List<Uri> = if (intent.action == Intent.ACTION_SEND_MULTIPLE) {
            if (Build.VERSION.SDK_INT >= 33) intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java).orEmpty()
            else @Suppress("DEPRECATION") intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM).orEmpty()
        } else listOfNotNull(
            if (Build.VERSION.SDK_INT >= 33) intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
            else @Suppress("DEPRECATION") intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM),
        )
        val distinct = streams.filterNotNull().distinct()
        return Incoming(text, distinct.take(BotShareInPolicy.MAX_FILES), intent.type, (distinct.size - BotShareInPolicy.MAX_FILES).coerceAtLeast(0))
    }

    /** Copies every acceptable file now; refused ones are only counted (too big, wrong type, unreadable, not another app's). */
    private suspend fun stage(incoming: Incoming): Staged = withContext(Dispatchers.IO) {
        if (incoming.uris.isEmpty()) return@withContext Staged(null, incoming.text.value, incoming.text.truncated, emptyList(), incoming.overLimit)
        val store = BotShareInStore(BotShareInProvider.root(applicationContext))
        runCatching { store.sweep() }
        val session = store.newSession()
        val files = mutableListOf<BotShareInFile>()
        var refused = incoming.overLimit
        var total = 0L
        incoming.uris.forEachIndexed { index, uri ->
            ensureActive() // closed meanwhile: stop copying (the unclaimed session is swept)
            val file = runCatching {
                require(BotShareInPolicy.sourceAllowed(uri.scheme, uri.authority, packageName))
                // Second check by owner package: an authority of this app under another name is refused too.
                require(packageManager.resolveContentProvider(uri.authority!!, 0)?.packageName != packageName)
                var display: String? = null
                var declared: Long? = null
                contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use { c ->
                    if (c.moveToFirst()) {
                        display = c.getString(0)
                        if (!c.isNull(1)) declared = c.getLong(1)
                    }
                }
                val name = Attachments.safeName(display ?: uri.lastPathSegment ?: "shared")
                val mime = requireNotNull(BotShareInPolicy.fileMime(contentResolver.getType(uri), incoming.intentType, name,
                    audio = !BuildConfig.PLAY_EDITION))
                val room = minOf(BotShareInPolicy.MAX_FILE_BYTES, BotShareInPolicy.MAX_TOTAL_BYTES - total)
                require(declared == null || declared!! <= room)
                require(store.freeBytes() >= BotShareInPolicy.MIN_FREE_BYTES)
                val copy = requireNotNull(contentResolver.openInputStream(uri)).use { store.stage(session, index, name, it, room) }
                requireNotNull(copy)
                total += copy.size
                BotShareInFile(BotShareInProvider.uriFor(applicationContext, copy.file).toString(), name, mime, copy.size)
            }.getOrNull()
            if (file == null) refused++ else files += file
        }
        if (files.isEmpty()) { store.discard(session.id); Staged(null, incoming.text.value, incoming.text.truncated, emptyList(), refused) }
        else Staged(session.id, incoming.text.value, incoming.text.truncated, files, refused)
    }

    private fun toMika(share: Staged) {
        if (share.empty || routed) return
        routed = true
        share.sessionId?.let { id -> runCatching { BotShareInStore(BotShareInProvider.root(this)).mark(id, BotShareInStore.Target.Mika) } }
        BotShareInbox.offerMika(BotShareInMikaHandoff(UUID.randomUUID().toString(), share.text, share.files))
        // MainActivity is singleTask: this launch clears a service screen above it in the app's task without that screen's
        // finish(), so its "left while on a service" record (BotResumeEntry.left in onPause) would stay and the next launcher
        // open would go back to the service. The user chose this device's assistant: clear it here, as closing the service does.
        runCatching { BotResumeEntry.returned(this) }
        // Our own explicit intent, no caller data. Not ACTION_MAIN + LAUNCHER, so BotResumeEntry does not reopen a service.
        runCatching {
            startActivity(Intent(this, MainActivity::class.java).setAction(ACTION_SHARED_TO_ASSISTANT).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }
        finish()
    }

    private fun toService(share: Staged, service: BotService, registry: BotServiceRegistry) {
        if (share.empty || routed) return
        val current = runCatching {
            if (!service.enabled) registry.setEnabled(service.id, true)
            requireNotNull(registry.find(service.id))
        }.getOrNull() ?: return
        routed = true
        // Hook: once BotShareInWebEntry.entryFor(current) names the website's own receiver, hand the share to it here instead
        // of the two fallbacks below (clipboard, one-time chooser offer). Until then it is always null.
        if (share.text.isNotEmpty()) runCatching {
            getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText(getString(R.string.bot_share_in_clip_label), share.text))
        }
        val id = share.sessionId
        if (id != null && share.files.isNotEmpty()) {
            runCatching { BotShareInStore(BotShareInProvider.root(this)).mark(id, BotShareInStore.Target.Web) }
            BotShareInbox.offerWeb(BotShareInWebOffer(current.id, current.profileName, id, share.files,
                System.currentTimeMillis() + BotShareInPolicy.WEB_OFFER_MS))
        }
        val message = when {
            share.text.isNotEmpty() && share.files.isNotEmpty() ->
                getString(R.string.bot_share_in_copied_and_files, resources.getQuantityString(R.plurals.bot_share_in_files, share.files.size, share.files.size))
            share.text.isNotEmpty() -> getString(R.string.bot_share_in_copied)
            else -> getString(R.string.bot_share_in_files_waiting, resources.getQuantityString(R.plurals.bot_share_in_files, share.files.size, share.files.size))
        }
        Toast.makeText(applicationContext, message, Toast.LENGTH_LONG).show()
        runCatching { startActivity(BotServiceActivity.intent(this, current.id).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
        finish()
    }

    internal companion object {
        /** MainActivity is opened with this action after "this device's Mika"; the content itself is in [BotShareInbox]. */
        const val ACTION_SHARED_TO_ASSISTANT = "com.wangzan101.mika.woowbot.action.SHARED_TO_ASSISTANT"
    }
}

/**
 * Where a website's own share receiver will plug in. The website has none yet (needsOtherLine in
 * push-20261227/share-in-target-picker-1227.md), so [entryFor] returns null and the app falls back to the clipboard and the
 * one-time file chooser offer. When the website publishes one, return its fixed same-origin entry here (never a URL from the
 * share) and pass the staged content over the existing per-WebView message channel, still only after this pick.
 */
internal object BotShareInWebEntry {
    @Suppress("UNUSED_PARAMETER")
    fun entryFor(service: BotService): String? = null
}

/** The target picker, as woowtechbot's settings sheet: this phone first, then the saved services. */
@Composable
private fun ShareInSheet(share: BotShareInActivity.Staged?, failed: Boolean, registry: BotServiceRegistry?,
    onMika: (BotShareInActivity.Staged) -> Unit, onService: (BotShareInActivity.Staged, BotService, BotServiceRegistry) -> Unit,
    onClose: () -> Unit) {
    val supported = remember { BotServices.supportsIsolation() }
    BotUiSheet(stringResource(R.string.bot_share_in_title), onDismissRequest = onClose, settingsHome = true) {
        // The sheet's own palette (light and dark), as in BotServicesScreen.
        val c = MikaTheme.colors
        val ready = share != null && !share.empty
        val status = when {
            failed -> stringResource(R.string.bot_share_in_failed)
            share == null -> stringResource(R.string.bot_share_in_preparing)
            share.empty -> stringResource(R.string.bot_share_in_nothing)
            else -> listOfNotNull(
                stringResource(R.string.bot_share_in_has_text).takeIf { share.text.isNotEmpty() },
                pluralStringResource(R.plurals.bot_share_in_files, share.files.size, share.files.size).takeIf { share.files.isNotEmpty() },
            ).joinToString(stringResource(R.string.bot_share_in_separator))
        }
        Text(status, Modifier.padding(horizontal = 8.dp).testTag("share_in_status").semantics { liveRegion = LiveRegionMode.Polite },
            color = if (failed) c.bad else c.ink2, fontSize = 14.sp, lineHeight = 20.sp)
        if (share != null && share.refused > 0) Text(pluralStringResource(R.plurals.bot_share_in_refused, share.refused, share.refused),
            Modifier.padding(horizontal = 8.dp), color = c.bad, fontSize = 13.sp, lineHeight = 18.sp)
        if (share?.textCut == true) Text(stringResource(R.string.bot_share_in_text_cut, BotShareInPolicy.MAX_TEXT_CHARS),
            Modifier.padding(horizontal = 8.dp), color = c.ink2, fontSize = 13.sp, lineHeight = 18.sp)
        BotUiSectionLabel(stringResource(R.string.bot_workspace_device))
        BotUiHomeRow(title = stringResource(R.string.app_name), subtitle = stringResource(R.string.bot_share_in_mika_detail),
            icon = MikaIcons.Chats, enabled = ready, onClick = { share?.let(onMika) },
            trailing = { Icon(MikaIcons.Chevron, null, Modifier.size(18.dp), tint = c.ink3) })
        BotUiSectionLabel(stringResource(R.string.bot_services_title))
        val services = registry?.state?.collectAsState()?.value?.services.orEmpty()
        if (registry == null) Text(stringResource(R.string.bot_services_storage_error), Modifier.padding(horizontal = 8.dp), color = c.bad, fontSize = 13.sp, lineHeight = 18.sp)
        else if (services.isEmpty()) Text(stringResource(R.string.bot_share_in_no_services), Modifier.padding(horizontal = 8.dp), color = c.ink2, fontSize = 13.sp, lineHeight = 18.sp)
        else if (!supported) Text(stringResource(R.string.bot_services_unsupported), Modifier.padding(horizontal = 8.dp), color = c.bad, fontSize = 13.sp, lineHeight = 18.sp)
        services.forEach { service ->
            val detail = stringResource(if (share?.files?.isNotEmpty() == true) R.string.bot_share_in_service_detail_files else R.string.bot_share_in_service_detail)
            BotUiHomeRow(title = service.name,
                subtitle = service.origin + "\n" + (if (service.enabled) detail else stringResource(R.string.bot_services_disconnected)),
                icon = MikaIcons.Link, enabled = ready && supported,
                onClick = { if (share != null && registry != null) onService(share, service, registry) },
                trailing = { Icon(MikaIcons.Chevron, null, Modifier.size(18.dp), tint = c.ink3) })
        }
    }
}
