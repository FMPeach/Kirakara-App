# Android 构建

使用 Flutter 3.44.4、JDK 17 或 18，准备 Android SDK 35 和 36、Build Tools 35.0.0、NDK 28.2.13676358 和 CMake 3.22.1。目标设备为 Android 10 及以上的 arm64 真机。

按 Show 仓库 `apps/show_host_android/README.md` 准备好 Skia，在 App 根目录设置 `KIRAKARA_SHOW_ROOT` 指向 Show 源码。Gradle 也可以通过 `kirakaraShowRoot` 属性读取此路径。

## 在手机上运行

检出 App 和 Show 配套的 `Android-Dev` 分支，使用常规 Flutter SDK 构建。下面的命令生成单一 arm64 APK，输出在 `build/app/outputs/flutter-apk/app-release.apk`。当前使用本地开发签名。

```powershell
$env:KIRAKARA_SHOW_ROOT = 'D:\Kirakara-Show'
flutter pub get
flutter build apk --release --target-platform android-arm64 --split-debug-info=build/symbols/android
adb install -r build/app/outputs/flutter-apk/app-release.apk
```

排查崩溃时请保留同一次构建生成的 `build/symbols/android`，用于还原 Dart 调用栈。

在本机播放时，视频和字幕一起显示在点歌界面。选择投屏后，主控显示设备名称，观众画面送往接收端。停止投屏会回到本机预览。系统镜像仍按单屏处理。应用进入后台会暂停本机播放并断开投屏。
