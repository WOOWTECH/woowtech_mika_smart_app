// WOOWTECH Play branch: guards restricted permissions and components of the branded manifest.
package com.wangzan101.mika.core.brand

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element
import java.io.File
import javax.xml.parsers.DocumentBuilderFactory

/**
 * The Play edition schedules tasks with the user-granted exact alarm (SCHEDULE_EXACT_ALARM), never USE_EXACT_ALARM, and
 * has no phone-control component.
 */
class WoowtechManifestTest {
    private val androidNs = "http://schemas.android.com/apk/res/android"
    private val app = File("../app/src")

    private fun manifest(path: String): Element {
        val file = File(app, path)
        assertTrue("$file not found from ${File(".").absolutePath}", file.isFile)
        return DocumentBuilderFactory.newInstance().apply { isNamespaceAware = true }
            .newDocumentBuilder().parse(file).documentElement
    }

    /** The manifest's uses-permission elements, each name once: permission name to its maxSdkVersion ("" when it has none). */
    private fun permissions(path: String): Map<String, String> {
        val nodes = manifest(path).getElementsByTagName("uses-permission")
        val all = (0 until nodes.length).map { nodes.item(it) as Element }
            .map { it.getAttributeNS(androidNs, "name") to it.getAttributeNS(androidNs, "maxSdkVersion") }
        assertEquals("$path declares a permission twice", all.map { it.first }.toSet().size, all.size)
        return all.toMap()
    }

    /** WOOWTECH alone needs device-credential recovery and foreground approximate website location. */
    @Test
    fun woowtechFlavorManifestAddsNoOtherPermission() {
        assertOnlyRemovesDataSync("woowtech/AndroidManifest.xml", biometric = true, coarseLocation = true)
    }

    /** Same for apporoplay: src/apporo's exact-alarm permissions must not come along. */
    @Test
    fun apporoplayFlavorManifestAddsNoOtherPermission() {
        assertOnlyRemovesDataSync("apporoplay/AndroidManifest.xml")
    }

    private fun assertOnlyRemovesDataSync(path: String, biometric: Boolean = false, coarseLocation: Boolean = false) {
        val expected = mutableSetOf("android.permission.FOREGROUND_SERVICE_DATA_SYNC", "android.permission.CAMERA", "android.permission.MODIFY_AUDIO_SETTINGS")
        if (biometric) expected.add("android.permission.USE_BIOMETRIC")
        if (coarseLocation) expected.add("android.permission.ACCESS_COARSE_LOCATION")
        assertEquals(expected, permissions(path).keys)
        assertEquals("", permissions(path).getValue("android.permission.MODIFY_AUDIO_SETTINGS"))
        assertFalse("audio settings belong to browser flavors", "android.permission.MODIFY_AUDIO_SETTINGS" in permissions("main/AndroidManifest.xml"))
        if (biometric) assertEquals("", permissions(path).getValue("android.permission.USE_BIOMETRIC"))
        if (coarseLocation) assertEquals("", permissions(path).getValue("android.permission.ACCESS_COARSE_LOCATION"))
        assertFalse("location must not reach other flavors through the shared manifest",
            "android.permission.ACCESS_COARSE_LOCATION" in permissions("main/AndroidManifest.xml"))
        for (manifestPath in listOf("main/AndroidManifest.xml", path)) {
            for (forbidden in listOf("android.permission.ACCESS_FINE_LOCATION", "android.permission.ACCESS_BACKGROUND_LOCATION")) {
                assertFalse("$manifestPath must not request $forbidden", forbidden in permissions(manifestPath))
            }
        }
        val nodes = manifest(path).getElementsByTagName("uses-permission")
        val removed = (0 until nodes.length).map { nodes.item(it) as Element }
            .single { it.getAttributeNS(androidNs, "name") == "android.permission.FOREGROUND_SERVICE_DATA_SYNC" }
        assertEquals("remove", removed.getAttributeNS("http://schemas.android.com/tools", "node"))
        val features = manifest(path).getElementsByTagName("uses-feature")
        val camera = (0 until features.length).map { features.item(it) as Element }
            .single { it.getAttributeNS(androidNs, "name") == "android.hardware.camera" }
        assertEquals("false", camera.getAttributeNS(androidNs, "required"))
        if (coarseLocation) {
            val location = (0 until features.length).map { features.item(it) as Element }
                .single { it.getAttributeNS(androidNs, "name") == "android.hardware.location" }
            assertEquals("false", location.getAttributeNS(androidNs, "required"))
        }
        // The flavor manifest has a higher priority than src/main; the package comes from the module's namespace.
        assertFalse(manifest(path).hasAttribute("package"))
    }

