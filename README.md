<p align="center">
  <img src="macos/Assets/AppIcon.iconset/icon_128x128@2x.png" width="112" height="112" alt="PocketSSH 应用图标" />
</p>

<h1 align="center">PocketSSH</h1>
<p align="center"><strong>A native SSH client for macOS and Android.</strong><br />整理主机，切换会话，用自己的云存储同步连接资料。</p>

**把常用服务器放在同一个工作区。** PocketSSH 提供分组主机树、多标签终端和加密同步，在 Mac 与 Android 设备上管理 SSH 连接。视觉参考 Termius，会话组织与键盘习惯参考 SecureCRT。

应用使用 **Rust 共享核心、SwiftUI 与 Kotlin 原生界面**。当前处于开发阶段，支持本地构建；macOS 包使用 ad-hoc 签名，Android 包使用 Debug 签名。

## 从主机列表进入终端

1. **保存连接**：填写主机地址、端口、用户名，选择密码或私钥认证，可按需保存凭据并归入分组。
2. **核对指纹**：首次连接确认服务器指纹，已知指纹发生变化时阻止连接。
3. **切换会话**：从主机树连接服务器，在标签之间切换；每个会话保留独立的连接状态。

macOS 支持可调整宽度的侧栏、分组展开与搜索，双击主机连接、右键编辑。Android 手机通过底部导航切换主机和会话，宽屏并列显示侧栏与终端，长按主机编辑连接。

## 主要功能

| 主机与会话 | 原生终端 | 加密同步 |
| --- | --- | --- |
| 主机分组、搜索、快速连接、多标签、断开与重连。 | 颜色、宽字符、光标、中文输入、滚动历史、复制与粘贴。 | S3 / Cloudflare R2 或 OneDrive，云端保存一份加密资料。 |

- **SSH 认证**：密码、私钥和带口令私钥；私钥格式与算法取决于底层 SSH 库的支持范围。
- **终端交互**：方向键、控制键、备用屏幕、括号粘贴与 PTY 尺寸调整，最多保留 5000 行滚动历史。
- **macOS 文字选择**：鼠标拖选终端文字后复制，支持跨行和中文宽字符；⌘V 粘贴。
- **macOS 键盘操作**：连接后终端获得焦点；⌘W 关闭当前会话，活动连接关闭前确认。关闭窗口后可从 Dock 重新打开。
- **外观设置**：macOS 可调整界面字号、终端字体与字号；Android 默认内置 Noto Sans Mono CJK SC，支持调整终端字号。

## macOS 拖放上传文件

从 Finder 将一个或多个普通文件拖入已连接的终端，通过 SFTP 上传到服务器。

- 默认使用当前会话目录；Bash / Zsh 通过会话内目录报告获取位置，不修改远程配置文件。
- 无法获取当前目录时，手动指定远程目录。
- 上传前处理同名文件，过程中查看进度或取消。
- 当前不支持文件夹；覆盖已有文件需要服务器支持原子替换。

## 用自己的云存储同步

连接资料先保存在本机。需要跨设备使用时，在同步设置中选择 **S3 / R2** 或 **OneDrive**，各设备使用相同云端目标与加密密码。

### S3 / Cloudflare R2

填写 HTTPS Endpoint、Region、Bucket 和访问密钥，再测试连接并执行一次完整同步。支持完整 Endpoint、路径式访问及七牛 S3 地址；具体配置见 [S3 同步说明](docs/development/s3-sync.md)。

R2 使用控制台提供的 S3 API Endpoint，Region 为 `auto`，访问密钥限定到所需 Bucket。测试连接仅验证列举权限，完整同步才验证上传和读回。

### OneDrive

