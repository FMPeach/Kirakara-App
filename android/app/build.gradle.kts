plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("dev.flutter.flutter-gradle-plugin")
}

val showRoot = providers.environmentVariable("KIRAKARA_SHOW_ROOT").orNull
    ?: providers.gradleProperty("kirakaraShowRoot").orNull
    ?: error("Set KIRAKARA_SHOW_ROOT to the Kirakara Show source directory")

android {
    namespace = "moe.kirakara.app"
    compileSdk = 36
    ndkVersion = "28.2.13676358"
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
        externalNativeBuild {
            cmake {
                arguments += "-DANDROID_STL=c++_static"
                targets += "kirakara_host"
            }
        }
    }
    externalNativeBuild {
        cmake {
            version = "3.22.1"
            path = file(showRoot).resolve("apps/show_host_android/CMakeLists.txt")
        }
    }
    buildTypes {
        release {
            // Development APK only. Distribution signing belongs to the release pipeline.
            signingConfig = signingConfigs.getByName("debug")
            isMinifyEnabled = false
            isShrinkResources = false
        }
    }
}
kotlin {
    compilerOptions { jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17 }
}
flutter { source = "../.." }
