<img src="scripts/filetrans.svg" width="64" alt="">

# FileTrans

[English](README.md) | **简体中文**

在 Android、Windows 和 Linux 设备之间通过局域网直传文件和文件夹，支持一次性口令、加密传输和断点续传。

## 下载与安装 · v0.2.2 公开测试版

| 平台 | 直接下载 | 安装或启动 |
| --- | --- | --- |
| Windows 10/11 x64 | [下载 ZIP](https://github.com/LazyCharles07/FileTrans/releases/download/v0.2.2/FileTrans-windows-x86_64.zip) | 完整解压后运行 `filetrans.exe` |
| Android 10 及以上，arm64 或 x86_64 | [下载 APK](https://github.com/LazyCharles07/FileTrans/releases/download/v0.2.2/FileTrans-test.apk) | 在手机或平板上用文件管理器打开安装，无需 USB 调试 |
| Ubuntu x86_64 | [下载 DEB](https://github.com/LazyCharles07/FileTrans/releases/download/v0.2.2/FileTrans-amd64.deb) | 在下载目录执行 `sudo apt install ./FileTrans-amd64.deb` |
| 其他 Linux x86_64，需 GTK 3 | [下载 TAR.GZ](https://github.com/LazyCharles07/FileTrans/releases/download/v0.2.2/FileTrans-linux-x86_64.tar.gz) | 完整解压后运行 `filetrans` |

[发布说明](https://github.com/LazyCharles07/FileTrans/releases/tag/v0.2.2) · [SHA-256 校验文件](https://github.com/LazyCharles07/FileTrans/releases/download/v0.2.2/SHA256SUMS.txt) · [所有版本](https://github.com/LazyCharles07/FileTrans/releases)

应用界面使用简体中文。英文文档中的按钮和菜单名称为对应译文。

请在两端的「设置」底部核对版本。真机存储、后台传输和安全评审仍待完成，请先用非敏感样本验证。

**Android 升级前请备份数据。** 覆盖安装需要相同签名，不同电脑或不同 CI 运行生成的测试签名可能不同。请保留原安装，升级前先阅读[存储说明](docs/android-storage.zh-CN.md)。

[Windows 构建与试用](docs/setup-windows.zh-CN.md) · [Ubuntu 构建与安装](docs/setup-ubuntu.zh-CN.md) · [Android 存储与升级](docs/android-storage.zh-CN.md) · [协议与测试记录](docs/validation.zh-CN.md)

## 使用流程

1. 双端连接同一 IPv4 局域网，打开通道。多网卡时选用双方互通的接口。默认关闭，重启后仍需手动开启。
2. 选择文件或文件夹。Windows 和 Linux 支持拖到设备卡片，Android 使用加号选择系统文件或文件夹直接读取，也可通过系统分享。若自动发现失效，可输入对方界面显示的 IP 和端口。
3. 发送端设置 6 至 64 位英文字母或数字的一次性口令，通过另一个可信渠道交给接收方。推荐使用随机长口令，避免重复使用。
4. 接收端核对请求来源，输入口令，查看文件和总大小，再确认接收。发现列表中的设备名称未经过认证。拒绝不认识的请求。
5. 在队列查看进度、暂停或取消。历史记录里可以重新发送或续传。重新选择目标并设置新口令，接收方确认相同保存位置。若某台机器重新打开通道，端口可能改变。
6. 接收完成后，Windows 和 Linux 可从历史记录打开输出目录，Android 默认直接保存，历史记录中可打开文件或目录。清理未完成的数据会放弃对应进度。

## 文件浏览

- 桌面端宽窗口的左栏显示系统中已有的常用目录，Windows 还会列出盘符。双击文件夹或点击行尾箭头进入，点击路径中的上级目录返回。切换目录会清空当前选择。
- 点击列表表头按名称、修改时间或大小排序，再点一次切换顺序。文件夹始终排在文件前。窄屏和网格视图可在右上角的加号菜单中排序。
- 鼠标悬停时可勾选，支持 Ctrl 多选、Shift 连选。搜索只筛选当前目录，已选项会保留。点击底部“已选择 N 项”可核对路径并移除不想发送的项目，点击“完成”保存选择，原文件保持不变。
- 文件区获得焦点后，用 Ctrl+F 搜索、F5 刷新、Ctrl+A 全选、退格键返回上一级。Esc 先关闭搜索，再按可取消选择。

## 构建

安装包由 [Windows 脚本](scripts/build-windows.ps1)或 [Linux 脚本](scripts/build.sh)生成到 `dist/`。也可在 [GitHub Actions](https://github.com/LazyCharles07/FileTrans/actions/workflows/build.yml) 中选择构建成功的运行记录，下载对应的产物并解压。

Windows x64 请按 [Windows 指南](docs/setup-windows.zh-CN.md)准备 Flutter、Rust MSVC 和 Visual Studio C++ 工具链，在 PowerShell 运行 `.\scripts\build-windows.ps1`。

Linux 和 Android 推荐使用 Ubuntu 24.04 x86_64、Flutter 3.35.7、Rust stable 和 Python 3.11 以上。Android 构建另需 JDK 17。首次构建需要可访问依赖源。完整步骤见[Ubuntu 指南](docs/setup-ubuntu.zh-CN.md)和 [CI 配置](.github/workflows/build.yml)。

```bash
git clone https://github.com/LazyCharles07/FileTrans.git
cd FileTrans
```

安装 [Flutter SDK](https://docs.flutter.dev/install) 和 [Rust 工具链](https://rustup.rs/) 后，确认 flutter、dart、cargo 和 rustc 在 PATH 中。安装 Linux 构建依赖和桥接生成器。

```bash
sudo apt-get install clang cmake ninja-build pkg-config libgtk-3-dev libstdc++-12-dev
cargo install cargo-expand --locked
cargo install flutter_rust_bridge_codegen --version 2.11.1 --locked
scripts/build.sh linux
app/build/linux/x64/release/bundle/filetrans
```

生成 Android APK 还需 [Android SDK](https://developer.android.com/tools/sdkmanager) 和 NDK，使用 Android SDK 自带的 sdkmanager 安装对应组件。确保 ANDROID_HOME 指向 SDK。以下以 Linux 主机为例。

```bash
sdkmanager 'platform-tools' 'platforms;android-36' 'build-tools;35.0.0' 'ndk;27.0.12077973'
export ANDROID_NDK_HOME="$ANDROID_HOME/ndk/27.0.12077973"
rustup target add aarch64-linux-android x86_64-linux-android
cargo install cargo-ndk --version 4.1.2 --locked
scripts/build.sh android
```

| 命令 | 作用 |
| --- | --- |
| `python3 scripts/check.py` | 离线核对跨平台接口、配置和 SQLite 查询 |
| `cargo test --manifest-path core/Cargo.toml` | 独立 Rust 测试，包括真实回环 TCP 连接 |
| `scripts/build.sh check` | 同时检查 Android 和 Linux 开发依赖 |
| `scripts/build.sh test` | 生成平台目录与桥接，运行 Rust 测试、Flutter 分析和界面测试 |
| `scripts/build.sh linux` | Linux 可执行目录和压缩包 |
| `scripts/build.sh deb` | Linux 压缩包与 deb |
| `scripts/package-deb.sh` | 仅将已有的 Linux 发布目录打包为 deb，不重新编译 |
| `scripts/build.sh appimage` | Linux 压缩包与 AppImage，另需 appimagetool |
| `scripts/build.sh android` | Android 10 及以上的 arm64、x86_64 测试 APK |
| `scripts/install-android.sh` | 查看 APK 路径和 SHA-256，加 `--share` 可开启 10 分钟的局域网 HTTP 下载 |
| `scripts/build.sh all` | 生成 Linux 和 Android 目标 |
| `.\scripts\build-windows.ps1` | Windows x64 可执行目录和 ZIP |

分发文件写入 `dist/`。测试 APK 使用 Flutter 模板默认签名，正式分发前需要独立的发布密钥和签名配置。Linux 包依赖系统 GTK 3。请在计划支持的最早发行版上构建并测试兼容性。

## 项目结构

| 目录 | 内容 |
| --- | --- |
| [app/](app/) | Flutter 文件浏览、设备列表、任务队列和界面测试 |
| [core/](core/) | Rust 设备发现、口令认证、分块传输、校验和断点恢复 |
| [android/](android/) | Kotlin 系统文件选择、共享存储、分享和后台任务 |
| [scripts/](scripts/) | 构建、离线检查、桌面端打包和 APK 分享工具 |
| [docs/](docs/) | 安装指南、存储行为、协议与测试记录 |

构建脚本从 Flutter 模板生成 `app/android/`、`app/linux/` 和 `app/windows/`，从顶层 `android/` 同步自定义代码，并生成 Rust 与 Dart 的桥接文件。请修改顶层平台源文件。仓库保留 `core/Cargo.lock` 和 `app/pubspec.lock` 以复现依赖版本。

## 实现范围

- 当前只允许所选 IPv4 接口的同网段私有或链路本地地址。发现使用 mDNS，手动连接也要验证口令。网络启用了客户端隔离时，手动地址无法解决互通问题。
- 单个任务最多 100,000 个文件和目录，清单不超过 32 MiB。忽略符号链接和设备文件。顶层同名项目需分批发送。文件清单包含内容摘要，全部内容和保存路径匹配时才能复用临时目录。任一源文件变化会创建新的接收批次。
- Windows、Linux 和应用内接收以独立的 FileTrans 子目录发布整批文件，避免覆盖已有文件。暂未加入逐文件跳过或覆盖选项。接收端需要支持随机写入与无覆盖重命名的文件系统。
- Android 的自动模式将单文件保存到 `Download/FileTrans`，多文件或文件夹保存在授权位置。也可手动选择应用内接收。兼容发送会按确认创建临时副本，旧版文件在设置的存储管理中单独处理。
- 暂停、断网或关闭通道后均需重新发起和验证。历史页显示最近 200 项。0.2.2 起，已完成记录显示本次传输量、传输用时和均速。均速只计算本次传送的分块，不含口令确认、扫描、续传前的本地检查和最终复验。发送前会预读文件，接收结束后会整文件复验。大文件耗时应同时考虑这两段磁盘读写。
- 尚未完成独立安全审计、跨平台真机联调和性能测量。协议及验收细节见 [开发与测试记录](docs/validation.zh-CN.md)。
