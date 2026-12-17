# Android 构建

使用 Flutter 3.44.4、JDK 17 或 18，准备 Android SDK 35 和 36、Build Tools 35.0.0、NDK 28.2.13676358 和 CMake 3.22.1。目标设备为 Android 10 及以上的 arm64 真机。

按 Show 仓库 `apps/show_host_android/README.md` 准备好 Skia，在 App 根目录设置 `KIRAKARA_SHOW_ROOT` 指向 Show 源码。Gradle 也可以通过 `kirakaraShowRoot` 属性读取此路径。
