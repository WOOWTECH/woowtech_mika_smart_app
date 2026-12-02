import java.io.File
import java.util.Properties
import java.security.MessageDigest

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.android)
    alias(libs.plugins.kotlin.compose)
    alias(libs.plugins.kotlin.serialization)
}

// 关于页上的构建编号:当前提交的短哈希;没有 git(如从源码包编译)时写 dev
val gitHash: String = runCatching {
    providers.exec { commandLine("git", "rev-parse", "--short=7", "HEAD") }.standardOutput.asText.get().trim()
}.getOrNull()?.takeIf { it.isNotEmpty() } ?: "dev"

android {
    namespace = "com.wangzan101.mika"
    compileSdk = 36

    defaultConfig {
        applicationId = "com.wangzan101.mika"
        minSdk = 30
        targetSdk = 36
        versionCode = 38
        versionName = "0.1.37"
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        buildConfigField("String", "GIT_HASH", "\"$gitHash\"")
        // 关于页版本号后的 Beta 标记;出正式版时改成 false
        buildConfigField("boolean", "BETA", "true")
        // Google Play editions (woowtech, apporoplay) turn on the Play restrictions in shared code
        buildConfigField("boolean", "PLAY_EDITION", "false")
        // woowtechbot services, their web pages, bot notifications (push) and pairing; both Play editions turn it on
        // (owner 2026-11-29). WOOWTECHBOT_FIREBASE_PACKAGE is the one package whose own Firebase client the build may carry.
        buildConfigField("boolean", "WOOWTECHBOT_ENABLED", "false")
        buildConfigField("boolean", "BOT_VIEWPORT_DIAGNOSTICS", "false")
        buildConfigField("String", "WOOWTECHBOT_FIREBASE_PACKAGE", "\"\"")
    }

    // 沙箱程序只有 arm64 版本(jniLibs/arm64-v8a);APK 不限 ABI,别的设备照常安装、显示「此设备不支持沙箱」。
    // 沙箱程序要从 nativeLibraryDir 直接执行,安装时必须解到磁盘
    packaging { jniLibs { useLegacyPackaging = true } }

    // 发布用的包(perf、release)按架构再出一份:除了全架构包,另出只带 arm64-v8a 原生库的小包。
    // 两个包代码、资源、版本号、签名都一样,只差 lib/ 下的其他架构;各自是完整 APK,不是一起安装的拆分包。
    // 产物:app-universal-<类型>.apk、app-arm64-v8a-<类型>.apk。拆分对所有构建类型生效,
    // 所以只在这次构建要出 perf/release 包时打开,单独构建调试包时产物仍是 app-debug.apk。
    splits {
        abi {
            isEnable = gradle.startParameter.taskNames.any { Regex("(?i)(perf|release)").containsMatchIn(it) }
            reset()
            include("arm64-v8a")
            isUniversalApk = true
        }
    }
    // 自带的运行环境(assets/runtime/rootfs.tar.xz,tools/sandbox/build-runtime.py 生成)已是 xz,不再压一遍
    androidResources { noCompress += "xz" }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    // 评测任务集(仓库根目录 eval/tasks)打进测试包的 assets,真机评测跑器从那里读题
    sourceSets.getByName("androidTest").assets.srcDir(rootProject.file("eval/tasks"))
    // Only the dedicated profile job opts these sources and assets into androidTest.
    if (providers.gradleProperty("profileWireTests").isPresent) {
        sourceSets.getByName("androidTest").java.srcDir("src/profileWireTest/java")
        sourceSets.getByName("androidTest").assets.srcDir("src/profileWireTest/assets")
    }

    buildTypes {
        // 真机验收时并排安装,保留发行版和用户数据;默认构建标识不变。
        if (providers.gradleProperty("devInstall").isPresent) getByName("debug") {
            applicationIdSuffix = ".dev"
            resValue("string", "app_name", "Mika Dev")
        }
        // 看流畅度用的包:和发布版一样不可调试(调试包不做预先编译,界面慢好几倍,手感不作数),
        // 用本机调试签名,能直接覆盖调试包、保留数据;可被性能工具采样。./gradlew :app:assemblePerf
        create("perf") {
            initWith(getByName("release"))
            signingConfig = signingConfigs.getByName("debug")
            isProfileable = true
            matchingFallbacks += "release"
        }
    }

    buildFeatures {
        compose = true
        aidl = true
        buildConfig = true
    }
}