    /**
     * Both Play flavors take the same components out: src/main's sandbox preparation and pairing-code receiver, and Firebase's
     * init provider (woowtechbot, owner 2026-11-29: Firebase starts only when the user turns bot notifications on).
     */
    @Test
    fun playFlavorsRemoveTheSameComponents() {
        fun removed(path: String): Set<String> = listOf("service", "receiver", "provider", "activity").flatMap { tag ->
            val nodes = manifest(path).getElementsByTagName(tag)
            (0 until nodes.length).map { nodes.item(it) as Element }
        }.filter { it.getAttributeNS("http://schemas.android.com/tools", "node") == "remove" }
            .map { it.getAttributeNS(androidNs, "name") }.toSet()
        assertEquals(setOf(".sandbox.SandboxService", ".setup.PairingCodeReceiver", "com.google.firebase.provider.FirebaseInitProvider"),
            removed("woowtech/AndroidManifest.xml"))
        assertEquals(removed("woowtech/AndroidManifest.xml"), removed("apporoplay/AndroidManifest.xml"))
    }

    /**
     * woowtechbot in both Play editions (owner 2026-11-29): the same components, none exported, and Firebase's auto-init and
     * analytics collection off, so push enrols only after the user turns bot notifications on.
     */
    @Test
    fun playFlavorsDeclareTheSameUnexportedWoowtechbotComponents() {
        fun declared(path: String): Map<String, String> = listOf("service", "provider", "activity").flatMap { tag ->
            val nodes = manifest(path).getElementsByTagName(tag)
            (0 until nodes.length).map { nodes.item(it) as Element }
        }.filter { it.getAttributeNS(androidNs, "name").startsWith(".woowbot.") }
            .associate { it.getAttributeNS(androidNs, "name") to it.getAttributeNS(androidNs, "exported") }
        // Share from other apps (Play port 2026-12-27) is in the woowtech Play edition only, not apporoplay (no owner decision
        // for Apporo yet); shareEntryAcceptsOnlySendAndKeepsCopiesPrivate checks it. Everything else stays the same in both.
        val woowtech = declared("woowtech/AndroidManifest.xml") - SHARE_COMPONENTS
        assertTrue(declared("apporoplay/AndroidManifest.xml").keys.none { it in SHARE_COMPONENTS })
        assertEquals(setOf(".woowbot.BotServicesActivity", ".woowbot.BotServiceActivity", ".woowbot.BotNativeActivity", ".woowbot.BotWebEntryActivity", ".woowbot.push.BotPushSettingsActivity",
            ".woowbot.push.BotPushRefreshJob", ".woowbot.push.BotFirebaseMessagingService"), woowtech.keys)
        assertTrue(woowtech.toString(), woowtech.values.all { it == "false" })
        assertEquals(woowtech, declared("apporoplay/AndroidManifest.xml"))
        for (flavor in listOf("woowtech", "apporoplay")) {
            val metas = manifest("$flavor/AndroidManifest.xml").getElementsByTagName("meta-data")
            val values = (0 until metas.length).map { metas.item(it) as Element }
                .associate { it.getAttributeNS(androidNs, "name") to it.getAttributeNS(androidNs, "value") }
            assertEquals(flavor, "false", values["firebase_messaging_auto_init_enabled"])
            assertEquals(flavor, "false", values["firebase_analytics_collection_enabled"])
        }
    }

