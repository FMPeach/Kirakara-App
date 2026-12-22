# GitHub 组合打包测试

打包工作流生成 Windows 便携包、Android APK 和 Apple Silicon Mac 应用包。默认使用 `main`，也可以在 `Actions-Test` 上测试。产物可在 Actions 页面下载，GitHub Release 由维护者手动发布。

```text
同一次 Show 构建
├─ Windows DLL + 纯K助手 → flutterw.cmd → Windows 便携 ZIP
├─ Android so           → flutterw.sh  → Android arm64 APK
└─ macOS dylib          → flutterw.sh  → macOS 应用 DMG
```

## 先准备两份依赖

分别在 Show 和纯K助手的 main 修改 `config/actions-build.json` 中的 `request` 并推送，或在 Actions 中点击 **Run workflow**。纯K助手修改 `config/package.json` 后推送也会自动构建。普通代码提交不会自动构建；请求值不用改回，每次使用一个新值即可。

等两边成功，再修改 App 的同名请求文件并推送。App 自己不会拉取 Show/助手源码，不会代替它们编译。

App 默认选择配置分支上最近一次成功的构建。手动运行时可用 `show_run_id` 指定三个平台共用的 Show 构建编号。如果只重跑过失败的任务，各平台会按附件实际生成的轮次校验。`helper_run_id` 只用于 Windows。

## 选择哪次 Show 和助手构建

修改 `config/actions-dependencies.json`：

- `repository`、`branch`：产物所属仓库和分支。
- `workflow`：对应的工作流文件名。
- `show.targets`：各平台的附件名和库文件名。Windows 默认选择 `windows-x64`。
- `helper.artifact`：助手的附件名。默认使用 `*-windows-x64` 匹配带版本的文件名，需要恰好匹配一份附件。
- `releaseFallback.asset`：只用于纯K助手。最新 Actions 构件缺失或过期时，从最新一份含有匹配资产的非草稿 Release 取包。
- `runId`：填成功的 Actions 构建编号可以固定版本；`null` 使用指定分支最近一次成功构建。

App 在分配 Windows runner 前一次性确定依赖。Show 始终严格使用选定的 Actions 构件；纯K助手优先使用最新 Actions 构件，仅当它不存在或已经过期时才退到 Helper 仓库的 Release。显式填写 `runId` 时不会退回 Release，失败构建、分支不符、PR 构建和身份或哈希不符也不会被兜底掩盖。

Actions 构件仍按工作流设置保留 7 天，便于查看单次构建；Helper Release 资产不会按这个期限自动过期。Release ZIP 的大小和 GitHub SHA-256 会在解压前核对，解压后仍执行原有组件清单、文件哈希、入口和 x64 检查。Show 的选择和下载方式没有改变。

跨仓库 Actions 构件和 Release 资产下载需要令牌。公开依赖先使用工作流自带 `GITHUB_TOKEN`；如受访问规则限制或依赖仍为私有仓库，在 App Actions secrets 中配置 `DEPENDENCY_ARTIFACTS_TOKEN`，仅授权两个依赖仓库的 Actions 与 Release 读取权限。不要把令牌或本机 SSH 密钥写进配置文件。

## 单独选取 Android 或 macOS 的 Show 附件

本地开发可以[直接指定库文件](../CONTRIBUTING.md#配置-show-宿主库)。需要按 Actions 构建编号核对附件时，在设置了 `GH_TOKEN` 的 PowerShell 中运行：

```powershell
$target = 'android-arm64-v8a'  # Apple Silicon 用 macos-arm64
node tool/ci/resolve-dependencies.mjs --target $target
```

从命令输出的构建链接下载指定附件，解压到 `build/prebuilt/$target`，然后在同一个终端执行：

```powershell
./tool/ci/verify-components.ps1 -Target $target -ShowDirectory "build/prebuilt/$target" -SelectionPath build/actions-test/dependencies.json
```

校验通过后，脚本会把对应的库文件路径写入当前进程的环境变量，接着运行该平台的 Flutter 构建命令即可。这两个平台只需要 Show。

## Windows 云端构建需要的运行包

本机 `.kfe` 不会上传或复制到 GitHub。正式云端构建要求以下锁文件已填写现有、已验证预编译包的 HTTPS 地址、哈希和大小：

- `native/prebuilt.lock.json` 的 `imeRuntime`。
- `third_party/data.lock.json` 的 `zinniaTomoe.binaryPackage` 和 `rime.dataPackage`。

仓库已配置这三份现成运行包，和 Flutter Engine 一起存放在已有的 `Flutter-engine-mod` 依赖 Release 中，不代表 App 正式发版。以后如缺少地址或校验值，干净云端构建会在 Linux 准备阶段给出缺项清单，不分配 Windows 构建任务，不临时从源码构建输入法。

App 使用带 VS 2026 的 Windows runner，当前默认使用 MSVC 19.52。预编译 Zinnia 静态库支持 19.51（至少 19.51.36243.0）和 19.52 的 x64 工具链；生产工具链的精确版本和产物哈希保留在锁文件中。

## 下载构建产物

Android 产物为 `Kirakara-<版本>-android-arm64-v8a.apk`，适用于 Android 10 及以上的 arm64 设备。当前 Release 构建使用调试签名，适合测试。不同构建的签名可能不同，安装前请留意能否覆盖升级。

打开 `Kirakara-<版本>-macos-arm64.dmg`，将左侧的 Kirakara 拖到右侧的「应用程序」文件夹，复制完成后推出磁盘映像。CI 会检查架构、动态库依赖、签名和 Show 的加载路径，并校验磁盘映像。应用使用临时签名，仅供开发验证。

Windows 便携 ZIP 使用应用版本命名，例如 `Kirakara-v0.1-Beta-windows-x64.zip`。下载后解压一次即可看到根目录的 `kirakara_app.exe`、DLL、`data/` 和 `tools/`。校验值与依赖来源见 Actions 日志和摘要。

本地 `tool/package_windows.ps1` 生成的也是同一种根目录结构。以后正式 Release 直接上传这份 ZIP 原文件，不使用「下载全部 Actions 附件」得到的汇总包。目前测试流程不创建标签、Release 或预发行版。

在 `main` 或 `Actions-Test` 修改 `config/package.json` 的 `version` 也会触发三端打包。仅修改应用名称或开发者时跳过打包。

本地逻辑回归：

```powershell
node --test tool/ci/actions.test.mjs
```

也可以消费两边已生成的附件目录，在本机完整组合打包：

```powershell
.\tool\ci\package-local-artifacts.ps1 -ShowDirectory <Show附件目录> -HelperDirectory <助手附件目录>
```

这个入口不编译两份依赖，只校验和打包。本机已有 `.kfe` 可以继续复用，因此它不能替代云端干净环境的验收。

Windows 本地开发仍使用 `flutterw` 和 `config/kirakara.local.json`。
