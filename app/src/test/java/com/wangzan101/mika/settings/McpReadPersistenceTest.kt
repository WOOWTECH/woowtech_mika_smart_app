package com.wangzan101.mika.settings

import com.wangzan101.mika.core.cap.mcp.McpOAuthTokens
import okhttp3.OkHttpClient
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.io.IOException

/**
 * upstream 838736b2a（0.1.69）的測試，照 fork 的 0.1.37 版 [McpServerStore] 改寫：
 * fork 沒有 `setSecret`、`savedTokenIds`、`hasToken`，這幾段拿掉，其餘照搬。
 * 未編譯、未驗收(這次沒跑)。
 */
class McpReadPersistenceTest {
    @get:Rule val tmp = TemporaryFolder()
    private var failNext = false
    private val cipher = object : KeyCipher {
        override fun encrypt(plain: ByteArray) = plain.reversedArray()
        override fun decrypt(data: ByteArray): ByteArray {
            if (failNext) {
                failNext = false
                throw IOException("temporary read error")
            }
            return data.reversedArray()
        }
    }
    private fun store() = McpServerStore(tmp.root, cipher, OkHttpClient())
    private val oauth = McpOAuthTokens("test", clientId = "client", tokenEndpoint = "https://example.com/token")

    /** 凭据一时读不到:每一种改动都失败、文件一个字节都不变、配置也不变;读得到之后原本的都还在。 */
    @Test fun unreadableCredentialsCannotBeReplacedByOneServer() {
        val s = store()
        val a = s.add("A", "https://a.example/mcp", "one").getOrThrow()
        val b = s.add("B", "https://b.example/mcp").getOrThrow()
        s.setOAuthTokens(a.id, oauth)
        val file = File(tmp.root, "mcp-server-secrets.bin")
        val original = file.readBytes()
        val changes = listOf<() -> Unit>(
            { s.setToken(b.id, "two") },
            { s.setOAuthTokens(b.id, oauth) },
            { s.setToken(a.id, null) },
            { s.clearOAuth(a.id) },
            { s.remove(a.id) },
        )
        for (change in changes) {
            failNext = true
            val r = runCatching(change)
            assertTrue(r.isFailure)
            assertTrue(r.exceptionOrNull() is IOException)
            assertFalse("不把解密的原文带出去", r.exceptionOrNull()?.message.orEmpty().contains("temporary read error"))
            assertTrue(file.readBytes().contentEquals(original))
            assertEquals(listOf(a, b), store().servers.value)
        }
        s.setToken(b.id, "two")
        val reopened = store()
        assertEquals("one", reopened.token(a.id))
        assertEquals("two", reopened.token(b.id))
        assertEquals(oauth, reopened.oauthTokens(a.id))
    }

    /** 读不到的那一次过去,下一次操作重新读,不用重建 store。 */
    @Test fun aReadFailureIsRetriedOnTheNextCall() {
        val s = store()
        val id = s.add("A", "https://a.example/mcp", "one").getOrThrow().id
        failNext = true
        assertTrue(runCatching { s.token(id) }.isFailure)
        assertEquals("one", s.token(id))
    }

    /** 坏掉的文件(不是 JSON、值不是字串)不能被一次存档盖掉。 */
    @Test fun invalidFileDoesNotGetOverwritten() {
        val file = File(tmp.root, "mcp-server-secrets.bin")
        for (text in listOf("broken", """{"a":null}""", """{"a":123}""")) {
            val bytes = cipher.encrypt(text.toByteArray())
            file.writeBytes(bytes)
            val s = store()
            assertTrue(runCatching { s.setToken("b", "two") }.isFailure)
            assertTrue(file.readBytes().contentEquals(bytes))
        }
    }

    /** 带 Key 新增时凭据读不到:整个新增失败,不留下一个没有 Key 的 server。 */
    @Test fun addingWithATokenWhileUnreadableAddsNothing() {
        val s = store()
        val a = s.add("A", "https://a.example/mcp", "one").getOrThrow()
        failNext = true
        assertTrue(runCatching { s.add("B", "https://b.example/mcp", "two") }.isFailure)
        assertEquals(listOf(a), s.servers.value)
        assertEquals(listOf(a), store().servers.value)
        assertEquals("one", store().token(a.id))
    }

    /** 編輯已存在的 server 要改 Key 或清 OAuth 時憑據讀不到:配置不改、Key 不變;讀得到之後照常改。WOOWTECH fork。 */
    @Test fun editingWithATokenWhileUnreadableChangesNothing() {
        val s = store()
        val a = s.add("A", "https://a.example/mcp", "one").getOrThrow()
        val renamed = a.copy(name = "A2")
        failNext = true
        val r = runCatching { s.update(renamed, "two", clearOAuth = false) }
        assertTrue(r.exceptionOrNull() is IOException)
        assertEquals(listOf(a), s.servers.value)
        assertEquals(listOf(a), store().servers.value)
        assertEquals("one", store().token(a.id))

        s.setOAuthTokens(a.id, oauth)
        failNext = true
        assertTrue(runCatching { s.update(renamed, null, clearOAuth = true) }.exceptionOrNull() is IOException)
        assertEquals(listOf(a), store().servers.value)
        assertEquals(oauth, store().oauthTokens(a.id))

        s.update(renamed, "two", clearOAuth = true).getOrThrow()
        assertEquals(listOf(renamed), store().servers.value)
        assertEquals("two", store().token(a.id))
        assertEquals(null, store().oauthTokens(a.id))
    }

    /** 只改名字、不碰 Key 時不用讀憑據:讀不到也照常存。 */
    @Test fun editingWithoutTouchingCredentialsDoesNotNeedThem() {
        val s = store()
        val a = s.add("A", "https://a.example/mcp", "one").getOrThrow()
        failNext = true
        s.update(a.copy(name = "A2"), null, clearOAuth = false).getOrThrow()
        assertTrue("沒有去讀憑據(失敗還沒被用掉)", failNext)
        failNext = false
        assertEquals("A2", store().servers.value.single().name)
        assertEquals("one", store().token(a.id))
    }

    /** 文件真的不存在时照舊從空表開始。 */
    @Test fun missingFileStartsEmpty() {
        val s = store()
        val a = s.add("A", "https://a.example/mcp").getOrThrow()
        assertEquals(null, s.token(a.id))
        s.setToken(a.id, "one")
        assertEquals("one", store().token(a.id))
    }
}