    /** PlayTransportPolicy's HTTPS rule holds at the platform too: no cleartext except to this phone (src/main allows it). */
    @Test
    fun playFlavorsAllowCleartextOnlyOnThePhone() {
        for (flavor in listOf("woowtech", "apporoplay")) {
            val config = manifest("$flavor/res/xml/network_security_config.xml") // any XML file; asserts it exists
            val base = config.getElementsByTagName("base-config").item(0) as Element
            assertEquals(flavor, "false", base.getAttribute("cleartextTrafficPermitted"))
            val domains = config.getElementsByTagName("domain")
            assertEquals(flavor, setOf("localhost", "127.0.0.1"), (0 until domains.length).map { domains.item(it).textContent.trim() }.toSet())
        }
    }

    /** Settings › Privacy policy (MainActivity) opens the flavor's play_privacy_policy_url; src/main leaves it empty. */
    @Test
    fun playFlavorsLinkTheirOwnPrivacyPolicy() {
        val expected = mapOf(
            "woowtech" to "https://assistant-relay.woowtech.io/privacy/play",
            "apporoplay" to "https://assistant-relay.apporo.ai/privacy/play",
        )
        for ((flavor, url) in expected) {
            val found = File(app, "$flavor/res/values").listFiles { f -> f.name.endsWith(".xml") }.orEmpty().flatMap { f ->
                val nodes = DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(f).getElementsByTagName("string")
                (0 until nodes.length).map { nodes.item(it) as Element }
                    .filter { it.getAttribute("name") == "play_privacy_policy_url" }.map { it.textContent }
            }
            assertEquals(flavor, listOf(url), found)
        }
    }

    /**
     * Owner decision 2026-11-18: scheduled tasks are back. Play limits USE_EXACT_ALARM to alarm, timer and calendar apps,
     * so the Play build asks the user for SCHEDULE_EXACT_ALARM (on every API level) and never declares USE_EXACT_ALARM.
     */
    @Test
    fun playManifestUsesOnlyTheUserGrantedExactAlarm() {
        val main = permissions("main/AndroidManifest.xml")
        assertTrue("scheduled tasks need SCHEDULE_EXACT_ALARM", SCHEDULE_EXACT_ALARM in main)
        assertEquals("SCHEDULE_EXACT_ALARM must apply to every API level", "", main.getValue(SCHEDULE_EXACT_ALARM))
        assertFalse("USE_EXACT_ALARM must not be in the shared manifest", USE_EXACT_ALARM in main)
        assertFalse("USE_EXACT_ALARM must not be in the Play manifest", USE_EXACT_ALARM in permissions("woowtech/AndroidManifest.xml"))
        assertFalse("the upstream flavor must not get a manifest of its own", File(app, "upstream/AndroidManifest.xml").exists())
        val receivers = manifest("main/AndroidManifest.xml").getElementsByTagName("receiver")
        val names = (0 until receivers.length).map { (receivers.item(it) as Element).getAttributeNS(androidNs, "name") }
        assertTrue(names.toString(), ".task.TriggerAlarmReceiver" in names)
    }

    /**
     * After a reboot the alarms are gone; the boot receiver re-arms them, resumes the computer connection the user left on
     * (the outbound relay), and never starts phone recovery.
     */
    @Test
    fun bootReceiverRearmsSchedulesAndNeverStartsPhoneRecovery() {
        val receivers = manifest("main/AndroidManifest.xml").getElementsByTagName("receiver")
        val restore = (0 until receivers.length).map { receivers.item(it) as Element }
            .single { it.getAttributeNS(androidNs, "name") == ".task.ScheduleRestoreReceiver" }
        val actions = restore.getElementsByTagName("action")
        assertEquals(setOf("android.intent.action.BOOT_COMPLETED", "android.intent.action.MY_PACKAGE_REPLACED",
            "android.intent.action.TIME_SET", "android.intent.action.TIMEZONE_CHANGED",
            "android.app.action.SCHEDULE_EXACT_ALARM_PERMISSION_STATE_CHANGED"),
            (0 until actions.length).map { (actions.item(it) as Element).getAttributeNS(androidNs, "name") }.toSet())
        // 只看代码行(注释里可以提到它们)
        val code = File(app, "main/java/com/wangzan101/mika/task/ScheduleRestoreReceiver.kt").readLines()
            .filterNot { val t = it.trimStart(); t.startsWith("*") || t.startsWith("/*") || t.startsWith("//") }.joinToString("\n")
        listOf("BootRestoreHandler", "PhoneServices", "cap.phone", "deviceAccess").forEach {
            assertFalse("ScheduleRestoreReceiver must not use $it", it in code)
        }
    }

