# 项目约定

- 产品名称 PocketSSH，目标平台 macOS、Android、Windows。
- 使用 Rust 共享核心与原生界面：macOS 使用 SwiftUI，Android 使用 Kotlin，Windows 使用 WPF / C#。连接、数据、同步通过独立接口与界面隔离。
- macOS、Android 保持现有开发、验证和打包流程；Windows 已开始开发，采用 Rust C ABI 与 WPF 原生界面，以最新 macOS 设计为参考。Windows 运行结果须经 Windows 环境验证后再声明。
- macOS 重新打包成功后自动退出旧版并打开本次新包，避免继续使用旧进程；退出会断开 SSH 会话。
- 视觉参考 Termius；会话树、多标签和键盘习惯参考 SecureCRT。
- 不把演示状态包装成已实现功能；未经确认不扩大第一版范围。
- 密码、私钥和同步口令不得进入源码、普通配置、测试夹具或日志。
- 新增数据库字段前，说明必要性及现有字段能否满足，并等待用户具体确认；本文档不代表字段授权。
- 如需使用 PHP，使用 /Applications/XAMPP/bin/php。
