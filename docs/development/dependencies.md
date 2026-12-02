> 历史 Flutter 阶段资料：2026-12-02 起迁移为 Rust + 原生界面，本文不代表当前实现状态。参见 README 和 native-migration.md。

# M1 依赖核实

2026-12-01：dartssh2 4.2.0、xterm 4.0.0，均为 MIT 许可，支持 Dart 3；xterm 最低 Flutter 3.19。已检查发布包源码的认证、指纹回调、PTY、尺寸调整与关闭 API。最终解析版本以 pubspec.lock 为准。

依赖来源：
- https://pub.dev/packages/dartssh2
- https://pub.dev/packages/xterm

macOS 与 Android 是本轮验证目标。维护状态和 API 核实不等于已通过真机输入法、vim、tmux 或后台测试。

Flutter 3.50 将 Material 组件移入独立 `material_ui` 包，本项目已迁移到 1.12.0，避免使用弃用入口；具体解析版本见 pubspec.lock。