    /**
     * Owner decision 2026-11-18: the Play edition connects a computer only through the outbound relay, with no device
     * permissions. The service is not exported (no adb entry that turns on the USB mode), its foreground-service
     * declaration (also entered in Play Console) says what it keeps open, and in this flavor the runtime never listens on
     * the phone and offers no screen state, wake or unlock.
     */
    @Test
    fun computerConnectionIsTheOutboundRelayOnly() {
        val services = manifest("main/AndroidManifest.xml").getElementsByTagName("service")
        val relay = (0 until services.length).map { services.item(it) as Element }
            .single { it.getAttributeNS(androidNs, "name") == ".mcp.McpService" }
        assertEquals("false", relay.getAttributeNS(androidNs, "exported"))
        assertEquals("", relay.getAttributeNS(androidNs, "permission"))
        assertEquals("specialUse", relay.getAttributeNS(androidNs, "foregroundServiceType"))
        val properties = relay.getElementsByTagName("property")
        val subtype = (0 until properties.length).map { properties.item(it) as Element }
            .single { it.getAttributeNS(androidNs, "name") == "android.app.PROPERTY_SPECIAL_USE_FGS_SUBTYPE" }
            .getAttributeNS(androidNs, "value")
        assertTrue(subtype, "outbound connection to the user's paired remote gateway" in subtype)
        assertTrue(subtype, "no screen, wake or unlock access" in subtype)
        assertFalse(subtype, "private-network" in subtype || "USB" in subtype)
        val runtime = File(app, "main/java/com/wangzan101/mika/mcp/McpRuntime.kt").readText()
        assertTrue("McpRuntime listens on the phone in the Play edition",
            "relayOnly = !PlayTransportPolicy.allowsLocalComputerAccess" in runtime)
        assertTrue("McpRuntime offers screen state, wake or unlock", "device = null" in runtime && "deviceAccess = false" in runtime)
        val service = File(app, "main/java/com/wangzan101/mika/mcp/McpService.kt").readText()
        assertTrue("McpService turns on USB for adb in the Play edition", "relayOnly = !PlayTransportPolicy.allowsLocalComputerAccess" in service)
        val relayUi = File(app, "main/java/com/wangzan101/mika/ui/RelaySection.kt").readText()
        assertFalse("the relay page offers wake and unlock", "setRelayDeviceAccess" in relayUi)
    }

    @Test
    fun playManifestHasNoCrossAppControlOrApkInstallEntry() {
        val main = manifest("main/AndroidManifest.xml")
        val requested = permissions("main/AndroidManifest.xml").keys
        listOf(
            "android.permission.REQUEST_INSTALL_PACKAGES",
            "android.permission.WRITE_SECURE_SETTINGS",
            "android.permission.READ_MEDIA_IMAGES",
            "android.permission.READ_MEDIA_VISUAL_USER_SELECTED",
            "com.android.alarm.permission.SET_ALARM",
        ).forEach { assertFalse("Play manifest requests $it", it in requested) }
        val components = listOf("service", "provider", "receiver", "activity")
            .flatMap { tag -> main.getElementsByTagName(tag).let { nodes ->
                (0 until nodes.length).map { (nodes.item(it) as Element).getAttributeNS(androidNs, "name") }
            } }
        listOf("MikaAccessibilityService", "HelperHandoffProvider", "BootRestoreReceiver", "SelfCheckTargetActivity")
            .forEach { forbidden -> assertFalse("Play manifest still exposes $forbidden", components.any { it.endsWith(forbidden) }) }
    }