kotlin {
    jvmToolchain(17)
}

dependencies {
    implementation(project(":core"))
    // Test APK only. This low-level primitive uses the jar's shaded code and JDK/Android APIs;
    // exclude its POM transitives so this candidate has exactly one new pinned artifact.
    if (providers.gradleProperty("profileWireTests").isPresent) {
        androidTestImplementation("com.google.crypto.tink:tink-android") {
            version { strictly("1.24.0") }
            isTransitive = false
        }
    }
    implementation(libs.protobuf.lite)
    implementation(platform(libs.compose.bom))
    implementation(libs.compose.ui)
    implementation(libs.compose.material3)
    implementation(libs.androidx.activity.compose)
    implementation(libs.androidx.webkit)
    implementation(libs.kotlinx.coroutines.android)
    implementation(libs.okhttp)
    implementation(libs.kotlinx.serialization.json)
    implementation(libs.xz)
    implementation(libs.commonmark)
    implementation(libs.commonmark.ext.gfm.tables)
    implementation(libs.commonmark.ext.gfm.strikethrough)
    testImplementation(libs.junit)
    testImplementation(libs.kotlinx.coroutines.test)
    testImplementation(libs.okhttp.mockwebserver)
    // 沙箱路径契约(core 的 testFixtures):AndroidSandbox 在 JVM 与真机上都跑同一套
    testImplementation(testFixtures(project(":core")))
    androidTestImplementation(testFixtures(project(":core")))

    androidTestImplementation(platform(libs.compose.bom))
    androidTestImplementation(libs.compose.ui.test.junit4)
    debugImplementation(libs.compose.ui.test.manifest)
    androidTestImplementation(libs.androidx.test.runner)
    androidTestImplementation(libs.androidx.test.ext.junit)
    androidTestImplementation(libs.okhttp.mockwebserver)
    androidTestImplementation(libs.junit)
}

// Candidate CI verifies the actual resolved jar as well as the strictly pinned version.
// This observed digest does not replace independent provenance/security review.
tasks.register("verifyProfileTinkArtifact") {
    doLast {
        for (configurationName in listOf("woowtechDebugRuntimeClasspath", "woowtechReleaseRuntimeClasspath")) {
            val appArtifacts = configurations.getByName(configurationName).resolvedConfiguration.resolvedArtifacts
            check(appArtifacts.none { it.moduleVersion.id.group == "com.google.crypto.tink" }) {
                "Tink must not be included in the app: $configurationName"
            }
        }
        val testArtifacts = configurations.getByName("woowtechDebugAndroidTestRuntimeClasspath")
            .resolvedConfiguration.resolvedArtifacts
        val artifacts = testArtifacts.filter { it.moduleVersion.id.group == "com.google.crypto.tink" }
        check(artifacts.size == 1 && artifacts.single().name == "tink-android" &&
            artifacts.single().moduleVersion.id.version == "1.24.0") {
            "Expected exactly one tink-android:1.24.0 artifact"
        }
        val digest = MessageDigest.getInstance("SHA-256")
        artifacts.single().file.inputStream().use { input ->
            val buffer = ByteArray(32768)
            while (true) {
                val count = input.read(buffer)
                if (count < 0) break
                digest.update(buffer, 0, count)
            }
        }
        val actual = digest.digest().joinToString("") { "%02x".format(it.toInt() and 0xff) }
        check(actual == "86ff5d879d4ac5e827ae3974c90fce1a25e7c2698538af833ed824efbfe4c06e") {
            "Unexpected tink-android artifact SHA-256: $actual"
        }
        val report = layout.buildDirectory.file("reports/profile-wire-dependencies.txt").get().asFile
        report.parentFile.mkdirs()
        report.writeText("test-only tink-android:1.24.0 sha256=$actual transitive=false\n" +
            "app debug/release runtime: no com.google.crypto.tink artifacts\n" +
            "test runtime resolved artifacts (the pre-existing graph is not locked by this task):\n" +
            testArtifacts.map { "${it.moduleVersion.id.group}:${it.name}:${it.moduleVersion.id.version}" }
                .sorted().joinToString("\n", postfix = "\n"))
    }
}

