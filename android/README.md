# Android 构建

在 Windows 上准备 JDK 17 或 18、Android SDK 35 和 36、Build Tools 35.0.0 及 Flutter 要求的 SDK 工具。`flutterw.cmd` 使用仓库锁定的 SDK 和官方 Android Engine。目标设备为 Android 10 及以上的 arm64 真机。

从 [Show Actions](https://github.com/FMPeach/Kirakara-Show/actions/workflows/build-show.yml) 下载
`kirakara-show-android-arm64-v8a`，或使用 Show 本地生成的 `build/prebuilt/android-arm64-v8a`。
目录中应有 `libshow_host.so` 和 `component-manifest.json`。

在 App 的 `config/kirakara.local.json` 中指定库文件，已有其他平台配置时只需添加 `android`：

```json
{
  "schemaVersion": 1,
  "android": { "showHostSo": "D:/prebuilt/kirakara-show-android-arm64-v8a/libshow_host.so" }
}
```

临时换包时，设置环境变量 `KIRAKARA_SHOW_HOST_SO` 即可覆盖配置。构建时会校验同目录的清单、
SHA-256、arm64 架构和 16 KiB 对齐。

## 在手机上运行

在 App 根目录运行以下命令生成 arm64 APK。当前使用本地开发签名。

```powershell
.\flutterw.cmd build apk --release --target-platform android-arm64 --split-debug-info=build/symbols/android
adb install -r build/app/outputs/flutter-apk/app-release.apk
```

排查崩溃时请保留同一次构建生成的 `build/symbols/android`，用于还原 Dart 调用栈。

主控和弹窗沿用桌面端的 1920×1080 画布，横屏全屏显示，按可用空间等比缩放。点歌面板保留英文和数字键盘，点击搜索框可以用系统输入法输入中文、日文或手写。

在本机播放时，视频和字幕一起显示在点歌界面。选择投屏后，观众画面送往接收端。停止投屏会回到本机预览。系统镜像仍按单屏处理。应用进入后台会暂停本机播放并断开投屏。