    /**
     * Owner decision 2026-11-18: the Play edition keeps the one web page the user asked to keep open after a task, like the
     * direct-download edition. The foreground-service declaration (also entered in Play Console) has to say so, and the
     * browser must not drop its page keeper for this flavor again.
     */
    @Test
    fun taskServiceDeclaresTheKeptPage() {
        val services = manifest("main/AndroidManifest.xml").getElementsByTagName("service")
        val task = (0 until services.length).map { services.item(it) as Element }
            .single { it.getAttributeNS(androidNs, "name") == ".task.TaskService" }
        val properties = task.getElementsByTagName("property")
        val subtype = (0 until properties.length).map { properties.item(it) as Element }
            .single { it.getAttributeNS(androidNs, "name") == "android.app.PROPERTY_SPECIAL_USE_FGS_SUBTYPE" }
            .getAttributeNS(androidNs, "value")
        assertTrue(subtype, "keeps the one web page the user asked to keep open" in subtype)
        assertTrue(subtype, "at most two hours" in subtype)
        assertFalse(subtype, "phone task" in subtype || "virtual display" in subtype)
        val webStack = File(app, "main/java/com/wangzan101/mika/cap/web/WebStack.kt").readText()
        assertFalse("WebStack drops the page keeper for the Play flavor", "FLAVOR == \"woowtech\"" in webStack)
    }

    @Test
    fun browserEntryIsIsolatedAndUsesTheInstalledPackageScheme() {
        assertIsolatedBrowserEntry("woowtech/AndroidManifest.xml", ".woowtech.BrowserOpenActivity")
    }

    /** apporoplay registers Apporo's entry class (its own copy in src/apporoplay/java). */
    @Test
    fun apporoplayBrowserEntryIsIsolatedAndUsesTheInstalledPackageScheme() {
        assertIsolatedBrowserEntry("apporoplay/AndroidManifest.xml", ".apporo.BrowserOpenActivity")
    }

    private fun assertIsolatedBrowserEntry(path: String, activityName: String) {
        val root = manifest(path)
        val activities = root.getElementsByTagName("activity")
        // The browser entry is the one exported activity; woowtechbot's pages (owner 2026-11-29) take no outside intents.
        val entries = (0 until activities.length).map { activities.item(it) as Element }
        val entry = entries.single { it.getAttributeNS(androidNs, "name") == activityName }
        // woowtech's share entry is the one other exported activity; shareEntryAcceptsOnlySendAndKeepsCopiesPrivate checks it.
        entries.filter { it !== entry && it.getAttributeNS(androidNs, "name") != SHARE_ENTRY }.forEach {
            assertEquals("Internal activities must not be exported", "false", it.getAttributeNS(androidNs, "exported"))
            assertEquals("Internal activities must not accept external intents", 0, it.getElementsByTagName("intent-filter").length)
        }
        assertEquals(activityName, entry.getAttributeNS(androidNs, "name"))
        assertEquals("true", entry.getAttributeNS(androidNs, "exported"))
        assertEquals("true", entry.getAttributeNS(androidNs, "noHistory"))
        assertEquals("", entry.getAttributeNS(androidNs, "taskAffinity"))
        val filter = entry.getElementsByTagName("intent-filter")
        assertEquals(1, filter.length)
        val data = entry.getElementsByTagName("data").item(0) as Element
        assertEquals("${'$'}{applicationId}", data.getAttributeNS(androidNs, "scheme"))
        assertEquals("open", data.getAttributeNS(androidNs, "host"))
        val actions = entry.getElementsByTagName("action")
        assertEquals(1, actions.length)
        assertEquals("android.intent.action.VIEW", (actions.item(0) as Element).getAttributeNS(androidNs, "name"))
        val categories = entry.getElementsByTagName("category")
        assertEquals(setOf("android.intent.category.DEFAULT", "android.intent.category.BROWSABLE"),
            (0 until categories.length).map { (categories.item(it) as Element).getAttributeNS(androidNs, "name") }.toSet())
        val mainActivities = manifest("main/AndroidManifest.xml").getElementsByTagName("activity")
        for (i in 0 until mainActivities.length) {
            val activity = mainActivities.item(i) as Element
            assertFalse(activity.getAttributeNS(androidNs, "name").contains("BrowserOpenActivity"))
            val cats = activity.getElementsByTagName("category")
            for (j in 0 until cats.length) {
                assertFalse((cats.item(j) as Element).getAttributeNS(androidNs, "name") == "android.intent.category.BROWSABLE")
            }
        }
    }