选择 OneDrive，配置已登记的 Microsoft 个人账户应用 Client ID，使用系统浏览器登录。资料保存在应用专属目录；授权使用 PKCE，不需要 Client Secret。自行构建时需正确登记对应平台回调，尤其是 Android 的包名与签名。协议及回调说明见 [OneDrive 实现说明](docs/development/native-migration.md#onedrive-加密同步)。

### 同步如何处理修改

云端正常同步仅维护一份 `workspace.enc`。本机当前资料、上次成功同步基准与云端资料进行三方合并，传播新增、修改和删除；本机修改优先，本机未修改的记录跟随云端。首次接入合并两端资料，同一主机采用本机记录。

没有变化时不上传；并发修改通过 ETag 条件写入检查并有限重试，上传后读回校验。第一次完整手动同步成功并保存后，启用启动与正常退出自动同步。系统强制终止进程时，不保证执行退出同步。

旧快照只在首次迁移时读取，迁移成功后不再扫描或追加历史；旧云端文件保留。多设备应全部升级到单文件同步版本。详细规则见 [当前同步方式](docs/development/native-migration.md#当前同步方式单份云端资料)。

## 数据保护与当前边界

- **本机资料**：macOS 使用统一加密密码保护本机资料，可选择自动解锁；Android 使用 Keystore 保护的加密存储。
- **云端密文**：Argon2id 派生密钥，XChaCha20-Poly1305 加密与认证。保存的连接凭据参与加密同步，OneDrive 授权令牌不进入同步快照。
- **密码保管**：当前不提供原地更换加密密码。macOS 明确确认后可用本机资料重建云端，此操作会替换云端单文件，不能恢复仅存在于旧云端的资料。
- **功能边界**：当前没有 WebDAV、定时同步、终端搜索、Android 终端文字选择或后台常驻服务，也不保证进程被系统终止后的 SSH 连接持续。
- **验证边界**：本机协议测试与原生界面回归不能替代真实云端、Android 真机输入法及完整远程 vim / tmux 工作流验证。OneDrive 真实账户授权及云端条件写入兼容性仍需联调。

## 本地开发

### macOS

需要 macOS 14 及以上、Rust 和 Swift 工具链。

```sh
scripts/build-macos.sh
```

输出 `build/macos/PocketSSH.app`。脚本静态链接 Rust 核心、执行 ad-hoc 签名并核验包完整性；成功后自动退出旧版并打开本次新包，退出会断开 SSH 会话。当前尚未公证。

### Android

需要 JDK 21、Android SDK 36、NDK `28.2.13676358` 及 Rust Android target：

```sh
rustup target add aarch64-linux-android
scripts/build-android.sh
```

输出 `build/PocketSSH-android-arm64-debug.apk`，原始包位于 `build/app/outputs/apk/debug/app-debug.apk`。当前仅构建 ARM64，最低 Android 8.0（API 26），使用 Debug 签名。

### 验证

```sh
cargo test --lib
cargo clippy --all-targets -- -D warnings

# macOS 原生回归，使用本机测试窗口及临时资料
scripts/test-local-vault.sh
scripts/test-auto-sync.sh
scripts/test-terminal-focus.sh
sh scripts/test-terminal-selection.sh
scripts/test-window-behavior.sh
sh scripts/test-settings.sh
sh scripts/test-file-drop.sh
```

测试覆盖本机 SSH、指纹确认、认证、终端响应、加密存储、同步合并与条件写入，以及原生焦点、窗口和拖放行为。`test-terminal-selection.sh` 覆盖 macOS 鼠标拖选、跨行复制、宽字符和粘贴。

## 项目结构与文档

```text
core/       Rust：SSH、终端解析、加密存储、同步与平台接口
macos/      SwiftUI / AppKit 原生界面
android/    Kotlin 原生界面
scripts/    构建、重启与本机回归脚本
docs/       设计、迁移与验证说明
design/     界面设计资源与概念预览
```

- [当前实现与验证记录](docs/development/native-migration.md)：包含历史演进，当前同步以文末单文件方案为准。
- [S3 同步配置](docs/development/s3-sync.md)：Endpoint、存储权限与同步约束。
- [项目约定](AGENTS.md)：平台、资料保护及开发范围。

`design/previews/` 是设计概念图，不作为已实现功能的截图。旧 Flutter 源码保留在仓库外迁移归档，历史设计文档不代表当前功能承诺。
