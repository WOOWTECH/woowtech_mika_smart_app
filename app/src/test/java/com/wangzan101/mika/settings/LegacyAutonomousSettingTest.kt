package com.wangzan101.mika.settings

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

/**
 * WOOWTECH fork(1227):自主模式拿掉了。以前开过它的用户升级上来,旧的 approvals.json 不再被读(付款一律先问),
 * 启动时顺手删掉;这里守着「删得掉、不乱删」,以及源码里再也没有读这个设定的地方。
 */
class LegacyAutonomousSettingTest {
    @get:Rule val tmp = TemporaryFolder()

    @Test fun anOldAutonomousOnFileIsDeletedTogetherWithAHalfWrittenTmp() {
        val dir = tmp.root
        File(dir, "approvals.json").writeText("""{"autonomous":true}""")
        File(dir, "approvals.json.tmp").writeText("""{"autonomous":tr""")
        assertTrue(LegacyAutonomousSetting.discard(dir))
        assertFalse(File(dir, "approvals.json").exists())
        assertFalse(File(dir, "approvals.json.tmp").exists())
    }

    @Test fun evenOlderFilesWithModeAndGrantsAreDeletedToo() {
        val dir = tmp.root
        File(dir, "approvals.json").writeText(
            """{"mode":"AUTO","autonomous":true,"grants":[{"action":"send","app":"com.chat","target":"x","element":"y"}]}""")
        assertTrue(LegacyAutonomousSetting.discard(dir))
        assertFalse(File(dir, "approvals.json").exists())
    }

    @Test fun nothingToDeleteIsFineAndOtherSettingsAreLeftAlone() {
        val dir = tmp.root
        val other = File(dir, "app-access.json").apply { writeText("{}") }
        assertFalse(LegacyAutonomousSetting.discard(dir))
        assertFalse(LegacyAutonomousSetting.discard(dir))
        assertTrue(other.exists())
        assertEquals("{}", other.readText())
    }

    @Test fun aDirectoryNamedLikeTheOldFileIsNotTouched() {
        val dir = tmp.root
        File(dir, "approvals.json").mkdirs()
        assertFalse(LegacyAutonomousSetting.discard(dir))
        assertTrue(File(dir, "approvals.json").isDirectory)
    }

    /** 源码守门:除了清理用的这个文件,没有人再读 approvals.json;任务都拿新的确认关卡,不再传 autonomous / approvals。 */
    @Test fun nothingInTheAppStillReadsTheOldSwitch() {
        val main = File("src/main/java")
        assertTrue("run from the app module dir", main.isDirectory)
        val offenders = main.walkTopDown().filter { it.isFile && it.extension == "kt" && it.name != "LegacyAutonomousSetting.kt" }
            .filter { f -> f.readText().let { "approvals.json" in it || "setAutonomous" in it || "startedAutonomous" in it || "AutonomyCopy" in it } }
            .map { it.path }.toList()
        assertEquals(emptyList<String>(), offenders)
        val taskRun = File(main, "com/wangzan101/mika/task/TaskRun.kt").readText()
        assertFalse("autonomous =" in taskRun)
        assertFalse("approvals =" in taskRun)
        assertEquals(2, Regex("""confirmations = ConfirmationGate\(\)""").findAll(taskRun).count())
    }

    /** 各语系都拿掉了开关的字串,也不再提「自主模式」。 */
    @Test fun noLocaleKeepsTheSwitchStrings() {
        val res = File("src/main/res")
        val strings = res.walkTopDown().filter { it.isFile && it.name.startsWith("strings") && it.extension == "xml" }.toList()
        assertTrue(strings.isNotEmpty())
        val left = strings.filter { f -> f.readText().let { "name=\"dev_autonomy\"" in it || "name=\"dev_autonomy_sub\"" in it } }.map { it.path }
        assertEquals(emptyList<String>(), left)
        val zh = listOf("values-zh", "values-b+zh+Hant").flatMap { d -> File(res, d).listFiles().orEmpty().filter { it.name.startsWith("strings") } }
        assertEquals(emptyList<String>(), zh.filter { "自主模式" in it.readText() }.map { it.path })
    }

    /** 已经没有「模式」可选:root 指令开启后的说明不能再写「按目前确认模式」,各语系都要改成一律先问。 */
    @Test fun noLocaleStillTalksAboutAConfirmationMode() {
        val res = File("src/main/res")
        val phrases = listOf(
            "確認模式", "确认模式", "confirmation mode", "確認モード", "확인 모드",
            "modo de confirmação", "modo de confirmación", "режиму подтверждения", "mode konfirmasi", "وضع التأكيد",
        )
        val strings = res.walkTopDown().filter { it.isFile && it.name.startsWith("strings") && it.extension == "xml" }.toList()
        assertTrue(strings.isNotEmpty())
        val left = strings.flatMap { f -> val text = f.readText(); phrases.filter { it in text }.map { "${f.path}: $it" } }
        assertEquals(emptyList<String>(), left)
    }
}
