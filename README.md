# Kirakara-App

Kirakara 是一款用 Flutter 开发的 KTV 点歌应用。可以在主控屏上点歌，也可以让朋友们用手机扫码点歌，MV 和歌词交给 [Kirakara Show](https://github.com/FMPeach/Kirakara-Show) 播放。

## 功能特性

- **近似KTV的操作体验** — 界面以国内KTV操作屏的逻辑做优化，操作几乎无门槛
- **内置输入法** — 点歌页面右侧内置输入法，拼音、手写、罗马音输入，搜歌轻轻松松
- **手机点歌** — 手机扫描点歌二维码，复制外链或者搜索一气呵成
- **有线双屏** — 连接大屏显示器，大屏自动显示MV和歌词，小屏点歌也不是问题
- **外屏与 AirPlay（iPad、Mac）** — iPad 首次有线连接或 Mac 连接多台外屏时，请在「显示输出」的「双屏异显」中选择观众屏幕。iPad 使用 AirPlay 时，先在「显示输出」的「无线投屏」中开启 AirPlay，再轻点投屏图标，在系统列表中选择视频设备。Mac 可在控制中心连接 AirPlay 屏幕并选择「扩展显示器」。声音跟随系统输出设备。
- **无线投屏** — 连接DLNA设备，即可投放画面到支持投屏的大屏，无线体验也很舒服
- **队列管理** — 支持点歌、顶歌、删除等操作，该有的都有

## 下载与运行

Windows 用户可以从 [Releases](https://github.com/FMPeach/Kirakara-App/releases/latest) 下载便携包，解压后双击 `kirakara_app.exe`。

## 从源码构建

准备好[开发环境](docs/开发环境.md)，按[参与指南](CONTRIBUTING.md)配置 Show 宿主库，再选择目标平台查看构建步骤：

[Windows x64](CONTRIBUTING.md#windows) · [Android arm64-v8a](CONTRIBUTING.md#android) · [macOS Apple Silicon](CONTRIBUTING.md#macos)

## Todo

- [x] 大屏显示报幕、二维码等Overlay
- [x] 预览窗口显示时间和二维码等信息
- [ ] 单屏模式下预览窗口可全屏
- [ ] 快进、快退等点歌细节功能
- [ ] Cast端音画同步调节
- [x] 点歌历史功能
- [x] 更美观的界面

## LICENSE

Kirakara-App 自有源代码采用 [MIT License](LICENSE)；
Flutter Engine 补丁、预编译 Engine 和第三方组件仍适用其各自上游许可证，见[第三方许可证说明](THIRD_PARTY_NOTICES.md)。
