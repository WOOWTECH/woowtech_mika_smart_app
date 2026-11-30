package com.wangzan101.mika.woowbot.push

import android.content.Context
import android.util.AtomicFile
import com.wangzan101.mika.core.woowbot.push.BotPushContract
import com.wangzan101.mika.core.woowbot.push.BotPushTarget
import java.io.File
import java.io.FileNotFoundException
import org.json.JSONArray
import org.json.JSONObject

/** Bounded no-backup tap targets and identity hashes; never stores credentials or message content. */
internal class BotPushTapStore(context: Context) {
    private val file = AtomicFile(File(context.noBackupFilesDir, "woowbot-pending-taps.json"))
    private fun read(): List<BotPushTarget> {
        val input = try { file.openRead() } catch (error: FileNotFoundException) {
            if (file.baseFile.exists() || File(file.baseFile.path + ".bak").exists()) throw error
            return emptyList()
        }
        val contents = input.use {
            require(it.channel.size() <= 128 * 1024)
            it.bufferedReader().readText()
        }
        val array = JSONArray(contents)
        require(array.length() <= 16)
        return (0 until array.length()).map { i ->
            val item = array.getJSONObject(i)
            val data = item.getJSONObject("data")
            val target = requireNotNull(BotPushContract.parse(data.keys().asSequence().associateWith { data.getString(it) }))
            val identity = item.getString("identity")
            require(identity.matches(Regex("[0-9a-f]{64}")))
            target.copy(authIdentity = identity)
        }
    }
    fun all(): List<BotPushTarget> = synchronized(lock) { read() }
    fun offer(target: BotPushTarget) = synchronized(lock) {
        val identity = requireNotNull(target.authIdentity)
        require(identity.matches(Regex("[0-9a-f]{64}")))
        write((read().filterNot { it.deliveryKey == target.deliveryKey } + target).takeLast(16))
    }
    fun forget(target: BotPushTarget) = synchronized(lock) {
        write(read().filterNot { it.deliveryKey == target.deliveryKey && it.authIdentity == target.authIdentity })
    }
    fun forgetService(serviceId: String) = synchronized(lock) { write(read().filterNot { it.serviceId == serviceId }) }
    private fun write(entries: List<BotPushTarget>) {
        val array = JSONArray()
        entries.forEach { array.put(JSONObject().put("data", JSONObject(it.data())).put("identity", it.authIdentity)) }
        val out = file.startWrite()
        try { out.write(array.toString().toByteArray(Charsets.UTF_8)); file.finishWrite(out) }
        catch (error: Exception) { file.failWrite(out); throw error }
    }
    companion object { private val lock = Any() }
}