// LicensesTest 读仓库的 licenses/THIRD_PARTY_NOTICES.md:让它参与测试的增量判断
tasks.withType<Test>().configureEach {
    inputs.file(rootProject.file("licenses/THIRD_PARTY_NOTICES.md")).withPropertyName("thirdPartyNotices")
}

// WOOWTECH fork: 品牌层(flavor、品牌字串、签名),见 app/brand.gradle.kts 与 docs-woowtech/FORK.md
apply(from = "brand.gradle.kts")
val apporoBrandRes = extra["apporoBrandRes"] as java.io.File
val woowtechRevision = extra["woowtechRevision"] as Int
val woowtechBrandRes = extra["woowtechBrandRes"] as java.io.File
val woowtechSigning = extra["woowtechSigning"] as java.util.Properties?
val apporoplayBrandRes = extra["apporoplayBrandRes"] as java.io.File
val apporoplaySigning = extra["apporoplaySigning"] as java.util.Properties?
val botFirebaseKeys = listOf("google_app_id", "google_api_key", "gcm_defaultSenderId", "project_id")
/**
 * woowtechbot push (owner 2026-11-29): each Play edition's own Firebase client configuration, a properties file (absolute
 * path) named by the environment variable [variable], never borrowed from another product: its applicationId must be
 * [applicationId], so the direct edition's io.woowtech.agent client is refused. Without it the build has push off, as
 * pull-request builds do.
 */
