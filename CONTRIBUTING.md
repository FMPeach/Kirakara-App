# 参与 Kirakara-App

欢迎参与 Kirakara-App。无论是修复问题、改善界面、补充测试、完善文档，还是研究播放以及渲染，都可以从自己感兴趣的部分开始。

## 准备项目

先确认电脑具备[开发环境](docs/开发环境.md)，然后克隆仓库：

```powershell
git clone git@github.com:FMPeach/Kirakara-App.git
cd Kirakara-App
```

## 配置 Show 宿主库

从 [Kirakara-Show 的 Actions](https://github.com/FMPeach/Kirakara-Show/actions/workflows/build-show.yml) 下载目标平台的附件并解压，也可以使用[自己构建的组件](https://github.com/FMPeach/Kirakara-Show/blob/main/docs/development.md#构建宿主组件)。

复制 [配置模板](config/kirakara.local.example.json) 为 `config/kirakara.local.json`，填入库文件的完整路径。只需填写要构建的平台，已有配置直接补充即可。

| 平台 | Show 附件 | 配置字段 | 库文件 |
|---|---|---|---|
| Windows | `kirakara-show-windows-x64` | `windows.showHostDll` | `libshow_host.dll` |
| Android | `kirakara-show-android-arm64-v8a` | `android.showHostSo` | `libshow_host.so` |
| macOS | `kirakara-show-macos-arm64` | `macos.showHostDylib` | `libshow_host.dylib` |

Android 和 macOS 请保留库文件旁边的 `component-manifest.json`。临时换包时，可以用 `KIRAKARA_SHOW_HOST_DLL`、`KIRAKARA_SHOW_HOST_SO` 或 `KIRAKARA_SHOW_HOST_DYLIB` 覆盖对应路径。

例如，在 Windows 上为 Android 配置宿主库：

```json
{
  "schemaVersion": 1,
  "android": { "showHostSo": "D:/prebuilt/kirakara-show-android-arm64-v8a/libshow_host.so" }
}
```

## Windows

```powershell
.\flutterw.cmd pub get
.\flutterw.cmd run -d windows
```

使用 VS Code 时，按 `Ctrl+Shift+B` 或在“终端 → 运行任务”中选择“Kirakara：运行 main.dart（flutterw）”。

构建 Release 版可运行 `.\flutterw.cmd build windows --release`。需要便携 ZIP 时，见[打包 Windows 版本](#打包-windows-版本)。

要测试“纯K助手”入口，将 `windows.chunkHelperDirectory` 指向 [ChunK-Helper](https://github.com/FMPeach/ChunK-Helper) 的发布目录。构建时会复制到 `tools/ChunKHelper/`，开发其他功能时可省略。

## Android

在 Windows 上连接已开启 USB 调试的设备，然后从仓库根目录构建并安装 APK：

```powershell
.\flutterw.cmd build apk --release --target-platform android-arm64 --split-debug-info=build/symbols/android
adb install -r build/app/outputs/flutter-apk/app-release.apk
```

APK 采用本地开发签名，版本号与应用内「关于」都取自 [config/package.json](config/package.json)。请保留同一次构建的 `build/symbols/android`，方便[排查崩溃](docs/故障排查.md#android-崩溃日志)。

应用横屏全屏运行，主控和弹窗按 1920×1080 画布等比缩放。点歌面板保留英文和数字键盘，点击搜索框可使用系统输入法。

本机播放时，视频和字幕显示在点歌界面。投屏后，观众画面送往接收端，停止投屏即可回到本机预览。系统镜像仍按单屏处理。应用切到后台会暂停本机播放并断开投屏。

## macOS

在 Apple Silicon Mac 上配置好 `libshow_host.dylib`，然后运行：

```bash
./flutterw.sh pub get
./flutterw.sh build macos --release
```

生成的应用位于 `build/macos/Build/Products/Release/kirakara_app.app`。Xcode 将校验后的宿主库嵌入 `Contents/Frameworks/`。

构建 Release 版后，在仓库根目录运行 `bash tool/ci/package-macos.sh` 即可生成 `build/releases/Kirakara-macos-arm64.dmg`。脚本使用 Python 3 在 `build/dmg/venv` 中安装 `dmgbuild`，并用 Swift 和项目字标生成安装窗口背景。

## 打包 Windows 版本

应用名称、版本和开发者在 [`config/package.json`](config/package.json) 中修改。窗口标题、关于页和 EXE 文件属性会一起更新。`version` 可以直接写成 `v0.1 Beta`，程序和 Windows 文件属性都会原样显示。构建时程序会自动提取开头的数字版本，例如 `v0.1 Beta` 对应内部数字版本 `0.1.0.0`。

```powershell
.\tool\package_windows.ps1
```

脚本通过 `flutterw` 构建 Release，随后生成 ZIP，默认放在 `build/releases`。临时指定版本直接加参 `-Version 'v0.2 Beta'`。
使用 Flutter 的 `--build-name` / `--build-number` 将会只覆盖内部数字版本。
打包前先发布纯K助手，并在本机配置中填好它的产出目录；Show 仍单独构建。
版本包只收安装清单里的运行文件，不收本机设置、账号状态和日志。

## 开始改动

从一个独立分支开始会比较轻松。尽量让一次改动围绕同一个问题展开，这样更容易测试，也方便其他人理解。如果修改了界面，附上一张前后对比图通常很有帮助；如果修复了问题，也可以顺手补一个能覆盖它的测试。

在 Windows 上使用 `flutterw.cmd`，在 Mac 上使用 `flutterw.sh`。修改 Windows 定制引擎前，请先查看 [Flutter Engine 开发指南](docs/Flutter-Engine开发指南.md)。

## 提交前看看结果

根据改动范围运行相应检查即可。常用命令包括：

```powershell
.\flutterw analyze
.\flutterw test
.\flutterw build windows --debug
```

涉及播放、投屏、双屏或输入法的改动，最好再实际操作一次相关流程。仓库现有提交以中文说明为主，沿用这种风格即可。

## 提交 Pull Request

在 Pull Request 中简单说明改了什么、为什么要改，以及自己怎样验证过就足够了。如果它对应已有 Issue，可以一并关联；尚未验证的部分也可以直接写出来，方便后续接着确认。

Kirakara-App 自有代码采用 [MIT License](LICENSE)。引入第三方代码、素材或数据时，请保留来源和原有许可证；现有依赖说明见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
