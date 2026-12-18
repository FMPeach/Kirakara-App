import groovy.json.JsonSlurper
import java.util.Properties

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("dev.flutter.flutter-gradle-plugin")
}

val metadata = JsonSlurper().parseText(
    providers.fileContents(rootProject.layout.projectDirectory.file("../config/package.json")).asText.get()
) as Map<*, *>
val displayVersion = metadata["version"] as String
// Reserve three digits each for minor and patch. The display name keeps the release label.
val versionParts = Regex("""^[vV]?(\d{1,4})\.(\d{1,3})(?:\.(\d{1,3}))?(?=$|[-+ ])""")
    .find(displayVersion)?.groupValues ?: error("Invalid version in config/package.json: $displayVersion")
val packageCode = versionParts[1].toLong() * 1_000_000 +
    versionParts[2].toInt() * 1_000 + (versionParts[3].toIntOrNull() ?: 0)
require(packageCode in 1..2_100_000_000L) { "Android versionCode out of range: $packageCode" }

val launcherRes = layout.buildDirectory.dir("generated/launcher/res")
val prepareLauncherIcon = tasks.register<Sync>("prepareLauncherIcon") {
    from(rootProject.file("../assets/branding/app_icon.png"))
    into(launcherRes.map { it.dir("drawable-nodpi") })
}

val showLibs = layout.buildDirectory.dir("generated/show/jniLibs")
val prepareShowHost = tasks.register<Exec>("prepareShowHost") {
    val sdk = Properties().apply {
        rootProject.file("local.properties").inputStream().use { load(it) }
    }.getProperty("flutter.sdk")
    val dart = if (File.separatorChar == '\\') "dart.exe" else "dart"
    workingDir(rootProject.projectDir.parentFile)
    commandLine("$sdk/bin/cache/dart-sdk/bin/$dart", "tool/prepare_show.dart",
        "android-arm64-v8a", showLibs.get().dir("arm64-v8a").asFile)
}

android {
    namespace = "moe.kirakara.app"
    compileSdk = 36
    ndkVersion = flutter.ndkVersion
    buildFeatures.buildConfig = true
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    defaultConfig {
        applicationId = "moe.kirakara.app"
        minSdk = 29
        targetSdk = 36
        versionCode = packageCode.toInt()
        versionName = displayVersion
        resValue("string", "app_name", metadata["name"] as String)
        resValue("string", "app_developer", metadata["developer"] as String)
        ndk { abiFilters += "arm64-v8a" }
    }
    sourceSets["main"].res.srcDir(launcherRes)
    sourceSets["main"].jniLibs.srcDir(showLibs)
    packaging.jniLibs.keepDebugSymbols += "**/libshow_host.so"
    buildTypes {
        release {
            // Development APK only. Distribution signing belongs to the release pipeline.
            signingConfig = signingConfigs.getByName("debug")
            isMinifyEnabled = false
            isShrinkResources = false
        }
    }
}
tasks.named("preBuild") { dependsOn(prepareShowHost, prepareLauncherIcon) }
kotlin {
    compilerOptions { jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17 }
}
flutter { source = "../.." }
