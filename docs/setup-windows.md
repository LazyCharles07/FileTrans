# Windows x64

**English** | [简体中文](setup-windows.zh-CN.md) · [Back to README](../README.md)

## Run FileTrans

Extract `FileTrans-windows-x86_64.zip` and run `filetrans.exe` from the extracted folder. Keep the DLLs and the `data` folder next to the executable. The test build is unsigned. If Windows reports a missing `VCRUNTIME140` or `MSVCP140` library, install the Microsoft Visual C++ Redistributable for x64.

The transfer channel is off on first launch. Connect both devices to the same trusted LAN and open the channel on each device. If Windows Firewall prompts you, allow access only on trusted private networks. If you have multiple network adapters, check that the selected addresses can reach each other. If discovery fails, enter the IPv4 address and port shown on the other device.

In a wide window, use the left sidebar to browse common folders and drives. Drag files or folders from File Explorer onto a device card, or select them with the **+** button. FileTrans saves incoming transfers to your Downloads folder by default. You can change this in **Settings**. In **History**, choose **Open folder** to see the files received in that transfer.

## Build from source

On a Windows x64 host, install the following tools.

- Git, Flutter 3.35.7, and stable Rust with the `x86_64-pc-windows-msvc` host toolchain.
- Visual Studio 2022 or Build Tools 2022 with the **Desktop development with C++** workload, including MSVC x64, CMake, and the Windows SDK.

Add the Flutter and Cargo `bin` directories to your terminal's `PATH`. The first build downloads dependencies.

Run these commands in PowerShell from the repository root.

```powershell
cargo install cargo-expand --locked
cargo install flutter_rust_bridge_codegen --version 2.11.1 --locked
.\scripts\build-windows.ps1 check
.\scripts\build-windows.ps1
```

The `check` command runs Flutter's environment checks. Review the Windows and Visual Studio entries. To run only the tests, use `.\scripts\build-windows.ps1 test`.

A full build generates `app/windows/` and the bridge code, runs the Rust tests, analyzes the Flutter code, and runs the UI tests. Finally, Dart loads the Rust DLL from the release directory to check engine initialization and transfer history.

| Path | Contents |
| --- | --- |
| `app/build/windows/x64/runner/Release/` | Complete application directory, ready to run |
| `dist/FileTrans-windows-x86_64.zip` | Distributable archive |
| `scripts/filetrans.ico` | Multi-resolution icon generated from `scripts/filetrans.svg` |

Exit any running release build before rebuilding. The scripts generate the platform project and bridge code. Keep both out of version control. The [GitHub Actions workflow](../.github/workflows/build.yml) builds Windows separately from Linux and Android.

## Save and resume transfers

Use a local NTFS folder when possible. The receiver creates `.filetrans-<task-id>.part` in the selected location and renames it to `FileTrans-<short-id>` after verification. If a file or folder already has that name, FileTrans tries a numbered name.

To resume an interrupted transfer, send the same content with a new passcode and confirm the original destination on the receiver. FileTrans reuses chunks that pass verification.

Windows rejects manifests with reserved device names, invalid characters, trailing periods or spaces, or names that differ only in case. Rename conflicting items on the sender and try again. The scanner skips reparse points, including directory junctions and some cloud storage placeholders. Copy their contents to an ordinary local folder before sending.
