# Build FileTrans on Ubuntu and test transfers with Android

**English** | [简体中文](setup-ubuntu.zh-CN.md) · [Back to README](../README.md)

This guide covers Ubuntu 24.04 x86_64, Bash, and 64-bit devices running Android 10 or later. Use the expected results below to repeat the tests. See [test results](validation.md) for what has been verified.

**Already have the APK? Skip to section 7.** Phones and tablets use the same package. You only need the Android toolchain in sections 5–6 to build from source.

| Goal | Sections | Expected result |
| --- | --- | --- |
| Check the transfer core | 1–2 | All Rust unit and loopback tests pass. |
| Launch the desktop app | 3–4 | The main window opens with the channel closed. |
| Install on a phone or tablet | 7 | The APK installs and the app starts. |
| Test real transfers | 8–9 | Files match in both directions. Closing, resuming, and locking the screen behave as expected. |
| Benchmark and package | 10–11 | Record measurements and inspect the packages. |

Use an environment that can download dependencies and allows local loopback connections. Run `sudo` only where shown, such as when installing system packages.

## 1. Locate the project and install Ubuntu dependencies

The examples assume the project is in `$HOME/FileTrans`. For a fresh checkout, install Git and clone the repository. If you already have the source, skip this block and adjust the later `cd` commands to match your path.

```bash
sudo apt-get update
sudo apt-get install -y git ca-certificates
git clone https://github.com/LazyCharles07/FileTrans.git "$HOME/FileTrans"
```

Run the remaining commands from the repository root. Work through one block at a time and keep the complete log of the first failure.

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

Check that the architecture is `x86_64`. Ubuntu 24.04 ships with Python 3.12, which can run the checks directly. On Ubuntu 22.04, the default Python 3.10 lacks `tomllib`. Run `scripts/check.py` with Python 3.11 or later.

```bash
sudo apt-get update
sudo apt-get install -y \
  ca-certificates curl git unzip xz-utils zip file build-essential \
  clang libclang-dev cmake ninja-build pkg-config libgtk-3-dev \
  libstdc++-12-dev libssl-dev libglu1-mesa python3 zenity xdg-utils
pkg-config --modversion gtk+-3.0
python3 scripts/check.py
```

GTK should report version 3.x. The offline check should report 16 commands, 14 Android calls, 14 states, 10 core SQLite queries, and 6 Android storage operations. It checks interface names, database statements, and selected configuration settings. Later steps cover compilation and network communication.

To check connectivity first, run the following commands. If any fail, investigate DNS, certificates, or proxy settings before continuing.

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
    print("Listening on loopback", server.getsockname())
