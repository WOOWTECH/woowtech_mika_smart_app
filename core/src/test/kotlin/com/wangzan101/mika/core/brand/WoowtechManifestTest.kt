// WOOWTECH fork: guards the exact alarm permissions of the woowtech flavor manifest. Not part of upstream Mika.
package com.wangzan101.mika.core.brand

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element
import java.io.File
import javax.xml.parsers.DocumentBuilderFactory

/**
 * Reminders and scheduled tasks arm an exact alarm (TriggerRuntime.arm) only when canScheduleExactAlarms() is true; an
 * inexact alarm can be delivered late by up to 3/4 of the wait, at most an hour. From Android 14 SCHEDULE_EXACT_ALARM is
 * denied for a fresh install, so the woowtech flavor declares USE_EXACT_ALARM in app/src/woowtech/AndroidManifest.xml. That
 * build is an APK-only release: Google Play limits the permission to alarm, timer and calendar apps. The upstream flavor has
 * no manifest of its own and keeps src/main's user-granted SCHEDULE_EXACT_ALARM. These tests keep the files from drifting
 * apart; brand-check.sh apk checks the same two lines in the built APK.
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

    /** USE_EXACT_ALARM is what makes canScheduleExactAlarms() true without the user: it has to be there for every API level. */
    @Test
    fun woowtechFlavorDeclaresUseExactAlarmForEveryApiLevel() {
        val flavor = permissions("woowtech/AndroidManifest.xml")
        assertTrue(flavor.toString(), USE_EXACT_ALARM in flavor)
        // The system ignores a permission on API levels above its maxSdkVersion: a limit would turn it off on newer Android.
        assertEquals("USE_EXACT_ALARM must not have a maxSdkVersion", "", flavor[USE_EXACT_ALARM])
    }

    /**
     * Only one of the two permissions should be requested on a device (AOSP documentation of USE_EXACT_ALARM). Android 12
     * and 12L have no USE_EXACT_ALARM and grant SCHEDULE_EXACT_ALARM at install, so it stays for API 32 and below only.
     * The element merges with the one in src/main, which declares it for every API level.
     */
    @Test
    fun woowtechFlavorRequestsOnlyOneExactAlarmPermissionPerDevice() {
        assertEquals("32", permissions("woowtech/AndroidManifest.xml")[SCHEDULE_EXACT_ALARM])
    }

    /** A new permission in the woowtech build is a product decision: it needs a FORK.md row and a look at the Play policy. */
    @Test
    fun woowtechFlavorManifestAddsNoOtherPermission() {
        assertEquals(setOf(USE_EXACT_ALARM, SCHEDULE_EXACT_ALARM, CAMERA, USE_BIOMETRIC, MODIFY_AUDIO_SETTINGS, COARSE_LOCATION), permissions("woowtech/AndroidManifest.xml").keys)
        assertEquals("", permissions("woowtech/AndroidManifest.xml")[CAMERA])
        assertEquals("", permissions("woowtech/AndroidManifest.xml")[COARSE_LOCATION])
        assertFalse("website location belongs to the woowtech flavor", COARSE_LOCATION in permissions("main/AndroidManifest.xml"))
        assertFalse("website location must not request precise location", FINE_LOCATION in permissions("main/AndroidManifest.xml"))
        assertEquals("", permissions("woowtech/AndroidManifest.xml")[MODIFY_AUDIO_SETTINGS])
        assertFalse("audio settings belong to the woowtech flavor", MODIFY_AUDIO_SETTINGS in permissions("main/AndroidManifest.xml"))
        assertFalse("camera belongs to the woowtech flavor", CAMERA in permissions("main/AndroidManifest.xml"))
        assertEquals("", permissions("woowtech/AndroidManifest.xml")[USE_BIOMETRIC])
        assertFalse("recovery authentication belongs to the woowtech flavor", USE_BIOMETRIC in permissions("main/AndroidManifest.xml"))
        val features = manifest("woowtech/AndroidManifest.xml").getElementsByTagName("uses-feature")
        val camera = (0 until features.length).map { features.item(it) as Element }
            .single { it.getAttributeNS(androidNs, "name") == "android.hardware.camera" }
        assertEquals("false", camera.getAttributeNS(androidNs, "required"))
        // The flavor manifest has a higher priority than src/main; the package comes from the module's namespace.
        assertFalse(manifest("woowtech/AndroidManifest.xml").hasAttribute("package"))
    }

    /** The upstream flavor must stay as upstream ships it: the user-granted permission, no USE_EXACT_ALARM, no flavor manifest. */
    @Test
    fun upstreamFlavorKeepsTheUserGrantedPermissionOnly() {
        val main = permissions("main/AndroidManifest.xml")
        assertTrue(main.toString(), SCHEDULE_EXACT_ALARM in main)
        assertEquals("src/main must declare SCHEDULE_EXACT_ALARM for every API level", "", main[SCHEDULE_EXACT_ALARM])
        assertFalse("USE_EXACT_ALARM belongs in the woowtech flavor manifest only", USE_EXACT_ALARM in main)
        assertFalse("the upstream flavor must not get a manifest of its own", File(app, "upstream/AndroidManifest.xml").exists())
    }

    @Test
    fun browserEntryIsIsolatedAndUsesTheInstalledPackageScheme() {
        val root = manifest("woowtech/AndroidManifest.xml")
        val activities = root.getElementsByTagName("activity")
        val entries = (0 until activities.length).map { activities.item(it) as Element }
        val browserEntries = entries.filter { it.getAttributeNS(androidNs, "name") == ".woowtech.BrowserOpenActivity" }
        assertEquals(1, browserEntries.size)
        val entry = browserEntries.single()
        entries.filter { it !== entry }.forEach {
            assertEquals("Internal activities must not be exported", "false", it.getAttributeNS(androidNs, "exported"))
            assertEquals("Internal activities must not accept external intents", 0, it.getElementsByTagName("intent-filter").length)
        }
        assertEquals(".woowtech.BrowserOpenActivity", entry.getAttributeNS(androidNs, "name"))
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

    private companion object {
        const val USE_EXACT_ALARM = "android.permission.USE_EXACT_ALARM"
        const val SCHEDULE_EXACT_ALARM = "android.permission.SCHEDULE_EXACT_ALARM"
        const val CAMERA = "android.permission.CAMERA"
        const val COARSE_LOCATION = "android.permission.ACCESS_COARSE_LOCATION"
        const val FINE_LOCATION = "android.permission.ACCESS_FINE_LOCATION"
        const val MODIFY_AUDIO_SETTINGS = "android.permission.MODIFY_AUDIO_SETTINGS"
        const val USE_BIOMETRIC = "android.permission.USE_BIOMETRIC"
    }
}
