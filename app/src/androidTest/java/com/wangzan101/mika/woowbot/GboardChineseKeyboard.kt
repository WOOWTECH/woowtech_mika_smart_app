package com.wangzan101.mika.woowbot

import android.app.UiAutomation
import android.os.Bundle
import android.os.SystemClock
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityWindowInfo
import androidx.test.platform.app.InstrumentationRegistry
import org.json.JSONArray
import org.json.JSONObject

/** Disposable stock-Gboard UI only. Search text is setup, never evidence of keyboard typing.
 * Every navigation/key is a single semantic action against a complete unique runtime tree.
 * No coordinate clicks, private preferences, shell typing, injected WebView input or retries.
 * Language preferences belong to this disposable AVD; secure-settings restoration does not
 * restore Gboard's private preferences. The runner must discard the AVD after this cohort.
 */
internal class GboardChineseKeyboard(private val auto: UiAutomation, private val evidence: JSONObject) {
    private fun labels(node: AccessibilityNodeInfo): List<String> =
        listOfNotNull(node.text?.toString(), node.contentDescription?.toString()).distinct()
    private fun exact(node: AccessibilityNodeInfo, label: String) =
        node.isVisibleToUser && labels(node).any { it.equals(label, true) }
    private fun zhuyin(node: AccessibilityNodeInfo) =
        listOf("Zhuyin", "注音", "注音符號").any { exact(node, it) }
    private fun visible(nodes: List<AccessibilityNodeInfo>, predicate: (String) -> Boolean) =
        nodes.indices.filter { nodes[it].isVisibleToUser && labels(nodes[it]).any(predicate) }
    private fun targets(screen: GboardLanguageInventory.Screen, matches: List<Int>): List<Int> =
        matches.map { source ->
            var index = source
            while (index >= 0 && screen.nodes[index].actionList.none { it.id == AccessibilityNodeInfo.ACTION_CLICK })
                index = screen.parents[index]
            check(index >= 0) { "Matching label has no actionable ancestor" }
            index
        }.distinct()

    private fun click(screen: GboardLanguageInventory.Screen, matches: List<Int>, description: String,
                      inputKind: String? = null, beforeAction: () -> Unit = {}) {
        check(matches.isNotEmpty()) { "Missing semantic control: $description" }
        val found = targets(screen, matches)
        check(found.size == 1) { "Ambiguous semantic control: $description" }
        val index = found.single()
        val node = screen.nodes[index]
        check(node.isVisibleToUser && node.isEnabled)
        beforeAction()
        val action = JSONObject().put("description", description).put("labelIndices", JSONArray(matches))
            .put("actionIndex", index).put("attempts", 1)
        screen.receipt.put("action", action)
        if (inputKind != null) {
            evidence.put("typingAttempts", evidence.optInt("typingAttempts") + 1)
                .put(inputKind + "Attempts", evidence.optInt(inputKind + "Attempts") + 1)
        }
        action.put("accepted", node.performAction(AccessibilityNodeInfo.ACTION_CLICK))
        check(action.getBoolean("accepted")) { "Single semantic action refused: $description" }
    }

    private fun stage(name: String, ime: Boolean = false,
                      timeoutMs: Long = 12_000, pollIntervalMs: Long = 100,
                      accept: (List<AccessibilityNodeInfo>) -> Boolean,
                      action: (GboardLanguageInventory.Screen) -> Unit = {}) {
        evidence.put("phase", name)
        // Configuration and typing use separate helpers but one method-bound receipt.
        val sequence = evidence.optInt("chineseStageCount")
        evidence.put("chineseStageCount", sequence + 1)
        val last = JSONObject().put("stage", name).put("sequence", sequence)
        var primary: Throwable? = null
        try {
            GboardLanguageInventory.capture(auto, name,
                if (ime) AccessibilityWindowInfo.TYPE_INPUT_METHOD else AccessibilityWindowInfo.TYPE_APPLICATION,
                lastObserved = last, timeoutMs = timeoutMs, pollIntervalMs = pollIntervalMs,
                accept = { nodes, _ -> accept(nodes) }).use { screen ->
                last.put("screen", screen.receipt)
                last.remove("nodes") // One complete selected snapshot, not a duplicate copy.
                action(screen)
                last.put("status", "observed")
            }
        } catch (failure: Throwable) {
            primary = failure
            last.put("status", "failed").put("failureType", failure.javaClass.simpleName)
            throw failure
        } finally {
            try {
                val output = last.toString()
                check(output.toByteArray(Charsets.UTF_8).size <= 192 * 1024) { "Chinese UI stage receipt cap" }
                InstrumentationRegistry.getInstrumentation().sendStatus(2, Bundle().apply {
                    putString("gboard_chinese_stage", output)
                })
            } catch (failure: Throwable) {
                val original = primary
                if (original == null) throw failure else original.addSuppressed(failure)
            }
        }
    }

