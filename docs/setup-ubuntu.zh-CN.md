# FileTrans 从安装依赖到双端互传

[English](setup-ubuntu.md) | **简体中文** · [返回首页](../README.zh-CN.md)

适用于 Ubuntu 24.04 x86_64、Bash 和 Android 10 及以上的 64 位设备。文中的通过条件用于复测，实测进展见[验收记录](validation.zh-CN.md)。

**已有 APK 时直接看第 7 节。** 手机和平板都使用同一份安装包。只有从源码编译时，才需要在电脑上准备第 5–6 节的 Android 工具链。

| 目标 | 需要完成的步骤 | 通过标志 |
| --- | --- | --- |
| 先验证核心 | 1–2 | Rust 单元测试和回环测试全部通过 |
| 在电脑上打开软件 | 3–4 | 主窗口启动，默认显示通道已关闭 |
| 手机或平板安装 | 7 | 在设备上点开 APK 完成安装，应用能启动 |
| 验证实际可用性 | 8–9 | 双向文件一致，关停、恢复和锁屏行为符合预期 |
| 测速及分发 | 10–11 | 获得实测结果，检查分发包 |

请使用能下载依赖并允许本机回环连接的环境。只在系统包安装等明确标注的位置使用 sudo。

## 1. 确认目录并安装 Ubuntu 依赖

以下示例假设项目位于 `$HOME/FileTrans`。首次获取源码时，先安装 Git，再克隆项目。已有源码可跳过此代码块，并按实际路径调整后续的 `cd` 命令。

```bash
sudo apt-get update
sudo apt-get install -y git ca-certificates
git clone https://github.com/LazyCharles07/FileTrans.git "$HOME/FileTrans"
```

后续命令默认从项目根目录执行。建议逐个代码块执行，保留第一次出错时的完整日志。

```bash
cd "$HOME/FileTrans"
pwd
ls scripts/build.sh core/Cargo.toml app/pubspec.yaml
uname -m
python3 --version
df -h . "$HOME"
mkdir -p .tools/logs
set -o pipefail
```

期望架构为 `x86_64`。Ubuntu 24.04 自带的 Python 3.12 可直接运行检查脚本。若迁移到 Ubuntu 22.04，默认的 Python 3.10 缺少 tomllib，需要用 3.11 或以上版本执行 `scripts/check.py`。

```bash
sudo apt-get update
sudo apt-get install -y \
  ca-certificates curl git unzip xz-utils zip file build-essential \
  clang libclang-dev cmake ninja-build pkg-config libgtk-3-dev \
  libstdc++-12-dev libssl-dev libglu1-mesa python3 zenity xdg-utils
pkg-config --modversion gtk+-3.0
python3 scripts/check.py
```

GTK 应输出 3.x 版本号。离线检查应报告 16 个命令、14 个 Android 调用、14 个状态、10 条核心 SQLite 查询及 6 个 Android 存储操作。它能检查接口拼写、数据库语句和部分配置，编译与网络通信由后续步骤验证。

若想先确认网络，执行以下检查。任何一行失败，都应先根据错误排查 DNS、证书或代理。

```bash
for url in https://static.rust-lang.org/dist/channel-rust-stable.toml \
  https://index.crates.io/config.json https://github.com/flutter/flutter \
  https://storage.googleapis.com/flutter_infra_release/releases/releases_linux.json \
  https://pub.dev https://dl.google.com/android/repository/repository2-1.xml
do
  curl -fsSL --max-time 20 -o /dev/null -w '%{http_code} %{url_effective}\n' "$url"
done
python3 - <<'PY'
import socket
with socket.socket() as server:
    server.bind(("127.0.0.1", 0))
    server.listen()
    print("回环监听成功", server.getsockname())
PY
```

## 2. 安装 Rust 并单独验证传输核心

