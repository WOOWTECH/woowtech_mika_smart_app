// WOOWTECH fork: brand layer (渥屋助理 / woowtech agent). Not part of upstream Mika; see docs-woowtech/FORK.md.
// Applied at the end of app/build.gradle.kts, which then wires the flavors with what this script leaves in `extra`
// (a script plugin cannot see the Android Gradle plugin's classes, so nothing here uses its types).
//
// - Flavor dimension "brand": `upstream` is upstream Mika unchanged (the baseline for upstream's unit and golden
//   tests); `woowtech` builds io.woowtech.agent. Unit and instrumented tests run on `upstream` only.
// - woowtech UI strings: while Gradle configures the project, every string in src/main/res (values,
//   values-b+zh+Hant) that names Mika or links the upstream repo is copied with the brand name and repo into
//   app/.gradle/woowtech-brand-res (git-ignored, survives `clean`), which is added to the woowtech source set.
//   Keys hand-written in src/woowtech/res/<same folder> are skipped there. Links to upstream docs/<file>.md
//   point to docs-woowtech/<file>.md instead when that file exists (WOOWTECH's own guide, right package name).
// - Chinese phones (iOS parity Q14, owner 2026-11-28): with brand.properties `ui.chinese`, the brand's Traditional
//   Chinese strings are also copied into values-b+zh+Hans and values-b+yue there, so a phone set to Simplified Chinese
//   or Cantonese shows Chinese instead of English (upstream's Simplified UI in values-zh is not shipped).
// - Release signing: WOOWTECH_SIGNING_PROPERTIES may point to a properties file outside the repo (storeFile,
//   storePassword, keyAlias, keyPassword). Without it the woowtech release APK is unsigned (CI) and is signed
//   afterwards with apksigner on the release machine. APPORO_PLAY_SIGNING_PROPERTIES does the same for apporoplay.

import java.io.File
import java.util.Properties

/** Brand releases made on the current upstream version: versionName gets `-woow.<N>`, versionCode `×100 + N`. */
val woowtechRevision = 9
require(woowtechRevision in 1..99) { "woowtechRevision must be 1..99 to preserve versionCode ordering" }

val brandProps = Properties().apply {
    file("src/woowtech/resources/brand.properties").reader(Charsets.UTF_8).use { load(it) }
}

// ---- woowtech UI strings ----------------------------------------------------------------------------------

val woowtechBrandRes: File = file(".gradle/woowtech-brand-res")

