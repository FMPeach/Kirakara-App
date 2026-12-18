# Kirakara-App

Kirakara 是基于 Flutter 的 KTV 点歌与播放控制应用，Windows 预览通过定制 Flutter
Engine 和 DirectComposition 将 Show Stage 与 Flutter UI 分开呈现。

## 功能特性

- **近似KTV的操作体验** — 界面以国内KTV操作屏的逻辑做优化，操作几乎无门槛
- **内置输入法** — 点歌页面右侧内置输入法，拼音、手写、罗马音输入，搜歌轻轻松松
- **手机点歌** — 手机扫描点歌二维码，复制外链或者搜索一气呵成
- **有线双屏** — 连接大屏显示器，大屏自动显示MV和歌词，小屏点歌也不是问题
- **无线投屏** — 连接DLNA设备，即可投放画面到支持投屏的大屏，无线体验也很舒服
- **队列管理** — 支持点歌、顶歌、删除等操作，该有的都有

## 开发环境

Kirakara-App 支持 Windows x64、Android arm64-v8a 和搭载 Apple Silicon 的 Mac。

先从 [Kirakara-Show 的 Actions](https://github.com/FMPeach/Kirakara-Show/actions/workflows/build-show.yml)
下载对应平台的附件并解压，或使用本地构建好的 Show 组件。将
[`config/kirakara.local.example.json`](config/kirakara.local.example.json) 复制为
`config/kirakara.local.json`，填入要构建的平台路径：

| 平台 | Show 附件 | 本地配置（填写完整文件路径） |
|---|---|---|
| Windows | `kirakara-show-windows-x64` | `windows.showHostDll` → `libshow_host.dll` |
| Android | `kirakara-show-android-arm64-v8a` | `android.showHostSo` → `libshow_host.so` |
| macOS | `kirakara-show-macos-arm64` | `macos.showHostDylib` → `libshow_host.dylib` |

Android 和 macOS 请保留库旁边的 `component-manifest.json`。临时换包时，可以用环境变量
`KIRAKARA_SHOW_HOST_DLL`、`KIRAKARA_SHOW_HOST_SO` 或 `KIRAKARA_SHOW_HOST_DYLIB` 覆盖对应文件路径。

三个平台使用 [engine.lock.json](engine/engine.lock.json) 锁定的 Flutter SDK。
首次运行时，脚本会将 SDK 准备到仓库的 `.kfe/`。只有 Windows 版使用 Kirakara 定制的 Flutter Engine。

### Android

在 Windows 上准备好 [Android 开发环境](docs/开发环境.md#android-arm64-v8a)，按上表指定 `libshow_host.so`。
连接已开启 USB 调试的设备，在仓库根目录构建并安装 APK：

```powershell
.\flutterw.cmd build apk --release --target-platform android-arm64 --split-debug-info=build/symbols/android
adb install -r build/app/outputs/flutter-apk/app-release.apk
```

`flutterw.cmd` 使用官方 Android Engine，APK 采用本地开发签名。
应用横屏全屏运行，主控和弹窗按 1920×1080 画布等比缩放。点歌面板保留英文和数字键盘，点击搜索框可使用系统输入法。

本机播放时，视频和字幕显示在点歌界面。投屏后，观众画面送往接收端，停止投屏即可回到本机预览。
系统镜像仍按单屏处理。应用切到后台会暂停本机播放并断开投屏。

### macOS

在 Apple Silicon Mac 上安装 Xcode，并按上表配置 `libshow_host.dylib`。在 App 根目录运行：

```bash
./flutterw.sh pub get
./flutterw.sh build macos --release
```

`flutterw.sh` 使用官方 macOS Engine。Xcode 将校验后的宿主库嵌入
`kirakara_app.app/Contents/Frameworks/`。应用支持 macOS 13.0 及以上版本。

### Windows

开始前请准备：

- Windows 10 或 Windows 11 x64
- Windows 自带的 Windows PowerShell 5.1 或更新版本
- Visual Studio，并安装“使用 C++ 的桌面开发”工作负载
- Windows SDK 与 CMake
- 可正常访问项目依赖的网络环境和足够的磁盘空间

项目通过仓库内的 `flutterw` 启动和构建，通常不需要预先安装全局 Flutter SDK。
参与项目的基本流程见 [CONTRIBUTING.md](CONTRIBUTING.md)。
如果需要修改 Flutter Engine，请参阅
[Flutter Engine 开发指南](docs/Flutter-Engine开发指南.md)。

## 使用方式

### 直接运行

在 Release 下载最新版本，解压后双击 kirakara_app.exe 即可使用。

### 从源码运行 Windows 版

Clone 本仓库后

```powershell
cd Kirakara-App
.\flutterw.cmd pub get
.\flutterw.cmd run -d windows
```

### 从源码构建 Windows 版

Clone 本仓库后

```powershell
cd Kirakara-App
.\flutterw.cmd pub get
.\flutterw.cmd build windows --release
```

### 从修改Flutter开始编译构建

见 [Flutter Engine 开发指南](docs/Flutter-Engine开发指南.md)。

## Todo

- [x] 大屏显示报幕、二维码等Overlay
- [x] 预览窗口显示时间和二维码等信息
- [ ] 单屏模式下预览窗口可全屏
- [ ] 快进、快退等点歌细节功能
- [x] 点歌历史功能
- [x] 更美观的界面

## LICENSE

Kirakara-App 自有源代码采用 [MIT License](LICENSE)；
Flutter Engine 补丁、预编译 Engine 和第三方组件仍适用其各自上游许可证，见[第三方许可证说明](THIRD_PARTY_NOTICES.md)。
