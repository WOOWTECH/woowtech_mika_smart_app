package com.wangzan101.mika.woowbot

import android.app.Activity
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.os.Build
import android.os.Handler
import android.os.Looper
import java.util.UUID

/** Private intermediary owns the activity result, so host integration needs no new launcher API. */
class BotWebShareChooserActivity : Activity() {
    private var ticket: String? = null
    private var sender: PendingIntent? = null
    private val handler = Handler(Looper.getMainLooper())
    private val timeout = Runnable { finishChoice(false) }
    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        val id = intent.getStringExtra("ticket")
        val entry = id?.let { BotWebShareChooser.entries[it] }
        if (state != null || id == null || entry == null || entry.owner != null) {
            // Cannot revive an OS capability after process death/configuration recreation.
            ticket = id; finishChoice(false); return
        }
        ticket = id
        entry.owner = this
        val callback = Intent(this, BotWebShareChosenReceiver::class.java)
            .setData(Uri.parse("poco-web-share-choice://$id"))
        val pi = PendingIntent.getBroadcast(this, 0, callback, PendingIntent.FLAG_ONE_SHOT or PendingIntent.FLAG_CANCEL_CURRENT or PendingIntent.FLAG_MUTABLE)
        sender = pi
        handler.postDelayed(timeout, BotWebSharePolicy.LEASE_MS)
        try { startActivityForResult(BotShareOut.chooser(this, entry.send, null, pi.intentSender), 1) }
        catch (_: Exception) { finishChoice(false) }
    }
    @Deprecated("Intermediary intentionally owns legacy Activity result without lifecycle registration")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == 1) {
            // Android returns RESULT_CANCELED even on selection on some versions. The dedicated
            // IntentSender is authoritative. Give its queued broadcast a turn before aborting.
            handler.postDelayed({ finishChoice(false) }, 1000)
        }
    }
    internal fun finishChoice(selected: Boolean) {
        handler.removeCallbacksAndMessages(null)
        sender?.cancel(); sender = null
        ticket?.let { BotWebShareChooser.complete(it, selected) }
        ticket = null
        finish()
    }
    override fun onDestroy() {
        finishChoice(false)
        super.onDestroy()
    }
}

/** Explicit, non-exported receiver reached only through the chooser's one-shot PendingIntent. */
class BotWebShareChosenReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.data?.scheme != "poco-web-share-choice") return
        val id = intent.data?.host ?: return
        val completed = runCatching {
            val type = if (Build.VERSION.SDK_INT >= 35)
                intent.getParcelableExtra(Intent.EXTRA_CHOOSER_RESULT, android.service.chooser.ChooserResult::class.java)?.type else null
            @Suppress("DEPRECATION") val chosen = intent.getParcelableExtra<ComponentName>(Intent.EXTRA_CHOSEN_COMPONENT)
            BotWebShareChoice.completedCallback(type, chosen != null)
        }.getOrDefault(false)
        if (completed) BotWebShareChooser.entries[id]?.owner?.finishChoice(true)
    }
}

internal object BotWebShareChooser {
    class Entry(val send: Intent, val choice: BotWebShareChoice, var owner: BotWebShareChooserActivity? = null, var timer: Runnable? = null)
    val entries = mutableMapOf<String, Entry>() // main thread only
    private val handler = Handler(Looper.getMainLooper())
    fun complete(id: String, selected: Boolean) {
        val entry = entries.remove(id) ?: return
        entry.timer?.let(handler::removeCallbacks)
        if (selected) entry.choice.selected() else entry.choice.cancelledOrFailed()
    }
    fun launch(activity: Activity, send: Intent, result: (Boolean) -> Unit) {
        check(Looper.myLooper() == Looper.getMainLooper())
        check(entries.isEmpty()) // at most one chooser across all views/services
        val id = UUID.randomUUID().toString()
        val entry = Entry(send, BotWebShareChoice(result))
        entries[id] = entry
        entry.timer = Runnable {
            val owner = entries[id]?.owner
            if (owner != null) owner.finishChoice(false) else complete(id, false)
        }.also { handler.postDelayed(it, BotWebSharePolicy.LEASE_MS) }
        try { activity.startActivity(Intent(activity, BotWebShareChooserActivity::class.java).putExtra("ticket", id)) }
        catch (e: Exception) { entries.remove(id); entry.timer?.let(handler::removeCallbacks); throw e }
    }
}
