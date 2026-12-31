# Windows x64

[English](setup-windows.md) | **简体中文** · [返回首页](../README.zh-CN.md)

## 运行

解压 `FileTrans-windows-x86_64.zip`，在解压目录运行 `filetrans.exe`。请保留同目录的 DLL 和 `data` 文件夹。测试包未签名。如果系统提示缺少 `VCRUNTIME140` 或 `MSVCP140`，请安装 Microsoft Visual C++ x64 运行库。

首次启动时通道关闭。与另一台设备连接同一可信局域网，在两端打开通道。若 Windows 弹出防火墙提示，只允许在可信的专用网络中通信。多网卡时确认两端所选地址互通。发现不到设备时，可手动输入对方显示的 IPv4 地址和端口。

宽窗口左侧可切换系统常用目录和盘符。可以把资源管理器中的文件或目录拖到设备卡片上，也可以使用加号选择。接收位置默认使用系统下载目录，可在设置里修改。历史记录中的「打开文件夹」会打开本次接收的目录。

## 从源码构建

使用 Windows x64 主机，准备以下工具。

- Git、Flutter 3.35.7 和 Rust stable，Rust 主机工具链选 `x86_64-pc-windows-msvc`。
- Visual Studio 2022 或 Build Tools 2022，安装「使用 C++ 的桌面开发」工作负载，包含 MSVC x64、CMake 和 Windows SDK。
- 将 Flutter 的 `bin` 和 Cargo 的 `bin` 加入当前终端的 PATH。首次运行需要下载依赖。

在仓库根目录的 PowerShell 中执行以下命令。

```powershell
cargo install cargo-expand --locked
cargo install flutter_rust_bridge_codegen --version 2.11.1 --locked
.\scripts\build-windows.ps1 check
.\scripts\build-windows.ps1
```

`check` 运行 Flutter 环境检查，关注 Windows 和 Visual Studio 项。仅运行测试可用 `.\scripts\build-windows.ps1 test`。完整构建会生成 `app/windows/` 和桥接文件，运行 Rust 测试、Flutter 分析及界面测试，再用 Dart 加载发布目录中的 Rust DLL，检查引擎初始化和历史记录。

| 位置 | 内容 |
| --- | --- |
| `app/build/windows/x64/runner/Release/` | 可直接启动的完整目录 |
| `dist/FileTrans-windows-x86_64.zip` | 分发包 |
| `scripts/filetrans.ico` | 由 `scripts/filetrans.svg` 转换的多尺寸图标 |

请在重新构建前退出运行中的发布版。平台工程和桥接代码由脚本生成，不提交到仓库。Windows 构建任务与 Linux、Android 任务分开，见 [GitHub Actions](../.github/workflows/build.yml)。

## 保存与续传

建议使用本地 NTFS 目录。接收端在选定位置创建 `.filetrans-<任务标识>.part`，完成校验后改名为 `FileTrans-<短标识>`。已有同名文件或目录时自动尝试带序号的新名称。中断后由发送方使用新口令重发相同内容，接收方确认原目录即可复用校验通过的分块。

Windows 拒绝设备保留名、非法字符、结尾的点或空格，以及大小写冲突的清单。遇到这些情况，请在发送端重命名冲突项后重发。扫描时跳过重解析点，包括目录联接和部分云盘占位文件。发送这类文件前请将内容复制到普通本地目录。