PY
```

## 2. Install Rust and test the transfer core

Skip the next two lines if you already have rustup. The installer comes from the [Rust installation page](https://rust-lang.org/tools/install/). Select the default stable toolchain.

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

All Rust tests should pass, including the TCP loopback tests. A subsequent run of zero documentation tests is normal. Running these tests first helps isolate core compilation errors from Flutter or Gradle issues.

| Test | What it checks |
| --- | --- |
| `tls13_in_memory` | Establish a TLS 1.3 connection in memory and compare the channel bindings at both ends. |
| `both_proofs_are_required` | Accept the correct passcode and reject an incorrect passcode or mismatched channel bindings. |
| `loopback_transfer` | Transfer and verify data between two local engines over TCP and TLS. |
| `restart_rechecks_existing_parts` | Recheck chunks after reopening the database and transfer only missing data. |
| `reject_unsafe_names_and_links` | Reject unsafe paths and symbolic links in temporary directories. |
| `partial_cleanup_is_scoped_to_one_ledger_entry` | Preserve unrelated files when removing partial data. |
| `close_during_auth_stops_listener_and_never_writes_files` | Stop listening during authentication without writing destination files. |
| `queue_reorders_and_cancel_releases_turn` | Reorder the queue and release a slot on cancellation. |

To run the loopback test on its own with Rust backtraces enabled, use the following command.

```bash
RUST_BACKTRACE=1 cargo test --manifest-path core/Cargo.toml loopback_transfer -- --nocapture
```

## 3. Install Flutter and the bridge generator

The project and CI use **Flutter 3.35.7**. If you already have that SDK, skip the clone and adjust `FLUTTER_ROOT`. Flutter includes Dart. Avoid running `flutter upgrade` on this SDK so the generated templates stay consistent.

```bash
mkdir -p "$HOME/develop"
git clone --depth 1 --branch 3.35.7 https://github.com/flutter/flutter.git "$HOME/develop/flutter-3.35.7"
```

Store the environment variables in the project's `.tools` directory so you can switch Java and Flutter versions locally. The following block writes a project-specific environment file. Preserve any custom paths if you have already edited that file.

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

In a graphical desktop session, the Linux toolchain should pass its checks and Linux should appear in the device list. You can build for Linux without the Android SDK, Android Studio, or Chrome. See the [Flutter Linux setup guide](https://docs.flutter.dev/platform-integration/linux/setup) and [SDK archive](https://docs.flutter.dev/install/archive).

```bash
cargo install cargo-expand --locked
cargo install flutter_rust_bridge_codegen --version 2.11.1 --locked
cargo expand --version
flutter_rust_bridge_codegen --version
```

The generator and the `flutter_rust_bridge` dependencies in `app/pubspec.yaml` and `core/Cargo.toml` must all use 2.11.1. Cargo compiles the tools during installation. Wait for both commands to finish.

**In each new terminal**, run these three lines until you reach the Android setup.

```bash
cd "$HOME/FileTrans"
source .tools/env-linux.sh
set -o pipefail
```

## 4. Generate platform projects, test, and launch on Linux

```bash
scripts/build.sh test 2>&1 | tee .tools/logs/test.log
```

The script creates `app/linux` and `app/android`, copies Kotlin sources and the manifest from the top-level `android` directory, resolves Dart dependencies, and generates the bridge. It then runs the Rust tests, Flutter analysis, and Flutter tests. The tests cover models, storage permissions, transfer recovery, and layouts at several window widths. Running `flutter test` before generating the bridge can result in missing files.

If the script fails, look for the first error in the log. Once the bridge has been generated, run these checks individually to narrow down the problem.

```bash
ls core/src/frb_generated.rs app/lib/generated/api.dart app/lib/generated/frb_generated.dart
(cd app && flutter analyze --no-fatal-infos)
(cd app && flutter test --reporter expanded)
```

Build the Linux release bundle. This target repeats the tests, so for routine builds you can go straight to `linux`.

```bash
scripts/build.sh linux 2>&1 | tee .tools/logs/linux.log
```

```bash
BUNDLE="$PWD/app/build/linux/x64/release/bundle"
ls -lh "$BUNDLE/filetrans" "$BUNDLE/lib/libfiletrans_core.so" dist/FileTrans-linux-x86_64.tar.gz
ldd "$BUNDLE/lib/libfiletrans_core.so"
"$BUNDLE/filetrans" 2>&1 | tee .tools/logs/desktop.log
```

Check that the window opens with the channel closed, that you can change file views, and that you can access the queue, history, and settings. Open the channel, record the displayed IPv4 address and port, then close it and check the status. The app occupies this terminal until you exit. Open another terminal to continue.

Keep the entire `bundle` directory. The app loads the Rust shared library from `lib` next to the executable. Copying only `filetrans` or using `flutter run` directly can leave the library unavailable. You can skip `scripts/build.sh check` when testing only Linux because it also checks Android dependencies.

## 5. Install the JDK, Android command-line tools, and NDK

You can keep other JDKs installed. This setup uses JDK 17 to match CI and builds Android entirely from the command line. Versions follow [Flutter 3.35.7's Android configuration](https://github.com/flutter/flutter/blob/3.35.7/packages/flutter_tools/lib/src/android/gradle_utils.dart) and the project workflow.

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

If you use Android Studio, check **Android SDK Location** in SDK Manager and adjust `ANDROID_HOME`. If `sdkmanager` already works, skip to component installation.

1. Open the [Android downloads page](https://developer.android.com/studio#command-tools) and choose the Linux ZIP under **Command line tools only**.
2. Save it as `$HOME/Downloads/commandlinetools-linux.zip`. Adjust `ZIP` below if you use another location or keep the original filename.
3. Calculate the SHA-256 digest and compare it with the value on the download page before extracting the archive.

```bash
ZIP="$HOME/Downloads/commandlinetools-linux.zip"
sha256sum "$ZIP"
```

```bash
(
  set -eu
  dest="$ANDROID_HOME/cmdline-tools/latest"
  if [ -e "$dest" ]; then
    echo "$dest already exists. Skipping extraction. Check its bin/sdkmanager."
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

The expected path is `$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager`. If there is an extra `cmdline-tools` directory in the path, follow the [sdkmanager instructions](https://developer.android.com/tools/sdkmanager) to correct the layout.

Read each license as you install the components. The `flutter config` command saves settings for the current user. If other Flutter projects use a different JDK or SDK, record the previous values with `flutter config --list` first.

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

Verify the installation. The minimum SDK is API 29 (Android 10) and the compile SDK is API 36. The project builds for `arm64-v8a` and `x86_64` only.

```bash
cargo ndk --version
rustup target list --installed
ls "$ANDROID_HOME/platforms/android-36/android.jar"
ls "$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/linux-x86_64/bin/clang"
scripts/build.sh check
```

Check that `flutter doctor` recognizes the Android toolchain, SDK path, and JDK. If licenses are outstanding, run `flutter doctor --android-licenses`. In new terminals, load both desktop and Android settings with these commands.

```bash
cd "$HOME/FileTrans"
source .tools/env-android.sh
set -o pipefail
```

## 6. Build and inspect the APK

```bash
scripts/build.sh android 2>&1 | tee .tools/logs/android.log
```

The script cross-compiles the Rust core with Cargo and the NDK, then packages the APK with Gradle. You can leave the phone disconnected. The first build downloads Gradle and Maven dependencies. When the script finishes, check the APK and both shared libraries.

```bash
ls -lh dist/FileTrans-test.apk
unzip -Z1 dist/FileTrans-test.apk | grep -E '^lib/(arm64-v8a|x86_64)/libfiletrans_core\.so$'
"$ANDROID_HOME/build-tools/35.0.0/apksigner" verify --verbose dist/FileTrans-test.apk
```

You should see two library paths and a successful signature check. This APK uses the template's test signing key for local testing. Different computers may produce different signatures. Configure a dedicated release key before production distribution.

## 7. Install the APK on a phone or tablet

Use `dist/FileTrans-test.apk` from your computer on Android 10 or later with `arm64-v8a` or `x86_64` support. You can copy and install an existing APK without enabling developer options or USB debugging.

1. Copy the APK to Downloads and open it in a file manager, or use the temporary download option below.
2. Check that the app name is FileTrans and tap **Install**. If prompted, grant installation permission only to the file manager or browser opening the APK. You can revoke it afterwards. See [Android installation instructions](https://developer.android.com/distribute/marketing-tools/alternative-distribution?hl=en#unknown-sources). If device policy blocks installation, contact your administrator.
3. Open FileTrans and check that the home screen shows the channel is closed. Allow notifications to see transfer progress in the background. Connect both devices to the same LAN and continue to section 8.
4. To upgrade, open a newer APK signed with the same key and follow the update prompt. Avoid uninstalling the app because this removes in-app files and resume records. If installation fails, record the system message, device model, and Android version. Hide personal details before taking screenshots.

### Optional download over the LAN

On a trusted home network, connect the phone and computer to the same IPv4 subnet. Run these commands on the computer.

```bash
cd "$HOME/FileTrans"
./scripts/install-android.sh --share
```

If you have multiple adapters, choose the one on the phone's subnet. Scan the terminal QR code with the phone camera or enter the full address in a browser. The computer generates the QR code locally with OpenCV. The address still works if the Python module is unavailable.

The command temporarily serves a copy of the current APK without listing other files. It uses unencrypted HTTP and a random URL path. Keep the link private and avoid public networks. Press **Ctrl+C** after downloading, or wait for the server to stop automatically after 10 minutes. If client isolation, the browser, or a firewall blocks the download, copy the original APK another way, such as Bluetooth. Running `./scripts/install-android.sh` without arguments shows the path and SHA-256 without starting the server.

## 8. Test transfers in both directions and compare files

Start with non-sensitive samples. The computer can use Ethernet while the phone uses Wi-Fi on the same LAN. The selected interfaces must be on the same private IPv4 subnet. For the first test, use a home network without guest Wi-Fi or client isolation.

### Create a sample folder

The script writes only inside a new, randomly named directory. Save the printed path and run the comparison commands in the same terminal. The Chinese filenames and spaces deliberately test Unicode paths. An 8 MiB payload plus 37 bytes covers two full chunks and a short final chunk.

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

### Send from the computer to the phone

Check for 0.2.2 at the bottom of **Settings** on both devices. If the old desktop process is still running, quit it and start the new bundle. For a quick check, send `样本/子目录/hello world.txt` by itself and look in Downloads on the phone.

When sending the entire folder, use the system picker to select a custom destination. Return to the app, wait five seconds, and check that the computer is still waiting before tapping **Confirm receipt**. Also try cancelling the picker and selecting again. If the folder fails, keep the request open, grant access again or choose **Receive in app**, then confirm.

1. Open both channels. On devices with multiple network interfaces, choose the router's subnet. Test automatic discovery first. If it fails, record the result, then test the manual address separately.
2. On the computer, open the test directory printed above and select the entire `样本` folder. Drag it onto the phone's device card, or click **Send files** and select the device.
3. Set a one-time passcode of 6–64 English letters or digits. Before passcode entry, the phone should show only the source of the request. After authentication, review the file list on the phone. You have 120 seconds to enter the passcode and 10 minutes after receiving the manifest to choose a destination and confirm.
4. Tap **Choose folder**, create or select `Documents/FileTrans` in the system picker, and grant access. Return to the app and tap **Confirm receipt**. When both devices show **Completed**, use the system file manager to inspect the Chinese names, empty folder, and zero-byte file in `Documents/FileTrans/样本`. Then send a single file and check `Download/FileTrans`. See the [Android storage tests](android-storage.md).

### Send back to the computer

1. On the phone, tap **+** at the top right and choose **Select folder**. Use the system picker to select the `样本` folder you just received. Tap **Selected** at the bottom to review the list.
2. Select the computer or enter its current IP address and port manually. Set a new passcode. After authentication, choose the `返回` folder created above as the destination on the computer.
3. Run the following commands on the computer. They assume `返回` contains only the latest batch. If you have transferred several batches, set `RECEIVED` manually to the full path of `样本` in the correct batch.

```bash
RECEIVED=$(find "$CASE/返回" -mindepth 2 -maxdepth 2 -type d -name '样本' -print -quit)
(
  set -eu
  test -n "$RECEIVED" || { echo "Returned sample folder not found"; exit 1; }
  cd "$RECEIVED"
  sha256sum --check "$CASE/expected.sha256"
  test -d '空目录' || { echo 'Missing empty folder'; exit 1; }
  test ! -s '零字节.bin'
  diff -qr "$CASE/样本" "$RECEIVED"
  echo 'File contents and directory structure match'
)
```

All three checksums should pass, `diff` should report no differences, and the last line should read `File contents and directory structure match`. If the directory is missing, use **Open folder** in **History** to check the actual path. Repeat the test using system sharing, direct reads from a system folder, and a phone-to-tablet transfer.

## 9. Test interruptions, restarts, rejection, and screen lock

Generate a large file on the computer. Start with 256 MiB and increase the size if the phone has enough space. Random data helps expose sparse-file resume problems that an all-zero file can hide.

```bash
dd if=/dev/urandom of="$CASE/resume.bin" bs=1M count=256 status=progress
sha256sum "$CASE/resume.bin"
```

- **Rejection** — Enter an incorrect passcode once. Both devices should report failure. The receiver should see neither the manifest nor a final file. Start again with the correct passcode and reject the transfer after reviewing the manifest. Verify that no final file appears. Repeated failures may trigger a one-minute cooldown.
- **Channel closure** — Limit the sender to 2 MiB/s in **Settings**. Send `resume.bin` and close either channel at about 30% progress. Both devices should stop transferring without publishing an incomplete file. The peer may report a connection failure. The local history should retain the task. Leave the temporary files intact.
- **Reauthentication and resume** — Reopen both channels. On the sender, choose **Reconnect and resume** in **History**, select the device again, and set a new passcode. Choose the original destination on the receiver. After local verification, progress should return close to the interruption point. Allow for chunks that were in flight. Once complete, send the file back and compare SHA-256 digests.
- **Restart** — Start another large transfer. Close the app midway and restart the device without clearing app data. The channel should be closed when you reopen FileTrans. Repeat the resume steps. The temporary directory is tied to the full manifest. Changes to files, batch order, or destination can create a new task.
- **Screen lock** — Test Android as both sender and receiver. After confirmation, lock the screen for 60 seconds. Watch notifications and desktop progress, then unlock and check completion. If the system stops the task, record the device model, Android version, and power policy. Test whether it resumes separately from whether it continues while locked.
- **Other cases** — Check pause, cancellation, moving a task to the front of the queue, duplicate batch names, empty folders, read permissions, and low destination space. Use a quota-limited test folder to avoid filling the system disk. Restore the sender's speed limit to **Unlimited** when finished.

The progress bar alone cannot measure network savings. With other transfers stopped, run `ip -s link show dev <interface>` on the Linux sender before and after resuming, replacing `<interface>` with the adapter name. Compare the increase in TX bytes with the remaining file size. Interface counters also include other applications and protocol overhead.

## 10. Measure throughput

Verify file integrity first. Test both directions using the same devices, router, placement, and Wi-Fi conditions. If a trusted iperf3 client is unavailable on Android, record the app's speed and leave the baseline percentage blank.

Install iperf3 on Linux. If asked whether to run it as a service, you can decline for a temporary test. On a trusted test network, start a one-shot server bound to the computer's LAN address.

```bash
sudo apt-get install -y iperf3
ip -br -4 addr
read -r -p 'Enter the LAN IPv4 address of this computer ' LAN_IP
iperf3 -s -1 -B "$LAN_IP"
```

On the other device, replace the example IP address with the computer's address. Restart the server before each run in either direction. For a graphical client, use the same parameters.

```bash
iperf3 -c 192.168.1.20 -t 20 -P 4
iperf3 -c 192.168.1.20 -t 20 -P 4 -R
```

The first command sends data to the computer. The second sends data from the computer. Run each direction three times and take the median of the receiver's reported aggregate bandwidth. Transfer a 1 GiB file with FileTrans in each direction and record scanning, data transfer, final verification, and total time separately. With enough free space, repeat with larger files and 10,000 small files.

```bash
dd if=/dev/urandom of="$CASE/speed-1GiB.bin" bs=1M count=1024 status=progress
```

- Effective throughput in Mbps = file size in bytes × 8 ÷ transfer time in seconds ÷ 1,000,000. Use a fresh transfer. For a resumed transfer, count only bytes sent during that session.
- Baseline utilization = effective throughput in Mbps ÷ iperf3 Mbps in the same direction × 100%. Multiply the app's MiB/s by 8.388608 to convert to Mbps.
- A 1 GiB transfer in 20 seconds averages about 429.5 Mbps, or 85.9% of a 500 Mbps baseline. These numbers illustrate the calculation. The project targets 85% utilization. Measurements are pending.

| Direction | File size | Baseline Mbps | Scan (s) | Transfer (s) | Verify (s) | Total (s) | Utilization | Digests match |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Linux → phone | | | | | | | | |
| Phone → Linux | | | | | | | | |
| Phone → tablet | | | | | | | | |

## 11. Optional packaging and troubleshooting

The `linux` target already creates the Linux archive. To build a Debian package and inspect it before installation, run these commands.

```bash
scripts/build.sh deb
dpkg-deb --info dist/FileTrans-amd64.deb
dpkg-deb --contents dist/FileTrans-amd64.deb | grep -E 'filetrans_core.so|/bin/filetrans'
```

For an AppImage, download the Linux x86_64 tool from the [appimagetool releases](https://github.com/AppImage/appimagetool/releases), verify its source, and save it with the filename below. The target computer still needs GTK 3. For Ubuntu 22.04 compatibility, build and test on 22.04.

```bash
mkdir -p "$HOME/.local/bin"
install -m 755 "$HOME/Downloads/appimagetool-x86_64.AppImage" "$HOME/.local/bin/appimagetool"
export PATH="$HOME/.local/bin:$PATH"
appimagetool --version
scripts/build.sh appimage
```

| Symptom | What to check first |
| --- | --- |
| `cargo`, `flutter`, or `sdkmanager` missing | In a new terminal, enter the repository root and source the relevant environment file. Check command precedence with `type -a flutter cargo java sdkmanager`. |
| DNS failure or download timeout | Repeat the network checks in section 1. Check proxy settings for Cargo, Pub, Git, and Gradle individually. Keep certificate verification enabled. |
| Loopback test reports `Operation not permitted` | Repeat the loopback check in an environment that permits local TCP listeners. Installing a compiler alone cannot grant network permissions. |
| Template mismatch or missing `build.gradle.kts` | Verify Flutter 3.35.7 and check the initial generation log. If older templates exist, back up local edits in `app/android` and `app/linux`, move those directories outside `app`, then rerun the `test` target. Keep the top-level `android` directory. |
| Bridge generation reports `compute_mod_from_rust_path` and `prefix not found` | Use the current `app/flutter_rust_bridge.yaml`. Keep `rust_root` and omit `rust_output` so the generator infers the output path from the canonical crate root. Rerun the build script. |
| Missing libclang or GTK | Check that `libclang-dev`, `libgtk-3-dev`, `pkg-config`, and `clang` are installed. |
| Missing generated Dart files | Find the first error in the test log, then run `(cd app && flutter pub get && flutter_rust_bridge_codegen generate)`. |
| Rust shared library fails to load | Check the libraries and ABI in section 4 or 6. The script expects `core/target`. If you customized `CARGO_TARGET_DIR`, run `unset CARGO_TARGET_DIR` in the current terminal and rebuild. |
| Gradle or NDK failure | Compare the JDKs reported by `flutter doctor -v`, `java -version`, and `(cd app/android && ./gradlew --version)`. Check the NDK version and Rust Android targets. |
| Android reports a signature conflict | Rebuild with the original signing key. Export important files before considering uninstalling, which removes private files and resume records. |
| Manual connections work but discovery fails | Check Wi-Fi multicast, mDNS on UDP 5353, network interfaces, and phone permissions. |
| Manual connections also time out | Recheck the current address and dynamic TCP port. Check guest network isolation, VPN, and firewall settings. On Linux, inspect listeners with `ss -ltnp`. Allow the required ports only on trusted LANs. |

Keep the failing command, OS and tool versions, and relevant logs from `.tools/logs` locally. When filing an issue, include only the necessary lines around the error. Redact passcodes, tokens, device names, and personal paths. See the [validation checklist](validation.md) for additional tests. Keep `core/Cargo.lock` and `app/pubspec.lock` after dependency resolution to reproduce the build.