    fun configureTraditionalZhuyin() {
        check(InstrumentationRegistry.getArguments().getString("gboardChineseDisposable") == "true")
        evidence.put("languagePreferencesRestored", false).put("disposableAvdRequired", true)
            .put("languageChangeActions", 0).put("searchTextIsSetupOnly", true)
        // The catalog and Search description were observed in fixed 90d53e / run47269178214.
        stage("catalog_search", accept = { n -> n.any { exact(it, "Search for a language") } }) { screen ->
            click(screen, screen.nodes.indices.filter { exact(screen.nodes[it], "Search for a language") }, "Search for a language")
        }
        stage("search_field", accept = { n -> n.any { it.isVisibleToUser && it.isEditable } }) { screen ->
            val fields = screen.nodes.filter { it.isVisibleToUser && it.isEditable && it.isEnabled }
            check(fields.size == 1) { "Expected one Gboard settings search field" }
            val field = fields.single()
            check(field.actionList.any { it.id == AccessibilityNodeInfo.ACTION_SET_TEXT })
            screen.receipt.put("setupSearchText", "Chinese").put("setTextAttempts", 1)
            val accepted = field.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, Bundle().apply {
                putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, "Chinese")
            })
            screen.receipt.put("setTextAccepted", accepted)
            check(accepted)
        }
        // Native language names are retained even in the English settings UI.
        // The first exact Chinese label was observed at 4eb1a4 / run47271282111.
        fun traditional(value: String) = value in setOf("中文 (繁體)", "中文（繁體）", "Chinese (Traditional)")
        stage("traditional_language", accept = { n -> visible(n, ::traditional).isNotEmpty() }) { screen ->
            click(screen, visible(screen.nodes, ::traditional), "Chinese Traditional")
            evidence.put("languageChangeActions", 1)
        }
        // Regional labels are validated on the runtime tree. Only Taiwan is eligible;
        // an unknown screen/layout fails and preserves its bounded public UI snapshot.
        stage("taiwan_or_layout", accept = { n -> n.any(::zhuyin) ||
            visible(n) { it.contains("Taiwan", true) || it.contains("台灣") || it.contains("臺灣") }.isNotEmpty() }) { screen ->
            if (screen.nodes.none(::zhuyin)) {
                click(screen, visible(screen.nodes) { it.contains("Taiwan", true) || it.contains("台灣") || it.contains("臺灣") }, "Taiwan")
                evidence.put("languageChangeActions", 2)
            }
        }
        stage("zhuyin_layout", accept = { n -> n.any(::zhuyin) && n.any { exact(it, "Done") } }) { screen ->
            val matches = screen.nodes.indices.filter { zhuyin(screen.nodes[it]) }
            val selected = matches.any { source ->
                var index = source
                var value = false
                while (index >= 0) {
                    value = value || screen.nodes[index].isChecked || screen.nodes[index].isSelected
                    index = screen.parents[index]
                }
                value
            }
            screen.receipt.put("layoutAlreadySelected", selected)
            if (!selected) click(screen, matches, "Zhuyin")
        }
        stage("save_zhuyin", accept = { n -> n.any(::zhuyin) && n.any { exact(it, "Done") } }) { screen ->
            // If selected state is not exposed, the actual phonetic key and commit checks
            // below remain required; never infer a Chinese layout merely from Done.
            click(screen, screen.nodes.indices.filter { exact(screen.nodes[it], "Done") }, "Done")
            evidence.put("saveLanguageActions", 1)
        }
        stage("configured_zhuyin", accept = { n -> n.any { exact(it, "Add keyboard") } &&
            visible(n) { it.contains("Zhuyin", true) || it.contains("注音") }.isNotEmpty() })
        evidence.put("configuredLanguageUiVerified", true)
    }

    fun key(symbol: String, beforeAction: () -> Unit = {}) {
        check(symbol in setOf("ㄋ", "ㄧ", "ˇ"))
        val firstKey = symbol == "ㄋ" && evidence.optInt("typingAttempts") == 0
        if (firstKey) awaitLanguageDownloadQuiet()
        // 457e26/run47276370237 exposed spoken names instead of the Zhuyin glyphs.
        // Bind each observed name to its exact resource; never click an arbitrary text
        // match or a coordinate. The later candidate/DOM assertions prove key delivery.
        val (spoken, resource) = when (symbol) {
            "ㄋ" -> "讷" to "com.google.android.inputmethod.latin:id/key_pos_2_1"
            "ㄧ" -> "衣" to "com.google.android.inputmethod.latin:id/key_pos_1_6"
            else -> "三聲" to "com.google.android.inputmethod.latin:id/key_pos_0_2"
        }
        fun matches(node: AccessibilityNodeInfo) = node.isVisibleToUser &&
            (labels(node).any { it == symbol || it.startsWith("$symbol,") || it.startsWith("$symbol，") } ||
                (node.viewIdResourceName == resource && labels(node).any { it == spoken }))
        stage("phonetic_key_$symbol", ime = true,
            accept = { n -> n.any(::matches) }) { screen ->
            screen.receipt.put("requestedSymbol", symbol).put("expectedSpokenLabel", spoken)
                .put("expectedKeyResource", resource)
            click(screen, screen.nodes.indices.filter { matches(screen.nodes[it]) }, symbol, "phoneticKey",
                beforeAction = { if (firstKey) beforeAction() })
            evidence.put("phoneticKeyActions", evidence.optInt("phoneticKeyActions") + 1)
        }
    }

    private fun awaitLanguageDownloadQuiet() {
        check(evidence.optInt("typingAttempts") == 0)
        val start = SystemClock.elapsedRealtime()
        val checks = JSONArray()
        val state = JSONObject().put("maxWaitMs", 120_000).put("minimumWaitMs", 20_000)
            .put("typingAttempts", 0).put("observations", checks).put("modelReadinessProven", false)
        evidence.put("languageDownloadAdmission", state)
        var quiet = 0
        var previousSample = -1L
        // 9763dc/run47279394527 displayed a pending language-pack notice and
        // delivered Latin su3, despite the visible spoken Zhuyin labels. Wait only
        // for a bounded, observed quiet UI; real candidate/DOM proof is still required.
        stage("language_download_quiet", ime = true, timeoutMs = 120_000, pollIntervalMs = 1_000,
            accept = { nodes ->
                val elapsed = SystemClock.elapsedRealtime() - start
                val manager = InstrumentationRegistry.getInstrumentation().targetContext
                    .getSystemService(ConnectivityManager::class.java)
                val capabilities = manager.getNetworkCapabilities(manager.activeNetwork)
                val validated = capabilities?.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) == true &&
                    capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                val pending = nodes.filter { it.isVisibleToUser }.flatMap(::labels).any {
                    it.contains("下載") || it.contains("download", true)
                }
                val layout = nodes.any { exact(it, "讷") &&
                    it.viewIdResourceName == "com.google.android.inputmethod.latin:id/key_pos_2_1" }
                if (elapsed - previousSample >= 900) {
                    quiet = if (elapsed >= 20_000 && validated && layout && !pending) quiet + 1 else 0
                    check(checks.length() < 128) { "Language admission observation cap" }
                    checks.put(JSONObject().put("elapsedMs", elapsed).put("internetValidated", validated)
                        .put("pendingDownloadNotice", pending).put("zhuyinLayoutVisible", layout)
                        .put("quietSamples", quiet))
                    previousSample = elapsed
                }
                quiet >= 3
            }) { _ -> state.put("quietUiObserved", true).put("elapsedMs", SystemClock.elapsedRealtime() - start) }
    }

    fun activateConfiguredZhuyin() {
        // 43e7e4's complete runtime tree retained English after saving Zhuyin and
        // exposed exactly one Next language control. Switch once, never cycle until
        // an assertion passes; the following phonetic-key admission must prove it.
        stage("activate_zhuyin", ime = true,
            accept = { n -> n.any { exact(it, "N") } && n.any { exact(it, "Next language") } }) { screen ->
            evidence.put("languageSwitchAttempts", 1)
            click(screen, screen.nodes.indices.filter { exact(screen.nodes[it], "Next language") }, "Next language")
            evidence.put("languageSwitchActions", 1)
        }
    }

    fun commitNi() {
        // A candidate must actually be published and actionable. Merely typing a search
        // string or committing synthetic text through InputConnection cannot satisfy this.
        // 004364/run47281555376 published this spoken disambiguation label on
        // its unique actionable candidate, rather than the bare output character.
        // Exact observed label only; actual WebView output must still equal 你.
        fun candidate(value: String) = value == "你" || value == "你好的你" ||
            value.startsWith("你,") || value.startsWith("你，")
        stage("candidate_ni", ime = true, accept = { n -> visible(n, ::candidate).isNotEmpty() }) { screen ->
            screen.receipt.put("expectedCandidateCharacter", "你")
                .put("observedSpokenLabelAllowed", "你好的你")
            click(screen, visible(screen.nodes, ::candidate), "你 candidate", "candidate")
            evidence.put("candidateActions", evidence.optInt("candidateActions") + 1)
        }
    }
}