如果已有 rustup，跳过下面两行安装命令。安装程序来自 [Rust 官方安装页](https://rust-lang.org/tools/install/)，选择默认 stable 工具链。

```bash
curl --proto '=https' --tlsv1.2 -fsSL https://sh.rustup.rs -o .tools/rustup-init.sh
sh .tools/rustup-init.sh --default-toolchain stable
```

```bash
source "$HOME/.cargo/env"
rustup toolchain install stable
export RUSTUP_TOOLCHAIN=stable
rustc --version
cargo --version
cargo test --manifest-path core/Cargo.toml -- --nocapture 2>&1 | tee .tools/logs/core.log
```

所有 Rust 测试都应通过，包括 TCP 回环测试。若后面还有一组 0 个文档测试，属于正常情况。先验证这一步可以把核心编译错误与 Flutter、Gradle 的问题分开。

| 测试名 | 验证内容 |
| --- | --- |
| `tls13_in_memory` | 内存中建立 TLS 1.3 连接并核对两端通道绑定值 |
| `both_proofs_are_required` | 正确口令成功，错误口令和不同连接绑定失败 |
| `loopback_transfer` | 本机两个引擎通过真实 TCP、TLS 传输并核对内容 |
| `restart_rechecks_existing_parts` | 数据库重开后重新校验分块，只补缺失内容 |
| `reject_unsafe_names_and_links` | 拒绝非法路径和临时目录符号链接 |
| `partial_cleanup_is_scoped_to_one_ledger_entry` | 清理未完成数据时保留其他文件 |
| `close_during_auth_stops_listener_and_never_writes_files` | 验证期间关闭监听，目标文件不落盘 |
| `queue_reorders_and_cancel_releases_turn` | 队列调整与取消 |

单独复现回环测试时可开启 Rust 错误堆栈。

```bash
RUST_BACKTRACE=1 cargo test --manifest-path core/Cargo.toml loopback_transfer -- --nocapture
```

## 3. 安装指定版本的 Flutter 和桥接生成器

项目与 CI 使用 **Flutter 3.35.7**。已有同版本 SDK 可以跳过克隆，按实际路径调整 FLUTTER_ROOT。Flutter 已包含 Dart。避免对这个 SDK 执行 flutter upgrade，以免生成的模板变化。

```bash
mkdir -p "$HOME/develop"
git clone --depth 1 --branch 3.35.7 https://github.com/flutter/flutter.git "$HOME/develop/flutter-3.35.7"
```

把环境变量保存在项目的 .tools 目录，避免全局切换 Java 或 Flutter。以下命令会写入项目专用的环境文件。若已自定义该文件，请保留自己的路径。

```bash
cat > .tools/env-linux.sh <<'ENV'
export RUSTUP_TOOLCHAIN=stable
export FLUTTER_ROOT="$HOME/develop/flutter-3.35.7"
export PATH="$FLUTTER_ROOT/bin:$HOME/.cargo/bin:$PATH"
ENV
source .tools/env-linux.sh
flutter --version
dart --version
flutter config --enable-linux-desktop
flutter precache --linux
flutter doctor -v
flutter devices
```

在图形桌面会话中，Linux toolchain 应正常，设备列表应包含 Linux。暂时没有 Android SDK、Android Studio 或 Chrome 可以继续构建 Linux。安装要求可对照 [Flutter 的 Linux 开发指南](https://docs.flutter.dev/platform-integration/linux/setup) 和 [SDK 归档](https://docs.flutter.dev/install/archive)。

```bash
cargo install cargo-expand --locked
cargo install flutter_rust_bridge_codegen --version 2.11.1 --locked
cargo expand --version
flutter_rust_bridge_codegen --version
```

生成器、app/pubspec.yaml 和 core/Cargo.toml 中的 flutter_rust_bridge 必须匹配 2.11.1。安装 Cargo 工具本身需要编译，请等命令正常退出。

**以后新开终端**，在进入 Android 阶段之前执行以下三行。

```bash
cd "$HOME/FileTrans"
source .tools/env-linux.sh
set -o pipefail
```

## 4. 生成平台工程、测试并启动 Linux

```bash
scripts/build.sh test 2>&1 | tee .tools/logs/test.log
```

脚本会创建 app/linux 和 app/android，同步顶层 android 目录里的 Kotlin 和清单文件，解析 Dart 依赖，生成桥接，执行 Rust 测试、Flutter 分析以及 Flutter 测试。测试覆盖模型、存储、接收目录授权、任务恢复及多种窗口宽度。首次生成前直接运行 flutter test 可能报找不到 generated 文件。

若这一步失败，先检查日志中最早的错误。桥接正常生成后，可分别执行以下命令定位问题。

```bash
ls core/src/frb_generated.rs app/lib/generated/api.dart app/lib/generated/frb_generated.dart
(cd app && flutter analyze --no-fatal-infos)
(cd app && flutter test --reporter expanded)
```

构建 Linux 发布目录。脚本会重复执行前面的测试，日常构建可以直接运行 linux 目标。

```bash
scripts/build.sh linux 2>&1 | tee .tools/logs/linux.log
```

```bash
BUNDLE="$PWD/app/build/linux/x64/release/bundle"
ls -lh "$BUNDLE/filetrans" "$BUNDLE/lib/libfiletrans_core.so" dist/FileTrans-linux-x86_64.tar.gz
ldd "$BUNDLE/lib/libfiletrans_core.so"
"$BUNDLE/filetrans" 2>&1 | tee .tools/logs/desktop.log
```

确认窗口能打开，默认通道关闭，文件列表可以切换视图，能访问任务、历史和设置。开启后记录界面显示的 IPv4 地址与端口，再关闭验证状态。启动命令会占用此终端，可另开终端继续。

保留整个 bundle 目录。程序从可执行文件旁边的 lib 目录加载 Rust 动态库，单独复制 filetrans 或直接 flutter run 可能缺库。仅验证 Linux 时无需运行 `scripts/build.sh check`，它也检查 Android 依赖。

## 5. 安装 JDK、Android 命令行工具与 NDK

电脑上已有的其他 JDK 可以保留。下面用 JDK 17 对齐项目 CI，Android 端可完全通过命令行构建。版本取自 [Flutter 3.35.7 的 Android 配置](https://github.com/flutter/flutter/blob/3.35.7/packages/flutter_tools/lib/src/android/gradle_utils.dart) 和本项目工作流。

```bash
sudo apt-get install -y openjdk-17-jdk
cat > .tools/env-android.sh <<'ENV'
source "$(dirname "${BASH_SOURCE[0]}")/env-linux.sh"
export JAVA_HOME=/usr/lib/jvm/java-17-openjdk-amd64
export ANDROID_HOME="$HOME/Android/Sdk"
export ANDROID_NDK_HOME="$ANDROID_HOME/ndk/27.0.12077973"
export PATH="$JAVA_HOME/bin:$ANDROID_HOME/cmdline-tools/latest/bin:$ANDROID_HOME/platform-tools:$PATH"
ENV
source .tools/env-android.sh
java -version
javac -version
```

如果已安装 Android Studio，请先在 SDK Manager 核对 Android SDK Location，按实际值修改 ANDROID_HOME。若已有可用的 sdkmanager，直接跳到安装组件。

1. 打开 [Android 官方下载页](https://developer.android.com/studio#command-tools)，在 Command line tools only 中选择 Linux ZIP。
2. 将文件保存为 `$HOME/Downloads/commandlinetools-linux.zip`。如果使用了其他位置或原始文件名，修改下面的 ZIP 变量。
3. 先计算摘要，与下载页列出的 SHA-256 核对一致后再解压。

```bash
ZIP="$HOME/Downloads/commandlinetools-linux.zip"
sha256sum "$ZIP"
```

```bash
(
  set -eu
  dest="$ANDROID_HOME/cmdline-tools/latest"
  if [ -e "$dest" ]; then
    echo "已存在 $dest，请检查其 bin/sdkmanager，跳过自动解压"
    exit 1
  fi
  stage=$(mktemp -d)
  unzip -q "$ZIP" -d "$stage"
  test -x "$stage/cmdline-tools/bin/sdkmanager"
  mkdir -p "$ANDROID_HOME/cmdline-tools"
  mv "$stage/cmdline-tools" "$dest"
  rmdir "$stage"
)
sdkmanager --version
```

正确位置是 `$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager`。若中间多了一层 cmdline-tools，请根据 [sdkmanager 官方说明](https://developer.android.com/tools/sdkmanager) 调整目录。

安装组件时逐项阅读许可。若本机其他 Flutter 项目使用不同 JDK 或 SDK，注意 flutter config 会持久保存当前用户的 Flutter 配置，可先运行 `flutter config --list` 记录旧值。

```bash
sdkmanager --sdk_root="$ANDROID_HOME" --licenses
sdkmanager --sdk_root="$ANDROID_HOME" --install \
  'platform-tools' 'platforms;android-36' 'build-tools;35.0.0' 'ndk;27.0.12077973'
flutter config --android-sdk "$ANDROID_HOME"
flutter config --jdk-dir "$JAVA_HOME"
flutter precache --android
rustup target add aarch64-linux-android x86_64-linux-android
cargo install cargo-ndk --version 4.1.2 --locked
```

校验安装。minSdk 29 对应 Android 10，编译 SDK 为 36，两者用途不同。项目只构建 arm64-v8a 和 x86_64。

```bash
cargo ndk --version
rustup target list --installed
ls "$ANDROID_HOME/platforms/android-36/android.jar"
ls "$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/linux-x86_64/bin/clang"
scripts/build.sh check
```

确认 Flutter doctor 识别 Android toolchain、正确的 SDK 路径和 JDK。若提示许可未完成，再运行 `flutter doctor --android-licenses`。以后新开终端只需执行以下命令即可同时加载两端环境。

```bash
cd "$HOME/FileTrans"
source .tools/env-android.sh
set -o pipefail
```

## 6. 编译 APK 并检查内容

```bash
scripts/build.sh android 2>&1 | tee .tools/logs/android.log
```

先运行 Cargo 的 NDK 交叉编译，再由 Gradle 打包。编译时手机无需连接。首次运行会下载 Gradle 与 Maven 依赖。脚本正常退出后，核对测试 APK 及两份动态库。

```bash
ls -lh dist/FileTrans-test.apk
unzip -Z1 dist/FileTrans-test.apk | grep -E '^lib/(arm64-v8a|x86_64)/libfiletrans_core\.so$'
"$ANDROID_HOME/build-tools/35.0.0/apksigner" verify --verbose dist/FileTrans-test.apk
```

应出现两条库路径，签名检查应成功。此 APK 使用模板的测试签名，只供本地试用。换电脑签名可能不同，发布前需单独配置发行密钥。

## 7. 在手机或平板上安装 APK

使用电脑上的 `dist/FileTrans-test.apk`。适用于 Android 10 及以上、支持 `arm64-v8a` 或 `x86_64` 的系统。已有安装包可直接复制并安装，无需开启开发者选项或 USB 调试。

1. 将 APK 复制到设备的“下载”目录，用文件管理器点开，或使用下方临时下载功能。
2. 核对应用名称为 FileTrans，点击“安装”。如果系统要求授权，仅对打开该包的文件管理器或浏览器允许安装，安装完成后可关闭该权限。参见 [Android 官方安装说明](https://developer.android.com/distribute/marketing-tools/alternative-distribution?hl=zh-cn#unknown-sources)。如设备策略限制安装，请联系设备管理员。
3. 打开应用，确认主页显示“通道已关闭”。允许通知后便于查看后台传输进度。两端连入同一局域网，按第 8 节测试。
4. 后续升级时，在设备上打开同一签名的新 APK，按提示更新。请勿直接卸载，卸载会清除应用内文件和续传记录。安装失败时记录系统提示、手机型号和 Android 版本，截图前遮盖个人信息。

### 可选的局域网下载

在可信家庭网络上，让手机与电脑连接同一 IPv4 子网，在电脑终端执行以下命令。

```bash
cd "$HOME/FileTrans"
./scripts/install-android.sh --share
```

多网卡时选择和手机同网段的网卡。用手机相机扫描终端二维码，或在浏览器输入终端显示的完整地址。二维码由电脑本地的 OpenCV 生成，未安装对应 Python 模块时仍可使用地址。

该命令只临时提供当前 APK 的副本，不列出其他文件。下载使用未加密的 HTTP，链接含随机路径，请勿转发。下载完成后按 Ctrl+C 停止，或等待 10 分钟自动关闭。不要在公共网络使用。若网络隔离、浏览器或防火墙阻止下载，可改用蓝牙等方式复制原始 APK。仅运行 `./scripts/install-android.sh` 可查看文件路径和 SHA-256，不开启分享。

## 8. 双向互传与文件一致性

先用不含隐私的样本。电脑可通过网线接路由器，手机连同一局域网 Wi-Fi。当前双方都要位于所选接口的同一私有 IPv4 子网，避免访客 Wi-Fi 和客户端隔离。首次测试优先用普通家庭局域网。

### 制作样本

以下脚本只在新建的随机目录中写入数据。保存输出路径，后续比对命令在同一个终端执行。样本特意使用中文名和空格来验证 Unicode 路径。8 MiB 加 37 字节用于覆盖两个完整分块及一个不足 4 MiB 的尾块。

```bash
CASE=$(mktemp -d "$HOME/FileTrans-test-XXXXXXXX")
mkdir -p "$CASE/样本/空目录" "$CASE/样本/子目录" "$CASE/返回"
printf 'FileTrans 中文与空格测试\n' > "$CASE/样本/子目录/hello world.txt"
touch "$CASE/样本/零字节.bin"
head -c 8388645 /dev/urandom > "$CASE/样本/payload.bin"
(cd "$CASE/样本" && sha256sum payload.bin 零字节.bin '子目录/hello world.txt') > "$CASE/expected.sha256"
echo "$CASE"
cat "$CASE/expected.sha256"
```

### 电脑发到手机

先从两端「设置」底部核对版本 0.2.2。若电脑仍在运行旧程序，先退出再从新版 bundle 启动。首次排查可先单独发送 `样本/子目录/hello world.txt`，核对手机下载目录。再发整个目录，打开手机系统选择器，选好自定义文件夹回到应用，等待 5 秒，确认电脑仍在等待，然后点「确认接收」。再测试从选择器取消并重选。若提示目录失败，保留当前请求，按提示重新授权或改选「应用内接收」，再确认。

1. 双方开启通道，有多个网络接口时选择路由器所在网段。先确认能自动发现设备。若没有自动发现，记录后再用手动地址测试，两种结果分开记录。
2. 在电脑进入上面输出的测试目录，勾选整个「样本」文件夹。拖到手机设备卡片，或点击「发送文件」选择设备。
3. 设置一次性口令，当前支持 6–64 位英文字母或数字。手机在输入口令前应只显示请求来源。双方完成验证后，手机再核对清单并确认接收。输入口令限时 120 秒。收到清单后有 10 分钟确认和重选接收位置。
4. 点「选择文件夹」，在系统选择器中创建或选中 `Documents/FileTrans` 并授权。返回后点「确认接收」。等两端显示「已完成」，在系统文件管理器中直接检查 `Documents/FileTrans/样本` 的中文名、空目录和零字节文件。再单独发送一个文件，检查 `Download/FileTrans`。详见[存储验收](android-storage.zh-CN.md)。

### 手机发回电脑

1. 手机点右上角加号，选择「选择文件夹」，在系统选择器中选中刚收到的「样本」文件夹。点底部「已选择」核对清单。
2. 选择电脑或手动输入电脑当前显示的 IP 和端口，设一个新口令。电脑验证后把接收位置设为上面的「返回」文件夹。
3. 在电脑执行以下命令。它假定「返回」里只有刚刚收到的一批。如已多次传输，请手动将 RECEIVED 设为对应批次里「样本」的完整路径。

```bash
RECEIVED=$(find "$CASE/返回" -mindepth 2 -maxdepth 2 -type d -name '样本' -print -quit)
(
  set -eu
  test -n "$RECEIVED" || { echo "没有找到返回的样本目录"; exit 1; }
  cd "$RECEIVED"
  sha256sum --check "$CASE/expected.sha256"
  test -d '空目录' || { echo '缺少空目录'; exit 1; }
  test ! -s '零字节.bin'
  diff -qr "$CASE/样本" "$RECEIVED"
  echo '文件内容和目录结构一致'
)
```

应有三个摘要检查成功，diff 无差异，最后出现「文件内容和目录结构一致」。如果查不到目录，先用历史记录里的「打开文件夹」核对实际路径。随后用系统分享、系统文件夹直读和手机到平板的方式分别再测一次。

## 9. 中断、重启、拒绝和锁屏

在电脑生成有真实内容的大文件。建议先用 256 MiB，手机空间充足时再扩大。使用随机数据可以避免全零文件掩盖稀疏文件续传问题。

```bash
dd if=/dev/urandom of="$CASE/resume.bin" bs=1M count=256 status=progress
sha256sum "$CASE/resume.bin"
```

- **验证拒绝**。故意输错一次口令，双方应显示失败，接收端不出现清单或最终文件。重新发起并正确输入，在清单阶段点拒绝，确认仍无最终文件。连续多次错误可能触发一分钟冷却。
- **关闭通道**。在发送方设置中将速度限制为 2 MiB/s。发送 resume.bin，等进度达到约 30% 后关闭任一端通道。双方应停止传输，不发布未完成文件。对端可能显示连接失败。本机历史页应保留任务。不要点「清理临时文件」。
- **重新验证并续传**。重新打开双方通道。发送方在历史记录点「重新连接并续传」，重新选择设备并输入新口令。接收方选择上次相同目录。检查进度完成本地校验后回到接近中断位置，允许一个或多个在途分块的差异。等进度完成，再把文件传回电脑核对 SHA-256。
- **跨重启**。重新开始一次大文件测试，中途关闭应用并重启设备，保留应用数据。重新打开后通道应默认关闭。重复以上步骤，确保能够再次恢复。临时目录与整批清单关联，文件、批次顺序或目标目录变化均可能导致新任务。
- **锁屏**。分别让 Android 作为发送端和接收端。双方确认后锁屏 60 秒，观察通知和电脑进度，再解锁检查完成状态。若系统停止任务，记录设备型号、Android 版本及电源策略，再单独检查续传。锁屏不中断和中断后可恢复是两项独立指标。
- **其他异常**。检查暂停、取消、队列移到队首、同名批次、空目录、文件读权限和目标空间不足。空间不足测试用受限测试目录，避免写满系统盘。结束时把发送限速改回「不限速」。

仅凭进度条不能证明实际节约的网络流量。可在无其他传输的条件下，于发送方 Linux 用 `ip -s link show dev 网卡名` 分别记录续传前后的 TX 字节数，与剩余文件大小进行量级对比。网卡统计包含其他应用和协议开销。

## 10. 测量速度

先把验证文件正确性放在性能之前。分别测上传和下载，尽量保持相同设备、路由器、摆放位置和 Wi-Fi 条件。如果没有在 Android 设备上安装可信的 iperf3 客户端，可以先记录应用速度，不给出基线百分比。

Linux 端可安装 iperf3。若安装时询问是否常驻启动，临时测试可选择否。下面假设电脑作为服务端，在可信测试网络使用电脑实际的局域网地址，单次测试结束自动退出。

```bash
sudo apt-get install -y iperf3
ip -br -4 addr
read -r -p '输入这台电脑实际的局域网 IPv4 地址 ' LAN_IP
iperf3 -s -1 -B "$LAN_IP"
```

在另一台设备的 iperf3 客户端使用电脑的地址。以下示例 IP 需替换，两个方向每次测试前都要在电脑重新启动一次上述服务端。图形客户端选择相同参数即可。

```bash
iperf3 -c 192.168.1.20 -t 20 -P 4
iperf3 -c 192.168.1.20 -t 20 -P 4 -R
```

第一条测另一台设备发到电脑，第二条测电脑发到另一台设备。每个方向测三次，取接收端汇总带宽的中位数。再用 FileTrans 测同方向 1 GiB 文件，分别计时扫描、数据传输、最终复验和总耗时。足够空闲空间下再扩展到更大文件及一万个小文件。

```bash
dd if=/dev/urandom of="$CASE/speed-1GiB.bin" bs=1M count=1024 status=progress
```

- 分块阶段有效 Mbps = 文件字节数 × 8 ÷ 传输秒数 ÷ 1,000,000。测速使用完整新任务，续传需要另算实际发送字节数。
- 基线利用率 = 分块阶段有效 Mbps ÷ iperf3 同方向 Mbps × 100%。应用显示的 MiB/s 乘 8.388608 才是 Mbps。
- 例如 1 GiB 传输用时 20 秒，约 429.5 Mbps。基线为 500 Mbps 时利用率约 85.9%。这是计算示例，85% 是项目目标，尚无实测结论。

| 设备与方向 | 文件大小 | 基线 Mbps | 扫描秒 | 传输秒 | 复验秒 | 总秒 | 利用率 | 摘要一致 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Linux → 手机 | | | | | | | | |
| 手机 → Linux | | | | | | | | |
| 手机 → 平板 | | | | | | | | |

## 11. 可选打包与故障定位

Linux 压缩包已经由 linux 目标生成。需要 deb 时执行以下命令，先查看包信息，不必立刻安装。

```bash
scripts/build.sh deb
dpkg-deb --info dist/FileTrans-amd64.deb
dpkg-deb --contents dist/FileTrans-amd64.deb | grep -E 'filetrans_core.so|/bin/filetrans'
```

需要 AppImage 时，从 [appimagetool 官方发布页](https://github.com/AppImage/appimagetool/releases) 下载 Linux x86_64 工具，核实来源后保存为下面的文件名。目标机器仍需 GTK 3。若要兼容 Ubuntu 22.04，建议在 22.04 构建并实测。

```bash
mkdir -p "$HOME/.local/bin"
install -m 755 "$HOME/Downloads/appimagetool-x86_64.AppImage" "$HOME/.local/bin/appimagetool"
export PATH="$HOME/.local/bin:$PATH"
appimagetool --version
scripts/build.sh appimage
```

| 症状 | 优先排查 |
| --- | --- |
| 找不到 cargo、flutter、sdkmanager | 新终端先进入项目根目录，再 source 对应环境文件。用 `type -a flutter cargo java sdkmanager` 核实优先级 |
| 域名解析失败、下载超时 | 回到第 1 步确认网络，再分别检查 Cargo、Pub、Git 和 Gradle 的代理配置。保留证书校验 |
| 回环测试报 Operation not permitted | 在允许本机 TCP 监听的终端重跑回环检查。仅有编译器不能解决网络权限问题 |
| 报模板不匹配或找不到 build.gradle.kts | 核对 Flutter 3.35.7 和首次创建日志。若旧模板已存在，先备份 app/android、app/linux 中的本地改动，再将它们移出 app，重新执行 test。保留顶层 android |
| 生成桥接时报 compute_mod_from_rust_path 和 prefix not found | 使用当前 app/flutter_rust_bridge.yaml。保留 rust_root，省略 rust_output，让生成器从规范化后的 crate 根目录推导输出路径，再运行构建脚本 |
| 找不到 libclang 或 GTK | 核对 libclang-dev、libgtk-3-dev、pkg-config 与 clang 是否安装 |
| 找不到生成的 Dart 文件 | 查看 test 日志中首次报错，再执行 `(cd app && flutter pub get && flutter_rust_bridge_codegen generate)` |
| 无法加载 Rust 动态库 | 按第 4 或 6 步检查库与 ABI。若曾自定义 CARGO_TARGET_DIR，当前脚本假设输出位于 core/target，可在当前终端 `unset CARGO_TARGET_DIR` 后重建 |
| Gradle 或 NDK 失败 | 确认 `flutter doctor -v`、`java -version`、`(cd app/android && ./gradlew --version)` 中的 JDK，核对 NDK 版本与 Rust Android targets |
| 手机提示签名冲突 | 使用原签名重新构建，或先导出重要文件再考虑卸载。卸载会清除应用私有文件和续传记录 |
| 能手动连接但无法发现 | 检查 Wi-Fi 多播、mDNS 的 UDP 5353、网络接口与手机权限 |
| 手动连接也超时 | 重新核对当前地址和动态 TCP 端口，检查访客网络隔离、VPN 与防火墙。Linux 可用 `ss -ltnp` 检查监听，仅针对可信局域网放行所需端口 |

排查问题时请在本地保留失败命令、系统与工具版本及 `.tools/logs` 中的对应日志。提交问题时仅粘贴错误附近的必要内容，先遮盖口令、令牌、设备名和个人路径。测试记录还可参照[验收清单](validation.zh-CN.md)。首次成功解析后保留 core/Cargo.lock 与 app/pubspec.lock，方便复现。