/** One string resource element: (1) opening tag, (2) tag, (3) name, (4) body, (5) closing tag. Self-closing tags never match. */
val brandElement = Regex(
    """(<(string|plurals|string-array)\b[^>]*\bname="([^"]+)"[^>]*(?<!/)>)(.*?)(</\2>)""",
    RegexOption.DOT_MATCHES_ALL,
)
val brandNameDefinition = Regex("""<(?:string|plurals|string-array)\b[^>]*\bname="([^"]+)"""")

/** Same rule as core's Brand.text: a standalone "Mika", not inside identifiers, paths or URLs. */
val brandMika = Regex("""( ?)(?<![A-Za-z0-9_/.@\-])Mika(?![A-Za-z0-9_/\-])( ?)""")

fun brandCjk(c: Char?): Boolean = c != null &&
    (Character.UnicodeScript.of(c.code) == Character.UnicodeScript.HAN || c in '　'..'〿' || c in '＀'..'￯')

fun brandText(s: String, name: String, chinese: Boolean): String = brandMika.replace(s) { m ->
    if (!chinese) return@replace m.groupValues[1] + name + m.groupValues[2]
    val before = s.getOrNull(m.range.first - 1)
    val after = s.getOrNull(m.range.last + 1)
    // 中文:和汉字、全形标点、标签之间不留空格;挨着英文字母或数字时保留原本的空格
    val lead = if (before == null || before == '>' || brandCjk(before)) "" else m.groupValues[1]
    val trail = if (after == null || after == '<' || brandCjk(after)) "" else m.groupValues[2]
    lead + name + trail
}

/** An upstream docs link: (1) up to `blob/main/`, (2) the file name under docs/. */
val brandDocLink = Regex("""(github\.com/wangzan101/Mika/blob/main/)docs/([A-Za-z0-9._-]+\.md)""")

/** Upstream docs links whose WOOWTECH version exists (docs-woowtech/, same file name) point to it. */
fun brandDocs(s: String): String = brandDocLink.replace(s) { m ->
    if (rootProject.file("docs-woowtech/${m.groupValues[2]}").isFile) m.groupValues[1] + "docs-woowtech/" + m.groupValues[2] else m.value
}

fun generateBrandStrings(brand: String, brandProps: Properties, output: File) {
    val upstreamRepo = "github.com/wangzan101/Mika"
    val repoLabel = brandProps.getProperty("repo.label")
    val names = mapOf("values" to brandProps.getProperty("name"), "values-b+zh+Hant" to brandProps.getProperty("name.zh"))
    output.deleteRecursively()
    for ((folder, name) in names) {
        val chinese = folder != "values"
        val manual = file("src/$brand/res/$folder").listFiles { f -> f.name.endsWith(".xml") }.orEmpty()
            .flatMap { f -> brandNameDefinition.findAll(f.readText()).map { it.groupValues[1] }.toList() }
            .toSet() + "app_name"
        val out = StringBuilder()
        file("src/main/res/$folder").listFiles { f -> f.name.startsWith("strings") && f.name.endsWith(".xml") }.orEmpty()
            .sortedBy { it.name }
            .forEach { f ->
                brandElement.findAll(f.readText()).forEach { m ->
                    val body = m.groupValues[4]
                    if (m.groupValues[3] !in manual) {
                        val docs = if (brand == "woowtech") brandDocs(body) else body
                        val branded = brandText(docs.replace(upstreamRepo, repoLabel), name, chinese)
                        if (branded != body) out.append("    ").append(m.groupValues[1]).append(branded).append(m.groupValues[5]).append('\n')
                    }
                }
            }
        if (out.isEmpty()) continue
        File(output, folder).apply { mkdirs() }.resolve("strings_woowtech_generated.xml").writeText(
            "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n" +
                "<!-- Generated by app/brand.gradle.kts from src/main/res/$folder; do not edit. -->\n" +
                "<resources xmlns:tools=\"http://schemas.android.com/tools\" xmlns:xliff=\"urn:oasis:names:tc:xliff:document:1.2\">\n" +
                out + "</resources>\n",
        )
    }
}

/** XML comments, so a commented-out string is not copied as a live one. */
val xmlComment = Regex("<!--.*?-->", RegexOption.DOT_MATCHES_ALL)

/**
 * Following the system, Android shows a language only when the APK has it: a phone set to Simplified Chinese (zh-Hans,
 * zh-CN, zh-SG, plain zh) or Cantonese (yue) gets English, since upstream's Simplified values-zh is left out. The brand's
 * final Traditional strings — src/main/res, then the generated brand strings, then src/<brand>/res, later ones winning
 * like Android's own merge — are written to values-b+zh+Hans and values-b+yue of [output]. What the system shows by
 * itself (launcher name, notification channels, the accessibility service) reads Chinese too; AppLanguage.followSystem
 * then sets the app's own screens to [ui.chinese] so library texts, glyphs and number formats follow.
 */
fun generateChineseAliases(brand: String, brandProps: Properties, output: File) {
    if (brandProps.getProperty("ui.chinese").isNullOrBlank()) return
    // "" is the strings themselves; "-sw600dp" the tablet wording ("這台裝置", owner 2026-11-28), which must follow too.
    for (suffix in listOf("", "-sw600dp")) {
        val folder = "values-b+zh+Hant$suffix"
        val elements = LinkedHashMap<String, String>()
        for (dir in listOf(file("src/main/res/$folder"), File(output, folder), file("src/$brand/res/$folder"))) {
            dir.listFiles { f -> f.name.endsWith(".xml") }.orEmpty().sortedBy { it.name }.forEach { f ->
                brandElement.findAll(f.readText().replace(xmlComment, "")).forEach { m -> elements[m.groupValues[3]] = m.value }
            }
        }
        if (suffix.isEmpty()) require(elements.isNotEmpty()) { "no Traditional Chinese strings for $brand" }
        if (elements.isEmpty()) continue
        for (alias in listOf("values-b+zh+Hans$suffix", "values-b+yue$suffix")) {
            File(output, alias).apply { mkdirs() }.resolve("strings_${brand}_chinese.xml").writeText(
                "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n" +
                    "<!-- Generated by app/brand.gradle.kts: the Traditional Chinese strings, for phones set to $alias; do not edit. -->\n" +
                    "<resources xmlns:tools=\"http://schemas.android.com/tools\" xmlns:xliff=\"urn:oasis:names:tc:xliff:document:1.2\">\n" +
                    elements.values.joinToString("") { "    $it\n" } + "</resources>\n",
            )
        }
    }
}

generateBrandStrings("woowtech", brandProps, woowtechBrandRes)
generateChineseAliases("woowtech", brandProps, woowtechBrandRes)
val apporoBrandRes = file(".gradle/apporo-brand-res")
val apporoProps = Properties().apply { file("src/apporo/resources/brand.properties").reader(Charsets.UTF_8).use { load(it) } }
generateBrandStrings("apporo", apporoProps, apporoBrandRes)
extra["apporoBrandRes"] = apporoBrandRes
// apporoplay (Apporo's Google Play edition): Apporo's names, but its own output dir, and the keys skipped are the
// ones hand-written in src/apporoplay/res (its resources replace src/apporo/res rather than adding to them).
val apporoplayBrandRes = file(".gradle/apporoplay-brand-res")
val apporoplayProps = Properties().apply { file("src/apporoplay/resources/brand.properties").reader(Charsets.UTF_8).use { load(it) } }
generateBrandStrings("apporoplay", apporoplayProps, apporoplayBrandRes)
extra["apporoplayBrandRes"] = apporoplayBrandRes

// ---- handed to app/build.gradle.kts ------------------------------------------------------------------------

extra["woowtechRevision"] = woowtechRevision
extra["woowtechBrandRes"] = woowtechBrandRes
// CI deliberately supplies an empty value to keep release artifacts unsigned.
// Gradle rejects file("") before the signing configuration can remain absent.
extra["woowtechSigning"] = System.getenv("WOOWTECH_SIGNING_PROPERTIES")?.takeIf { it.isNotBlank() }?.let { file(it) }?.takeIf { it.isFile }
    ?.let { f -> Properties().apply { f.reader(Charsets.UTF_8).use { load(it) } } }
// apporoplay's Play upload key, same four properties; without it the apporoplay release is unsigned.
extra["apporoplaySigning"] = System.getenv("APPORO_PLAY_SIGNING_PROPERTIES")?.takeIf { it.isNotBlank() }?.let { file(it) }?.takeIf { it.isFile }
    ?.let { f -> Properties().apply { f.reader(Charsets.UTF_8).use { load(it) } } }