    /**
     * Owner 2026-12-25: other apps can share into the app; ported to the woowtech Play edition 2026-12-27. The entry takes
     * ACTION_SEND / ACTION_SEND_MULTIPLE with the DEFAULT category and nothing else (no VIEW, no BROWSABLE, no scheme or host),
     * and its copies are served by a private FileProvider. src/main stays without it, so upstream and apporoplay get no share
     * entry. Owner 2026-12-27: the Play edition names no audio MIME type (BotShareInPolicy also refuses audio there).
     */
    @Test
    fun shareEntryAcceptsOnlySendAndKeepsCopiesPrivate() {
        val root = manifest("woowtech/AndroidManifest.xml")
        val activities = root.getElementsByTagName("activity")
        val entry = (0 until activities.length).map { activities.item(it) as Element }
            .single { it.getAttributeNS(androidNs, "name") == SHARE_ENTRY }
        assertEquals("true", entry.getAttributeNS(androidNs, "exported"))
        assertEquals("true", entry.getAttributeNS(androidNs, "excludeFromRecents"))
        assertFalse("no permission would let every app share", entry.hasAttributeNS(androidNs, "permission"))
        val filters = entry.getElementsByTagName("intent-filter")
        assertEquals(2, filters.length)
        val actions = (0 until filters.length).map { i ->
            val filter = filters.item(i) as Element
            val a = filter.getElementsByTagName("action")
            assertEquals(1, a.length)
            val categories = filter.getElementsByTagName("category")
            assertEquals(setOf("android.intent.category.DEFAULT"),
                (0 until categories.length).map { (categories.item(it) as Element).getAttributeNS(androidNs, "name") }.toSet())
            val data = filter.getElementsByTagName("data")
            assertTrue(data.length > 0)
            for (j in 0 until data.length) {
                val d = data.item(j) as Element
                assertTrue("data may only name MIME types", d.hasAttributeNS(androidNs, "mimeType"))
                assertFalse("the Play edition takes no audio", d.getAttributeNS(androidNs, "mimeType").startsWith("audio/"))
                for (forbidden in listOf("scheme", "host", "path", "pathPrefix", "pathPattern")) assertFalse(forbidden, d.hasAttributeNS(androidNs, forbidden))
            }
            (a.item(0) as Element).getAttributeNS(androidNs, "name")
        }.toSet()
        assertEquals(setOf("android.intent.action.SEND", "android.intent.action.SEND_MULTIPLE"), actions)
        val providers = root.getElementsByTagName("provider")
        val provider = (0 until providers.length).map { providers.item(it) as Element }
            .single { it.getAttributeNS(androidNs, "name") == ".woowbot.BotShareInProvider" }
        assertEquals("false", provider.getAttributeNS(androidNs, "exported"))
        // FileProvider throws at process start without it; no address is granted to another app.
        assertEquals("true", provider.getAttributeNS(androidNs, "grantUriPermissions"))
        assertEquals("${'$'}{applicationId}.sharein", provider.getAttributeNS(androidNs, "authorities"))
        val main = manifest("main/AndroidManifest.xml")
        val mainActivities = main.getElementsByTagName("activity")
        for (i in 0 until mainActivities.length) {
            val actionsInMain = (mainActivities.item(i) as Element).getElementsByTagName("action")
            for (j in 0 until actionsInMain.length) {
                val name = (actionsInMain.item(j) as Element).getAttributeNS(androidNs, "name")
                assertFalse("share entry belongs to the woowtech flavor", name == "android.intent.action.SEND" || name == "android.intent.action.SEND_MULTIPLE")
            }
        }
    }

    private companion object {
        const val SHARE_ENTRY = ".woowbot.BotShareInActivity"
        val SHARE_COMPONENTS = setOf(SHARE_ENTRY, ".woowbot.BotShareInProvider")
        const val USE_EXACT_ALARM = "android.permission.USE_EXACT_ALARM"
        const val SCHEDULE_EXACT_ALARM = "android.permission.SCHEDULE_EXACT_ALARM"
    }
}
