# Windows 开发

Windows 客户端使用 WPF / C# 和 .NET 10，通过 `pocketssh_call` / `pocketssh_free` 调用现有 Rust 核心。WPF 支持原生窗口、输入法和自绘终端，无需引入浏览器界面。

## 当前实现

- 主机新增、编辑、删除、分组和搜索。
- 多标签 SSH 连接，密码与私钥认证，导入私钥及私钥口令。
- 首次连接显示指纹并要求确认；已信任主机的指纹变化由核心阻止。
- 终端按 Rust 核心的单元格快照绘制，包含颜色、宽字符、粗体、下划线和光标。
- 输入法文本、方向键、Ctrl 字母组合、翻页、窗口 PTY 尺寸调整和滚轮回看。
- Ctrl+Shift+C 复制当前屏幕，Ctrl+Shift+V 或 Shift+Insert 粘贴；核心负责 bracketed paste。
- 关闭会话和退出前确认断开连接。

本机工作区保存在 `%LOCALAPPDATA%\PocketSSH\workspace.dpapi`，使用当前 Windows 账户的 DPAPI 加密。密码、私钥和信任指纹均在加密内容中；临时文件也只写入密文。读取失败会停止启动，避免覆盖原资料。没有新增共享数据模型或数据库字段。

## 界面和快捷键

布局以 macOS 的 `Workspace.swift` 为依据：220–380 像素可调整侧栏、44 像素标签栏、薄荷绿选中线、居中空白页、会话信息与底部按键栏。主机操作放在右键菜单中，避免占用顶部标签空间。Windows 标题栏保留系统窗口操作习惯。

| 操作 | Windows 快捷键 |
| --- | --- |
| 新建连接 | Ctrl+N |
| 搜索主机 | Ctrl+Shift+F |
| 连接所选主机 | 主机树中 Enter |
| 下一 / 上一会话 | Ctrl+Tab / Ctrl+Shift+Tab |
| 关闭会话 | Ctrl+Shift+W |
| 复制当前屏幕 | Ctrl+Shift+C |
| 粘贴 | Ctrl+Shift+V / Shift+Insert |
| 远端中断 | Ctrl+C |

Ctrl+F、Ctrl+W 等常用 shell 按键继续传给终端；全局操作使用带 Shift 的组合以减少冲突。

## 构建

在 Windows x64 安装 .NET 10 SDK、Rust MSVC 工具链、Visual Studio C++ Build Tools 和 Windows SDK，运行：

```powershell
./scripts/build-windows.ps1
```

脚本构建 Rust DLL，再发布包含 .NET 运行时的 WPF 程序，生成 `build/PocketSSH-windows-x64.zip`。解压后运行 `PocketSSH.exe`，同目录须保留 `pocketssh_core.dll` 和其他发布文件。当前包未签名。

`.github/workflows/windows.yml` 提供 Windows 构建与核心测试。工作流文件的存在不代表 CI 已运行成功。

## 待完成和验证

尚未接入云同步、文件传输界面、拖选复制、外观设置、多语言和自动更新。当前窗口关闭按钮用于退出程序，没有后台连接服务。

Windows 实机需验证：首次信任、拒绝及指纹变化，密码与加密私钥，中文输入法，vim / tmux，宽字符和高 DPI，多标签、窗口缩放、断线后重新连接，以及 DPAPI 保存和重启读取。macOS 上的交叉编译不能替代这些验证。