fun botFirebase(variable: String, applicationId: String): Properties? = System.getenv(variable)?.let { path ->
    Properties().apply { File(path).inputStream().use { load(it) } }.also {
        require(it.getProperty("applicationId") == applicationId) { "Firebase config in $variable must belong to $applicationId" }
        for (key in botFirebaseKeys) require(!it.getProperty(key).isNullOrBlank()) { "Missing Firebase client property in $variable: $key" }
    }
}
android {
    // upstream:上游原样,单测与金样的基准;woowtech:发行用的渥屋助理
    flavorDimensions += "brand"
    productFlavors {
        create("upstream") {
            dimension = "brand"
            isDefault = true
        }
        create("apporo") {
            dimension = "brand"
            applicationId = "com.apporo.assistant"
            versionCode = (defaultConfig.versionCode ?: 0) * 100 + 9
            versionName = "${defaultConfig.versionName}-apporo.9"
            resourceConfigurations += listOf("en", "b+zh+Hant", "zh-rTW")
        }
        create("woowtech") {
            dimension = "brand"
            // Play edition lives beside the direct-download app instead of replacing its data or signature.
            applicationId = "io.woowtech.assistant"
            versionCode = 8
            versionName = "${defaultConfig.versionName}-play.8"
            buildConfigField("boolean", "BETA", "false")
            buildConfigField("boolean", "PLAY_EDITION", "true")
            // woowtechbot, with this edition's own Firebase client from WOOWTECHBOT_FIREBASE_PROPERTIES when it is supplied
            buildConfigField("boolean", "WOOWTECHBOT_ENABLED", "true")
            buildConfigField("boolean", "BOT_VIEWPORT_DIAGNOSTICS", (providers.gradleProperty("botViewportDiagnostics").orNull == "true").toString())
            buildConfigField("String", "WOOWTECHBOT_FIREBASE_PACKAGE", "\"io.woowtech.assistant\"")
            botFirebase("WOOWTECHBOT_FIREBASE_PROPERTIES", "io.woowtech.assistant")?.let { config ->
                for (key in botFirebaseKeys) resValue("string", key, config.getProperty(key))
            }
            // 只出有正式文案的语言(和 brand.properties 的 ui.languages、res/xml/locales_config.xml 一致)。
            // zh-rTW 不是另一种界面语言:AndroidX、Material、Play 服务的繁体译文在 values-zh-rTW,只留 b+zh+Hant 会滤掉它们,
            // 读屏在繁体界面念英文(Close navigation menu)。香港、澳门的手机也用这份;zh-rHK 不收,Compose UI 那份是粤语口语(「閂」「揀咗」)。
            // Compose UI 的 zh-rTW 也有 state_on/state_off:系统语言是 zh-TW 时这两句用它的「已開啟」「已關閉」,和上游一样。
            // aapt2 留 zh-rTW 时会连带留下上游简体的 values-zh,所以 woowtech 变体另外传 --exclude-configs zh(文件末尾的 onVariants)。
            // b+zh+Hans、b+yue 也是繁体:简体中文、粤语的手机显示繁体中文界面(和 iOS 一样,app/brand.gradle.kts 从繁体复制)。
            resourceConfigurations += listOf("en", "b+zh+Hant", "zh-rTW", "b+zh+Hans", "b+yue")
        }
        // Google Play edition of the Apporo brand: the woowtech Play edition's features (no phone control, executable sandbox,
        // or OCR) with Apporo's name, look and brand.properties. Its own package, data and signature.
        create("apporoplay") {
            dimension = "brand"
            applicationId = "com.apporo.assistant.play"
            versionCode = 4
            versionName = "${defaultConfig.versionName}-play.4"
            buildConfigField("boolean", "BETA", "false")
            buildConfigField("boolean", "PLAY_EDITION", "true")
            // woowtechbot, with this edition's own Firebase client from APPORO_PLAY_FIREBASE_PROPERTIES when it is supplied
            buildConfigField("boolean", "WOOWTECHBOT_ENABLED", "true")
            buildConfigField("boolean", "BOT_VIEWPORT_DIAGNOSTICS", (providers.gradleProperty("botViewportDiagnostics").orNull == "true").toString())
            buildConfigField("String", "WOOWTECHBOT_FIREBASE_PACKAGE", "\"com.apporo.assistant.play\"")
            botFirebase("APPORO_PLAY_FIREBASE_PROPERTIES", "com.apporo.assistant.play")?.let { config ->
                for (key in botFirebaseKeys) resValue("string", key, config.getProperty(key))
            }
            // Same languages as woowtech (see the comment there), including --exclude-configs zh in onVariants.
            resourceConfigurations += listOf("en", "b+zh+Hant", "zh-rTW")
        }
    }
    sourceSets.getByName("apporo").res.srcDir(apporoBrandRes)
    sourceSets.getByName("woowtech").res.srcDir(woowtechBrandRes)
    // apporoplay: Kotlin and manifest from src/apporoplay; resources are the generated Apporo brand strings plus
    // src/apporoplay/res (full Play-adapted copies of the Apporo brand resources; src/apporo/res is not added, its
    // keys would be duplicates). brand.properties is src/apporoplay/resources (Play identity prompt). No src/nonplay, no ML Kit.
    sourceSets.getByName("apporoplay").res.srcDir(apporoplayBrandRes)
    // Explicit synthetic WebView CI only: a variant overlay trusts its short-lived fixture CA.
    if (providers.gradleProperty("syntheticWebLoginTests").isPresent) {
        sourceSets.maybeCreate("woowtechDebug").apply {
            manifest.srcFile("src/syntheticWebLogin/AndroidManifest.xml")
            res.srcDir("src/syntheticWebLogin/res")
        }
    }
    // Apporo's synthetic geolocation fixture is only used by the isolated GitHub test build.
    if (providers.gradleProperty("syntheticGeolocationTests").isPresent) {
        require(System.getenv("CI") == "true" && System.getenv("GITHUB_ACTIONS") == "true")
        require(providers.gradleProperty("syntheticWebLoginTests").isPresent)
        sourceSets.maybeCreate("apporoplayDebug").apply {
            manifest.srcFile("src/syntheticWebLogin/AndroidManifest.xml")
            res.srcDir("src/syntheticWebLogin/res")
        }
    }
    sourceSets.getByName("upstream").java.srcDir("src/nonplay/java")
    sourceSets.getByName("apporo").java.srcDir("src/nonplay/java")
    for (name in listOf("upstream", "apporo")) {
        sourceSets.getByName(name).assets.srcDir("src/nonplay/assets")
        sourceSets.getByName(name).jniLibs.srcDir("src/nonplay/jniLibs")
    }
    // woowtechbot's Google Play services parts (FCM, the pairing QR scanner), for both Play editions (owner 2026-11-29).
    // Shared code loads them by name, so the other flavors build without these libraries.
    for (name in listOf("woowtech", "apporoplay")) sourceSets.getByName(name).java.srcDir("src/playbot/java")
    // Native Bearer push currently belongs to woowtech only. Other flavors retain the original bot lifecycle.
    for (name in listOf("upstream", "apporo", "apporoplay")) sourceSets.getByName(name).java.srcDir("src/otherbot/java")
    if (woowtechSigning != null) {
        productFlavors.getByName("woowtech").signingConfig = signingConfigs.create("woowtech") {
            storeFile = file(woowtechSigning.getProperty("storeFile"))
            storePassword = woowtechSigning.getProperty("storePassword")
            keyAlias = woowtechSigning.getProperty("keyAlias")
            keyPassword = woowtechSigning.getProperty("keyPassword")
        }
    }
    // APPORO_PLAY_SIGNING_PROPERTIES (same four properties, see brand.gradle.kts); without it the release is unsigned
    if (apporoplaySigning != null) {
        productFlavors.getByName("apporoplay").signingConfig = signingConfigs.create("apporoplay") {
            storeFile = file(apporoplaySigning.getProperty("storeFile"))
            storePassword = apporoplaySigning.getProperty("storePassword")
            keyAlias = apporoplaySigning.getProperty("keyAlias")
            keyPassword = apporoplaySigning.getProperty("keyPassword")
        }
    }
}
// Screen OCR belongs to the direct-download editions. The Play edition has no phone control.
dependencies {
    add("upstreamImplementation", libs.mlkit.text.recognition)
    add("upstreamImplementation", libs.mlkit.text.recognition.chinese)
    add("apporoImplementation", libs.mlkit.text.recognition)
    add("apporoImplementation", libs.mlkit.text.recognition.chinese)
    // woowtechbot push and pairing QR scanning in the Play editions, the same versions as the direct edition's
    for (flavor in listOf("woowtech", "apporoplay")) {
        add("${flavor}Implementation", "com.google.firebase:firebase-messaging:26.0.2")
        add("${flavor}Implementation", "com.google.android.gms:play-services-code-scanner:16.1.0")
        add("${flavor}Implementation", "androidx.camera:camera-camera2:1.4.2")
        add("${flavor}Implementation", "androidx.camera:camera-lifecycle:1.4.2")
        add("${flavor}Implementation", "androidx.camera:camera-view:1.4.2")
        add("${flavor}Implementation", "com.google.mlkit:barcode-scanning:17.3.0")
        // Those bring androidx.fragment 1.1, older than the activity-result API the app's pages use: lint
        // (InvalidFragmentVersionForActivityResult) fails the release build. The direct edition resolves 1.3.6 through
        // ML Kit's appcompat 1.6.1, which the Play editions do not have; take the same version directly.
        add("${flavor}Implementation", "androidx.fragment:fragment:1.3.6")
    }
}
androidComponents {
    // 上游的单测、金样、仪器测试按 Mika 的品牌和包名写:只在 upstream 上跑
    beforeVariants { variant ->
        if (variant.flavorName in setOf("woowtech", "apporo", "apporoplay")) {
            // Play editions: the Play policy tests run on request (-PplayTransportTests)
            variant.enableUnitTest = variant.flavorName in setOf("woowtech", "apporoplay") &&
                providers.gradleProperty("playTransportTests").isPresent
            // Explicit device acceptance only; ordinary branded release builds still omit test APKs.
            variant.androidTest.enable = providers.gradleProperty("documentAcceptanceTests").isPresent ||
                (variant.flavorName == "apporo" && providers.gradleProperty("apporoAlignmentTests").isPresent)
        }
    }
    // WOOWTECH fork: -c 里有 zh-rTW 时,aapt2 连它的上层 values-zh(上游的简体界面,没换品牌名)也留下,woowtech 变体排除它。
    // --exclude-configs zh 只去掉语言正好是 zh 的值(含 zh-night、zh-v26),b+zh+Hant、zh-rTW 不受影响
    onVariants { variant ->
        if (variant.flavorName in setOf("woowtech", "apporo", "apporoplay")) {
            variant.androidResources.aaptAdditionalParameters.addAll("--exclude-configs", "zh")
        }
    }
}
