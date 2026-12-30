<p align="center">
  <img src="macos/Assets/AppIcon.iconset/icon_128x128@2x.png" width="112" height="112" alt="PocketSSH 应用图标" />
</p>

<h1 align="center">PocketSSH</h1>
<p align="center"><a href="README.md">English</a> · <strong>简体中文</strong></p>
<p align="center"><strong>一个加密工作区，集中管理 SSH 终端、PostgreSQL 和 MySQL 连接、Markdown 便签和 TOTP 动态验证码。</strong></p>
<p align="center">
  <a href="https://pocketssh.github.io/zh-CN/">项目主页</a> ·
  <a href="https://github.com/firzen/PocketSSH/releases/latest">下载 macOS 和 Android 版</a> ·
  <a href="https://github.com/firzen/PocketSSH/releases/download/v0.9.1-windows-preview.2/PocketSSH-0.9.1-windows-x64-portable-preview.2.zip">Windows 绿色预览版</a> ·
  <a href="#快速上手">快速上手</a> ·
  <a href="#加密同步">加密同步</a> ·
  <a href="#从源码构建">从源码构建</a>
</p>

![PocketSSH 功能示意图：通过 SSH 查看运行时间，在 PostgreSQL 查询订单，用 Markdown 核对任务，生成 TOTP 动态验证码](docs/pocketssh-banner.png)

## 你的数据和密钥，由你掌控

PocketSSH 的核心理念是把数据的控制权完整地交还给你。我们的目标是让你凭工作区数据和加密密码，随时查看自己保存的每一把密钥。换设备或迁移服务时，你也可以继续使用这些密钥。

数据默认保存在本机。是否同步、同步到哪里，都由你决定。你可以使用自己的 S3 存储桶、Cloudflare R2 存储桶或 OneDrive 账号。

