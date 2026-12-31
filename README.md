<img src="scripts/filetrans.svg" width="64" alt="">

# FileTrans

**English** | [简体中文](README.zh-CN.md)

Send files and folders directly between Android, Windows, and Linux devices on the same local network. FileTrans supports one-time passcodes, encrypted transfers, and resuming interrupted transfers.

## Download and install · v0.2.2 public beta

| Platform | Direct download | How to run |
| --- | --- | --- |
| Windows 10/11 x64 | [Download ZIP](https://github.com/LazyCharles07/FileTrans/releases/download/v0.2.2/FileTrans-windows-x86_64.zip) | Extract the entire archive and run `filetrans.exe`. |
| Android 10 or later, arm64 or x86_64 | [Download APK](https://github.com/LazyCharles07/FileTrans/releases/download/v0.2.2/FileTrans-test.apk) | Open the APK in your phone or tablet's file manager. No USB debugging is required. |
| Ubuntu x86_64 | [Download DEB](https://github.com/LazyCharles07/FileTrans/releases/download/v0.2.2/FileTrans-amd64.deb) | In the download directory, run `sudo apt install ./FileTrans-amd64.deb`. |
| Other Linux distributions, x86_64 with GTK 3 | [Download TAR.GZ](https://github.com/LazyCharles07/FileTrans/releases/download/v0.2.2/FileTrans-linux-x86_64.tar.gz) | Extract the entire archive and run `filetrans`. |

[Release notes](https://github.com/LazyCharles07/FileTrans/releases/tag/v0.2.2) · [SHA-256 checksums](https://github.com/LazyCharles07/FileTrans/releases/download/v0.2.2/SHA256SUMS.txt) · [All releases](https://github.com/LazyCharles07/FileTrans/releases)

The app interface is in Simplified Chinese. The English guides translate button and menu names for reference.

Check the version at the bottom of **Settings** on both devices. Start with non-sensitive files. Tests of storage and background transfers on physical devices and an independent security review are still pending.

**Back up your Android files before upgrading.** Android requires matching signatures for in-place updates. Test signatures can differ between computers and CI runs. Keep your current installation and read the [Android upgrade guide](docs/android-storage.md) first.

[Windows guide](docs/setup-windows.md) · [Ubuntu guide](docs/setup-ubuntu.md) · [Android storage and upgrades](docs/android-storage.md) · [Protocol and test results](docs/validation.md)

## Transfer files

1. Connect both devices to the same IPv4 LAN and open the channel on each. If you have multiple network interfaces, choose ones that can reach each other. The channel starts closed every time the app launches.
2. Select files or folders. On Windows and Linux, drag them onto a device card. On Android, use **+** to pick files or folders, or share them from another app. If discovery fails, enter the IP address and port shown on the other device.
3. On the sending device, set a one-time passcode of 6–64 English letters or digits. Share it with the recipient through a separate trusted channel. Use a long random passcode and avoid reuse.
4. On the receiving device, check the source, enter the passcode, review the files and total size, and confirm the transfer. Discovery names are unauthenticated. Reject unfamiliar requests.
5. Track progress, pause, or cancel in **Transfer queue**. To resend or resume, open **History** on the sender, select the destination device again, and set a new passcode. To resume, confirm the original folder on the receiver. Reopening a channel can change its port.
6. Once the transfer finishes, open the output folder from **History** on Windows or Linux. Android saves directly by default and lets you open the file or folder from **History**. Clearing partial data discards the corresponding progress.

## Browse and select files

- Wide desktop windows show shortcuts to existing folders in the sidebar. Windows also lists drive letters. Double-click a folder or click its arrow to open it. Use the path bar to return to an ancestor. Changing folders clears the selection.
- Click a column heading to sort by name, modification time, or size. Click again to reverse the order. Folders always come first. In grid view or a narrow window, use the **+** menu at the top right to sort.
- Hover to reveal checkboxes. Use **Ctrl** to select multiple items and **Shift** to select a range. Search filters the current folder and preserves your selection. Click the selection count at the bottom to review paths, remove unwanted items, and select **Done**. The original files stay in place.
- With the file browser focused, press **Ctrl+F** to search, **F5** to refresh, **Ctrl+A** to select all, or **Backspace** to go up one level. Press **Esc** to close search and again to clear the selection.

## Build from source

The [Windows script](scripts/build-windows.ps1) and [Linux script](scripts/build.sh) write packages to `dist/`. You can also download and extract artifacts from a successful [GitHub Actions run](https://github.com/LazyCharles07/FileTrans/actions/workflows/build.yml).

**Windows x64** — Follow the [Windows guide](docs/setup-windows.md) to install Flutter, Rust for MSVC, and the Visual Studio C++ tools. Run `.\scripts\build-windows.ps1` in PowerShell.

**Linux and Android** — We recommend Ubuntu 24.04 x86_64, Flutter 3.35.7, stable Rust, and Python 3.11 or later. Android builds also require JDK 17. The first build needs network access to download dependencies. See the [Ubuntu guide](docs/setup-ubuntu.md) and [CI workflow](.github/workflows/build.yml).

```bash
git clone https://github.com/LazyCharles07/FileTrans.git
cd FileTrans
```

Install the [Flutter SDK](https://docs.flutter.dev/install) and [Rust toolchain](https://rustup.rs/). Check that `flutter`, `dart`, `cargo`, and `rustc` are on your `PATH`. Then install the Linux dependencies and bridge generator.

```bash
sudo apt-get install clang cmake ninja-build pkg-config libgtk-3-dev libstdc++-12-dev
cargo install cargo-expand --locked
cargo install flutter_rust_bridge_codegen --version 2.11.1 --locked
scripts/build.sh linux
app/build/linux/x64/release/bundle/filetrans
```

For an Android APK, install the [Android SDK](https://developer.android.com/tools/sdkmanager) and NDK. Set `ANDROID_HOME` to the SDK directory. On a Linux host, use the SDK's `sdkmanager` to install the required components.

```bash
sdkmanager 'platform-tools' 'platforms;android-36' 'build-tools;35.0.0' 'ndk;27.0.12077973'
export ANDROID_NDK_HOME="$ANDROID_HOME/ndk/27.0.12077973"
rustup target add aarch64-linux-android x86_64-linux-android
cargo install cargo-ndk --version 4.1.2 --locked
scripts/build.sh android
```

| Command | Purpose |
| --- | --- |
| `python3 scripts/check.py` | Check cross-platform interfaces, configuration, and SQLite queries offline. |
| `cargo test --manifest-path core/Cargo.toml` | Run the Rust tests, including real TCP loopback connections. |
| `scripts/build.sh check` | Check both Linux and Android development dependencies. |
| `scripts/build.sh test` | Generate the platform projects and bridge, run Rust tests, analyze Flutter code, and run Flutter tests. |
| `scripts/build.sh linux` | Build the Linux bundle and archive. |
| `scripts/build.sh deb` | Build the Linux archive and Debian package. |
| `scripts/package-deb.sh` | Package an existing Linux release bundle as a DEB without recompiling. |
| `scripts/build.sh appimage` | Build the Linux archive and AppImage. Requires `appimagetool`. |
| `scripts/build.sh android` | Build a test APK for Android 10 or later on arm64 and x86_64. |
| `scripts/install-android.sh` | Show the APK path and SHA-256. Add `--share` to serve the APK over HTTP on the LAN for 10 minutes. |
| `scripts/build.sh all` | Build all Linux and Android targets. |
| `.\scripts\build-windows.ps1` | Build the Windows x64 bundle and ZIP. |

The test APK uses the Flutter template's default signing configuration. Set up a dedicated release key and signing configuration before production distribution. Linux packages depend on the system's GTK 3 installation. Build and test on the oldest distribution you plan to support.

## Repository layout

| Directory | Contents |
| --- | --- |
| [app/](app/) | Flutter file browser, device list, transfer queue, and UI tests |
| [core/](core/) | Rust device discovery, passcode authentication, chunked transfers, integrity checks, and resume logic |
| [android/](android/) | Kotlin file picker, shared storage, sharing, and background tasks |
| [scripts/](scripts/) | Build scripts, offline checks, desktop packaging, and APK sharing |
| [docs/](docs/) | Setup guides, storage behavior, protocol details, and test results |

The scripts generate `app/android/`, `app/linux/`, and `app/windows/` from Flutter templates, copy custom Android code from the top-level `android/` directory, and generate the Rust–Dart bridge. Edit the source files outside the generated projects. The repository tracks `core/Cargo.lock` and `app/pubspec.lock` for reproducible dependency versions.

## Behavior and limits

- FileTrans accepts private or link-local IPv4 addresses on the subnet of the selected interface. Discovery uses mDNS. Manual connections still require a passcode and cannot bypass client isolation on the network.
- A transfer can contain up to 100,000 files and directories with a manifest of at most 32 MiB. FileTrans skips symbolic links and device files. Send top-level items with identical names in separate batches. The manifest includes content hashes. Reusing a partial transfer requires matching content and destination. Changing any source file starts a new batch.
- Windows, Linux, and Android in-app storage publish each batch in a separate FileTrans subdirectory to avoid overwriting existing files. There are no per-file skip or overwrite options. The destination file system must support random writes and renaming without replacement.
- Android's automatic mode saves a single file to `Download/FileTrans`. Folders and multiple items go to a folder you authorize. You can also choose in-app storage. Compatibility mode creates a temporary copy after confirmation. Manage older files separately in **Settings → Storage management**.
- After a pause, disconnection, or channel closure, restart the transfer and authenticate again. **History** shows the latest 200 entries. Since 0.2.2, completed entries show the bytes transferred, elapsed time, and average speed for the current session. The average covers only chunks sent in that session. It excludes passcode entry, scanning, local resume checks, and final verification. Allow extra time for reading large files before sending and verifying them after receipt.
- Independent security review, cross-platform testing on physical devices, and performance measurements are pending. See [Protocol and test results](docs/validation.md).
