# PocketSSH

macOS 与 Android 原生 SSH 客户端，使用 Rust 共享核心、SwiftUI 与 Kotlin 原生界面，不依赖 Flutter。

当前阶段只开发、验证与打包 macOS；Android 已暂停，待用户明确恢复。

## 当前功能

- 主机与分组保存、搜索、快速连接、多会话、断开和重新连接。
- SSH 密码、私钥和带口令私钥认证；首次核对并保存主机指纹，指纹变化阻止连接。
- Rust 解析终端屏幕，两端原生绘制颜色、宽字符和光标；支持输入法提交、方向键、控制键、复制当前屏幕、粘贴、滚动历史、PTY 尺寸调整。
- macOS Keychain、Android Keystore 保护主机、用户选择记住的凭据与 S3 访问密钥。
- 手动 S3 加密同步，支持完整 Endpoint、七牛 Marker 分页和通用 S3 V2 分页。加密密码由用户输入，可选保存在本机钥匙串；支持明确确认后用本机资料重建云端同步。

当前不提供主机删除传播、原地密码更换、自动同步、WebDAV、终端文字选择/搜索、Android 后台常驻服务。不能承诺进程被系统终止后的连接持续。

## 构建

macOS：`scripts/build-macos.sh`，输出 `build/macos/PocketSSH.app`。图标沿用迁移前资源；本机构建使用 ad-hoc 签名，尚未公证。

Android（暂停，不执行构建）：安装 Rust 的 `aarch64-linux-android` target、Android SDK 36 与 NDK 28.2.13676358，运行 `scripts/build-android.sh`，输出 `build/app/outputs/apk/debug/app-debug.apk`。当前仅 ARM64、Android 8 及以上，Debug 签名。

测试：`cargo test --lib`；检查：`cargo clippy --all-targets -- -D warnings`。

旧 Flutter 源码保留在仓库外迁移归档；其文档是历史资料。当前实现与验证边界见 `docs/development/native-migration.md`。