> **添加验证器前**，请将所有同步设备升级到 [0.8.0](https://github.com/firzen/PocketSSH/releases/tag/v0.8.0) 或更高版本。旧版客户端无法打开含验证器的工作区。

PocketSSH 把日常运维用到的工具放在一起。你可以按服务、客户或环境分组，在不同标签页中打开同一组的项目。

例如，值班时收到告警，你可以在**生产环境**分组中打开以下四个项目。

| 项目 | 用途 |
| --- | --- |
| **Markdown 便签** · 故障排查手册 | 查找健康检查步骤，复制命令，记录排查结果。 |
| **验证器** · 管理后台 | 生成登录用的动态验证码（TOTP），离线时也能使用。 |
| **SSH 主机** · 跳板机 | 在终端查看日志，传输诊断文件。 |
| **PostgreSQL 连接** · 订单库 | 通过已保存的跳板机连接数据库，执行只读查询，将当前页结果导出为 CSV。 |

![订单服务排查手册与 SSH 跳板机、PostgreSQL 订单库、TOTP 验证器在同一工作区中打开](docs/pocketssh-workspace.png)

*界面示意图 · 从排查手册复制命令和 SQL，切换到对应标签页检查服务和订单，再用验证码登录后台核对结果。*

开启同步后，你可以在 Mac 上编写排查手册，在手机上查阅。要从手机访问服务器，请在手机上新建连接。运行中的会话、SQL 草稿和查询结果只保留在原设备上。

| macOS · SSH 连接 | 加密同步 |
| --- | --- |
| ![SSH 连接设置](docs/screenshots/macos-connection.png) | ![加密同步设置](docs/screenshots/macos-sync-settings.png) |

## 快速上手

从 [GitHub Releases](https://github.com/firzen/PocketSSH/releases) 选择安装包。各版本包含的功能以对应的发布说明为准。

| 平台 | 安装包 |
| --- | --- |
| macOS 14 及以上 | 根据芯片选择 Apple Silicon 或 Intel 版 ZIP。压缩包内含 `PocketSSH.app`，采用临时签名，未经 Apple 公证。 |
| Android 8.0 及以上 | ARM64 APK，使用调试证书签名。更新时，包名和签名证书必须与原安装包一致。 |
| Windows 11 x64 | [绿色预览版 ZIP](https://github.com/firzen/PocketSSH/releases/download/v0.9.1-windows-preview.2/PocketSSH-0.9.1-windows-x64-portable-preview.2.zip)，未签名。解压到可写目录，升级时保留程序旁的 `Data` 文件夹。 |

下载后，请用发布页的 `SHA256SUMS.txt` 核对文件校验值。Android 更新时如提示签名不匹配，请保留原应用。卸载会有丢失本地数据的风险。[Windows 11 x64 绿色预览版](https://github.com/firzen/PocketSSH/releases/tag/v0.9.1-windows-preview.2)单独发布，尚未签名，实机验证仍在进行中。

1. 打开**工作区**，点击 **+**，为你管理的服务创建分组。
2. 添加一条 **Markdown 便签**，写下常用检查步骤。没有服务器或云账号也可以从这一步开始。
3. 添加一台 **SSH 主机**。首次连接时，通过可信渠道核对主机指纹。
4. 如果数据库只允许内网访问，添加 **PostgreSQL** 或 **MySQL** 连接，在 **SSH 隧道**中选择已保存的主机。
5. 添加**验证器**前，先保留一种独立的备用登录方式。如果使用同步，请先升级所有设备上的客户端。旧版客户端无法打开包含验证器的工作区。

### 查找和切换项目

搜索范围包括分组名、项目名和便签正文。分组按自然顺序排列，“未分组”排在最后。每组中最近修改的项目排在最前面。

- **macOS** — 按 ⌘N 新建项目，按 ⌘K 搜索，按回车键打开选中的项目。编辑 Markdown 时，按 ⇧⌘K 插入链接。按 ⌘W 关闭当前标签页。
- **Android** — 点按项目打开，长按编辑详情。手机上可以在**工作区**和**已打开**之间切换，横向滑动标签栏查看更多标签页。宽屏设备会保留侧栏。要为同一台主机再开一个终端，选择 **⋮ → 新建 SSH 会话**。

两端均支持简体中文和英文、浅色和深色主题。终端内置 Source Code Pro 字体，支持调整字号。

## 在标签页中工作

### SSH 与文件传输

你可以快速连接，也可以保存主机。SSH 支持密码和私钥认证，包括受口令保护的私钥。如果已信任的主机指纹发生变化，PocketSSH 会阻止连接。

终端支持 UTF-8、宽字符、备用屏幕、括号粘贴模式和窗口大小调整，最多保留 5,000 行回滚记录。macOS 支持拖动跨行选择文本，按 ⌘V 粘贴。Android 快捷键栏提供 Esc、Tab、Ctrl-C、先按 Ctrl-A 再按 D 的组合操作、回车键和方向键。

| 传输方式 | 操作 |
| --- | --- |
| SFTP 上传 · macOS | 从访达将文件拖到已连接的终端，确认远程目录并处理同名文件。 |
| ZMODEM 上传 · 两个平台 | 在远程终端运行 `rz`，然后选择本地文件。 |
| ZMODEM 下载 · 两个平台 | 在远程终端运行 `sz file1 file2`，然后选择本地保存位置。 |

ZMODEM 使用当前终端通道，也适用于嵌套的 SSH 会话。远程主机需安装 `lrzsz`。ZMODEM 单个文件必须小于 4 GiB。两种传输方式都只支持普通文件。

<details>
<summary>传输目录与取消操作</summary>

使用 SFTP 时，Bash 和 Zsh 可以通过仅在当前会话生效的钩子报告当前目录。无法获取目录时，请手动输入。覆盖已有文件要求服务器支持原子替换。

ZMODEM 下载遇到同名文件时会添加数字后缀，保留原文件。上传时由远程 `rz` 的选项决定如何处理同名文件。在传输界面取消或按 Ctrl-C 即可中止传输。取消或断开连接后，应用会删除未下载完整的文件。ZMODEM 不支持断点续传。

</details>

### PostgreSQL 和 MySQL

首次同步 MySQL 连接前，请将所有设备更新到支持 MySQL 的版本。旧版无法读取含 MySQL 连接的工作区。

你可以直连数据库，也可以通过已保存的 SSH 主机建立隧道。在连接设置中配置 TLS 和服务器证书。删除 SSH 主机前，请先为使用该主机的数据库连接更换隧道。

你可以浏览数据库对象，执行当前语句、选中的 SQL 或编辑器中的全部 SQL。连接默认以只读模式打开。修改数据前，请切换到读写模式。取消查询不会撤销已生效的更改。

**导出 CSV** 只保存当前页显示的结果。长文本可能已截断，二进制字段只显示字节数。关闭标签页或退出应用前，请保存重要的 SQL。

### Markdown 便签

将操作手册、常用查询和故障记录与相关连接放在同一分组。内置的 Tiptap 编辑器支持离线使用。编辑后约一秒，应用会在本地保存内容。切换标签页时也会保存。

| 模式 | 用途 |
| --- | --- |
| **实时编辑** | 设置文本格式、编辑表格、勾选任务和插入图片。 |
| **源码** | 精确控制 Markdown 语法和空格。实时编辑会自动规范部分格式。 |

在 macOS 上，可以粘贴截图、拖入图片或选择**插入图片**。在 Android 上，选择**插入 → 插入图片**。如需离线查看同步过来的图片，请先联网打开图片，让应用缓存到本机。

**macOS 导出的 Markdown 和图片均未加密。** 请将 Markdown 文件和配套的资源文件夹放在一起。

### 验证器

你可以手动输入 Base32 密钥、粘贴 `otpauth://totp/` 链接，或导入单个账号的二维码。两端都在本机识别二维码。macOS 支持框选屏幕区域或打开图片文件。Android 支持相机扫码或选择图片。保存前，请核对服务名称和账号。

在 Android 上，相机直接在验证器编辑器内打开。扫码返回后，工作区保持解锁。离开应用时，应用锁仍按设置生效。项目名称默认取自服务名称或账号。展开**高级设置**可以修改项目名称、算法、验证码位数和更新周期。

查看或复制隐藏的密钥时，请输入统一加密密码。密钥显示期间，再次复制无需输入密码。30 秒后或应用失去焦点时，密钥会自动隐藏。PocketSSH 会在 30 秒后尝试清除自己复制到剪贴板的密钥。

每个标签页显示当前验证码和剩余有效时间。点击复制时，应用会重新计算验证码。30 秒后，如果剪贴板仍是该验证码，应用会尝试清除它。请保持设备时间准确。

- 支持 SHA1、SHA256 和 SHA512 算法，验证码为 6 至 8 位，更新周期为 1 至 300 秒。不支持 HOTP 或厂商专用的批量迁移二维码。
- 搜索不包含密钥。加密同步包含密钥，也会同步删除操作。如果把登录凭据和 TOTP 密钥放在一起，能解锁工作区的人就能同时访问两者。

<details>
<summary>二维码识别与权限</summary>

Android 只在相机扫码时申请相机权限。扫码界面和验证器编辑对话框禁止截屏。macOS 使用系统截屏工具框选区域，不保存图片文件，识别后恢复原剪贴板内容。

</details>

## 加密同步

你可以只在本机使用 PocketSSH。macOS 使用本地加密资料库，Android 使用 Keystore 保护本地存储。Android 的**设置 → 安全**提供应用锁，也可以启用生物识别解锁。开启应用锁后，普通界面仍然允许截屏。

1. 在同步设置中选择存储服务。所有设备使用相同的同步位置和加密密码。
2. 在资料最新的设备上手动同步。检查同步结果后，再接入另一台设备。
3. 在第二台设备上同步，确认分组和项目齐全。

| 存储服务 | 配置方法 |
| --- | --- |
| [S3](docs/development/s3-sync.md) | 填写 HTTPS 端点、区域、存储桶和访问凭据。测试连接只检查读取权限。同步一次修改才能验证写入权限。 |
| Cloudflare R2 | 使用存储桶的 S3 API 端点，区域填 `auto`。将凭据的权限限定在该存储桶内。 |
| [OneDrive](docs/development/native-migration.md#onedrive-加密同步) | 填写支持 Microsoft 个人账号的应用客户端 ID，通过系统浏览器登录。资料保存在应用专用文件夹中。自行构建时需注册与客户端匹配的回调地址。 |

首次同步后，两端会在启动、修改资料和正常退出时自动同步。Android 上，切换到其他类型的标签页或关闭当前便签后，待执行的自动同步才会继续。强制退出可能跳过最后一次同步。

云端数据使用 Argon2id 派生密钥，使用 XChaCha20-Poly1305 加密并验证完整性。已保存的凭据随项目同步。OneDrive 授权令牌只保留在本机。多台设备同时修改同一项目时，应用可能保留冲突副本。**删除操作也会同步到其他设备。**

<details>
<summary>备份、更改密码与升级工作区</summary>

- 备份整个云端文件夹或存储桶中同步前缀下的全部对象。V4 索引（`workspace-v4.enc`）、便签正文（`v4-note-<id>.enc`）和图片（`v4-attachment-<id>.enc`）分别加密存储。备份 macOS 本地资料时，请一并保存加密资料库、`notes-v4` 和 `attachments` 目录。
- 同步时，每条便签的 Markdown 正文上限为 2 MiB，单个加密对象上限为 32 MiB。图片在首次查看时下载。
- 更改本地密码不会重新加密现有云端工作区。在 macOS 上确认重建后，本地资料会替换云端索引。重建无法找回仅存于云端的项目。
- 升级前，请先让所有 V3 设备完成同步。如果云端还没有 V4 索引，首次同步会导入 V3 工作区。V4 索引建立后，V3 客户端后续的修改不会再导入。核对完所有设备前，请保留备份。

</details>

## 从源码构建

PocketSSH 的两端共用 Rust 核心。macOS 界面使用 SwiftUI 和 AppKit，Android 界面使用 Kotlin。两端内置相同的 Markdown 编辑器，共用一份翻译表。

### macOS

构建环境为 macOS 14 或更高版本，需安装 Rust 和 Swift 工具链。

```sh
scripts/build-macos.sh
```

输出文件为 `build/macos/PocketSSH.app`。

脚本静态链接 Rust 核心，对应用做临时签名并检查应用包的完整性。构建成功后，脚本会退出旧版并打开新包。**退出会断开当前 SSH 会话。** 应用未经 Apple 公证。

### Windows 11 x64（内测）

绿色版请完整解压到可写目录。资料位于 PocketSSH.exe 旁的 Data 文件夹，更新时请保留。详见[使用与备份说明](windows/PocketSSH/Portable.txt)。

使用 .NET 10、Python 3 和 Rust MSVC，运行 `scripts/build-windows.ps1`，再执行 `scripts/test-windows-package.ps1`。见 [Windows 构建和验收记录](docs/development/windows-relaunch-plan.md)。

### Android

构建脚本在 macOS 上运行。请安装 JDK 21、Android SDK 36、NDK `28.2.13676358`，并添加 Rust 的 Android 编译目标。

```sh
rustup target add aarch64-linux-android
scripts/build-android.sh
```

输出文件为 `build/PocketSSH-android-arm64-debug.apk`。原始 APK 位于 `build/app/outputs/apk/debug/app-debug.apk`。

当前仅构建 ARM64 版本，最低支持 Android 8.0（API 26），使用调试证书签名。

### 测试与检查

```sh
cargo test --lib --features database
cargo clippy --all-targets -- -D warnings

# 语言选择、翻译覆盖率和占位符替换
python3 scripts/test-localization.py
sh scripts/test-localization.sh

# Android 单元测试
(cd android && ./gradlew testDebugUnitTest)

# 使用测试窗口和临时数据运行 macOS 原生界面回归测试
scripts/test-workspace-tree.sh
scripts/test-authenticator.sh
scripts/test-notes.sh
scripts/test-local-vault.sh
scripts/test-auto-sync.sh
scripts/test-terminal-focus.sh
sh scripts/test-terminal-selection.sh
scripts/test-window-behavior.sh
sh scripts/test-settings.sh
sh scripts/test-file-drop.sh
```

测试覆盖本地 SSH 连接、指纹确认、身份认证、终端响应、加密存储、同步合并和条件写入，也包括原生界面的焦点、窗口和文件拖放。macOS 文本选择测试覆盖拖动选择、跨行复制、宽字符和粘贴。

### 界面翻译

两端共用 `localization/en.json`，将中文原文映射为英文界面文案。主机名、路径和数量通过 `{0}` 这样的占位符传入。切换语言不会改变内部状态标识或已保存的记录。

修改翻译表后，运行以下命令重新生成两端的语言资源。

```sh
python3 scripts/generate-localizations.py
```

### Markdown 编辑器

修改 `editor/` 中的文件后，在仓库根目录重新构建内置编辑器并运行测试。

```sh
(cd editor && npm ci --ignore-scripts && npm run build)
scripts/test-notes.sh
```

### 补充验证与文档

- 确认 `PATH` 中可以找到 `lrzsz` 后，运行 `cargo test -p pocketssh-core zmodem -- --include-ignored` 检查 ZMODEM 集成。
- 本地测试无法覆盖所有云存储服务、Android 输入法和远程终端应用。OneDrive 授权和条件写入还需使用真实账号验证。
- [开发与迁移记录](docs/development/native-migration.md)和 [S3 配置说明](docs/development/s3-sync.md)均为中文。历史设计和概念图与当前应用可能有差异。
- [项目约定](AGENTS.md)说明了维护平台、开发流程和数据保护要求。
