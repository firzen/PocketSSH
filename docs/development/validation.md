> 历史 Flutter 阶段资料：2026-12-02 起迁移为 Rust + 原生界面，本文不代表当前实现状态。参见 README 和 native-migration.md。

# M1 验证记录

日期：2026-12-01。

## 工具链

- Homebrew Flutter 3.50.1，Dart 3.14.0，Apple Silicon。
- Android SDK 36、Build Tools 36.0.0 / 28.0.3，Java 17。
- macOS / Android 平台工程已生成，默认应用标识仅用于开发。
- Flutter SDK 与 Gradle 镜像下载包均核对官方 SHA-256 后使用。

## 已验证

- `flutter analyze` 无问题。
- `flutter test`：空状态、快速连接字段校验、进入终端与取消认证，共 3 项。
- `dart run tool/validate_ssh.dart /tmp/pocketssh-validation-venv/bin/python`：本机隔离 SSH 服务，密码及主机密钥运行时生成，仅绑定 127.0.0.1；通过指纹回调、密码认证、PTY、UTF-8 中文输出、输入回显、尺寸调整请求与关闭。
- 修复真实连接关闭时未处理的 socket future 异常，复测退出码 0。

复现本地 SSH 验证：创建临时 Python venv 并安装 paramiko，将 Python 路径传给上述 Dart 工具。验证工具不保存密码或密钥。

## 未完成

- 已安装 Xcode 27.2、切换开发目录并完成首次初始化；`flutter run -d macos` 已成功构建并启动，应用进程与 Dart VM Service 正常。窗口通过 `open` 打开；完整交互与输入法验收仍未完成。
- Android Debug APK 构建成功：`build/app/outputs/flutter-apk/app-debug.apk`。当前未连接 Android 真机，尚未安装运行。
- 中文输入法、vim、tmux、复制粘贴、后台、网络切换和 Release 包体积尚未验收。
- 持久化信任记录与安全存储仍待开发。

本机 SSH 协议验证不能替代双端原生运行验收。

## 私钥认证增量验证

- 支持导入或粘贴 OpenSSH、PKCS#1 RSA、SEC1 EC 私钥，口令和密钥只在内存中传给 SSH 适配器，不保存到配置。
- 通过运行时生成的带口令 Ed25519、RSA 私钥进行本机 SSH 认证、PTY 和输入输出验证，错误口令解析被拒绝；未将私钥或口令加入源码及测试夹具。
- 验证命令：在原本机 SSH 验证命令末尾追加 `ed25519` 或 `rsa`。
- OpenSSH CA 签发的用户证书目前不支持；不是所有扩展名为 `.pem` 的文件都属于支持的私钥格式，PKCS#8 尚未支持。

2026-12-02：私钥功能的 macOS Debug 与 Android Debug 构建均成功，4 项组件测试及静态检查通过。Android 文件位于 `build/app/outputs/flutter-apk/app-debug.apk`。本机代理限制依赖下载速度，最终使用直连并保留 Flutter 镜像完成构建；真机文件选择和认证仍待验收。
