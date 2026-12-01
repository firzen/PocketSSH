# PocketSSH

面向 macOS 和 Android 的轻量 SSH 客户端，支持用户自有存储的加密配置同步。

## 当前状态

项目处于界面实现与技术验证阶段，已加入 Flutter 源码；平台工程尚待 SDK 生成，SSH 和同步功能尚未实现。

- [开发计划](docs/development/plan.md)
- [技术架构](docs/development/architecture.md)
- [界面与交互规范](docs/design/specification.md)
- [交互界面稿](docs/design/interface-prototype.html)

界面体验参考 SecureCRT 的会话管理习惯与 Termius 的视觉风格。原型中连接、同步和命令执行均为演示。

第一里程碑：在 Mac、Android 真机上完成 SSH 登录、中文输入、vim/tmux 和终端尺寸变化验证。

## 已落地的源码

已加入 Flutter 响应式工作空间、空状态、主机搜索、快速连接表单校验、独立标签及命令草稿。桌面双击主机打开标签，移动端点击进入。配置仅保留在内存，退出后清空。

SSH、真实终端、安全存储、持久化和 WebDAV 尚未实现；界面不会模拟连接成功。连接适配接口位于 `lib/sessions/session.dart`。

## 本地运行

当前开发环境尚未安装 Flutter SDK，以下步骤需在安装 Flutter 并通过 `flutter doctor` 后执行：

```sh
flutter create --platforms=macos,android --project-name pocketssh .
flutter pub get
flutter analyze
flutter test
flutter run -d macos
```

平台目录需要由 Flutter 工具生成。应用标识与发布签名尚未确定，生成的默认值仅供本地技术验证。Android 运行前连接设备并使用 `flutter devices` 查找设备编号。

本轮未运行编译、静态分析或组件测试，尚不能视为 M1 验收通过。
