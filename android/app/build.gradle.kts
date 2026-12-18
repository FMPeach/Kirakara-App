import java.util.Properties

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("dev.flutter.flutter-gradle-plugin")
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
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    defaultConfig {
        applicationId = "moe.kirakara.app"
        minSdk = 29
        targetSdk = 36
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        ndk { abiFilters += "arm64-v8a" }
    }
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
tasks.named("preBuild") { dependsOn(prepareShowHost) }
kotlin {
    compilerOptions { jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17 }
}
flutter { source = "../.." }
