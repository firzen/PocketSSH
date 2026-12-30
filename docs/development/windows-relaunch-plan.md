# Windows 版重新规划（已确认，实施中）

## 已确认决策

采用 WPF + Rust，首轮 Windows 11 x64；推进全部功能补齐，体验尽可能与 macOS 一致。无需迁移旧 Windows 资料，使用独立新资料目录，不读取旧版文件。各阶段为实施顺序，不代表缩减最终范围。

## 目标与现状

恢复 PocketSSH Windows 桌面版，保持 Rust 共享核心与原生界面隔离。方案已获确认并开始实施；功能与发布状态以实际验收为准。

当前基线为 0.9.1。历史 Windows 客户端使用 C# / WPF / .NET 10，通过 Rust C ABI 调用核心，曾提供主机、分组、搜索、多标签、认证、指纹确认、基础终端与设置；在提交 842120f 中移除。历史发布记录明确留下交互 SSH、输入法、高 DPI、重连验证缺口，同步、传输界面、选择和本地化也不完整，不能直接把旧包视为可用基线。

## 推荐技术路线

- 界面：C# + WPF，使用实施时仍受支持的 .NET LTS 稳定补丁。历史工程逐模块提取可用代码，围绕当前接口重新组织。
- 核心：现有 Rust，Windows MSVC 目标，生成 pocketssh_core.dll。复用 pocketssh_call / pocketssh_free 等 C ABI；UTF-8、线程边界、所有权和错误映射集中在 CoreClient 中。
- 终端：优先复用核心终端状态，由 WPF 自定义视图绘制；先验证中文输入、字体、选择和持续输出性能。若达不到验收要求，暂停后续功能，单独评估渲染替代方案。
- 编辑器：后续便签阶段通过 WebView2 承载现有 editor 资源，仅暴露必要的受控桥接接口；安装包处理运行时缺失场景。
- 系统集成：独立 Windows 平台层处理 DPAPI、文件选择、剪贴板、窗口、快捷键和浏览器授权回调。

选择 WPF 的依据是历史代码可参考、原生桌面交互可控，并可集中解决终端可靠性。WinUI 3 作为备选：符合微软的新应用方向，但需重新验证终端绘制、输入法、窗口和部署链路，本项目暂不同时维护两套界面。

建议首轮支持 Windows 11 x64；Windows ARM64 和 Windows 10 兼容性作为单独决策，完成对应实机验证后再承诺。当前 macOS、Android 的构建与发布流程保持现状。

## 界面与交互

视觉参考 Termius；会话树、多标签、键盘操作参考 SecureCRT。左侧工作区和分组树，顶部会话标签，中心终端，按需展开文件传输面板。连接中、等待指纹、认证失败、已断开均有真实状态；关闭标签与退出应用处理活动会话确认。

支持 Ctrl 系列 Windows 快捷键、右键菜单、树与标签的键盘导航、焦点恢复、浅深主题、高 DPI 和多屏。功能未完成时不提供可误认为可用的入口。界面实施和验收时按 ui-craft 的 audit 规则检查。

## 分阶段范围与验收

### P0：可行性验证

恢复 Windows 构建入口与 CI，当前核心 DLL 加载、版本查询、JSON 调用及内存释放通过；在 Windows 实机连接测试服务器，验证中文输入、vim/tmux、窗口缩放、持续输出、断开和重连。输出可运行的内部验证包和问题清单。此阶段通过后才确定后续排期。

### P1：SSH 内测版

实现加密本地工作区、主机和分组管理、搜索、多标签、密码与私钥认证、指纹信任、终端输入输出、选择复制粘贴、窗口尺寸同步、手动重连、基础设置与本地化。认证能力以当前核心实际支持为准。

验收：多会话切换不串输入；中文组合输入不提前发送；Ctrl-C、方向键、功能键与常用终端程序工作正常；100%/150%/200% DPI 和多屏切换可用；连接取消与关闭释放资源；重连不重放输入；锁定和解锁不丢失配置。

### P2：同步与文件传输

接入现有云端传输和 V4 工作区协议，完成手动同步、冲突交互及后续自动同步；实现 SFTP 浏览、上传下载、取消和失败反馈。各云提供方逐项验证，OneDrive 授权回调另行接入和验收，不将未完成提供方计入支持范围。

验收：与 macOS、Android 互相读写测试工作区，验证冲突、删除、失败重试与锁定行为；传输断线不报告成功，取消后不继续写入；已有同步回归持续通过。

### P3：其他工作区能力

按确认的优先级接入便签、验证器、PostgreSQL 和 MySQL。便签复用现有编辑器、正文与附件模型；数据库复用核心连接和隧道能力。每项独立验收，不把与 macOS 功能齐平作为 P1 发布条件。

### P4：正式发布

完成独立资料目录验证、签名与安装升级策略、崩溃及退出恢复检查、支持系统实机矩阵和发布说明。先提供自包含 x64 ZIP 内测包；公开稳定版建议提供签名安装包，安装器选型和证书条件在该阶段确认。更新检查先提示下载，自动替换另行规划。

## 数据与安全

复用现有工作区和同步模型，不计划新增数据库字段。确需新增时，逐项说明必要性、已有字段能否满足并取得具体确认。

本机秘密通过 Windows DPAPI 等系统保护能力保存，跨设备解锁使用现有核心协议。不得将密码、私钥和同步口令写入源码、普通配置、测试夹具或日志。不读取或迁移旧 Windows 客户端资料。

## 工程与验证

建议目录 windows/（界面、CoreClient、平台服务和测试）、scripts/build-windows.ps1（构建打包）、Windows CI（核心测试、C ABI 烟测、界面启动和包完整性）。共享核心有变化时继续运行现有 macOS、Android 所需回归。

Windows 本机或虚拟机承担输入法、终端、DPI、剪贴板和升级测试；CI 启动成功仅证明烟测通过。当前 Mac 上不能据此宣布 Windows 交互验收完成。发布包验证 DLL 架构、依赖完整性、版本一致性、签名状态和 SHA256。

## 技术参考

- WPF：https://learn.microsoft.com/en-us/dotnet/desktop/wpf/overview/
- Windows App SDK：https://learn.microsoft.com/en-us/windows/apps/windows-app-sdk/
- WinUI 3：https://learn.microsoft.com/en-us/windows/apps/winui/

## Windows 0.9.1 内测交付

下载或复制整个 PocketSSH-windows-x64-preview.zip，解压到独立目录并运行 PocketSSH.exe。自包含 .NET 运行时。首次启动设置解锁密码。绿色版资料保存在 PocketSSH.exe 旁的 Data 目录，使用当前账户的 DPAPI 和由密码保护的数据密钥。解压到可写目录，更新前退出并备份 Data。不会自动导入旧资料，详见[绿色版使用说明](../../windows/PocketSSH/Portable.txt)。未签名，尚未发布正式版本。

新版压缩包根目录放置 PocketSSH.exe 启动器和 Portable.txt。应用、运行库、编辑器和字体放在 App 子目录，首次运行仍在根目录创建 Data。从旧平铺版升级时，退出旧程序后将新版解压到新目录，再复制整个 Data 到新版根目录。Windows 打包脚本的本地烟测目录为 build/windows/portable/PocketSSH。

详见 [Windows 与 macOS 审计及整改复核](windows-macos-parity-audit.md)。

### 已接入的操作

- 分组树合并 SSH、数据库、便签和验证器。Ctrl+Shift+P 调出项目选择器，搜索支持便签正文。Ctrl+Tab 切换，Ctrl+Shift+W 关闭，Ctrl+Shift+L 锁定。终端使用 Ctrl+Shift+C/V 复制粘贴。
- 支持 SSH 临时或保存凭据、指纹确认、历史搜索、缩放、SFTP 浏览、上传下载、拖放、进度取消和 ZMODEM。
- PostgreSQL、MySQL 支持直连或通过已验证主机建立 SSH 隧道，默认只读。支持对象、结构、索引、分页、筛选、排序、详情、SQL 执行和取消。
- 便签通过 WebView2 加载随包提供的共享编辑器。支持实时与源码模式、查找替换、表格、加密图片和自动保存。WebView2 初始化失败时可用文本模式。验证器支持手动输入、otpauth 链接、二维码图片识别及导出。
- 支持简中、繁中、英文及浅深主题。部分操作反馈和核心错误仍为简中。锁定遮蔽工作区，保留会话。自动锁定默认 15 分钟。
- V4 同步覆盖 S3/R2、OneDrive、删除回执、冲突副本和附件。自动同步在启动、修改后、每 5 分钟及退出时尝试，同步前后校验已打开便签的编辑快照。OneDrive 要求在 Microsoft 应用的桌面重定向地址登记 `http://localhost:51239/`。配置同步后改密会要求确认，先同步再按云端版本重建。

### 构建和验证

Windows 需要 .NET 10 SDK、Python 3、Rust MSVC 和 Visual Studio C++ 工具。运行 `scripts/build-windows.ps1`，再运行 `scripts/test-windows-package.ps1`。烟测使用独立随机目录创建并清理工作区。macOS 可安装 MinGW-w64，将 .NET 10、Rust 和 Python 3 放入 PATH，运行 `scripts/build-windows-cross.sh`。两个入口均通过 `scripts/windows-sqlx.py` 在 target 中生成锁定版本 SQLx 的临时副本，将已建立的隧道套接字交给驱动，保留远程 TLS 名称。升级 SQLx 时需要复核这一处适配。

本轮在 macOS 上通过 .NET Release 构建、Windows GNU x64 核心及测试可执行文件交叉编译、ZIP 完整性和 PE 导出检查。共享核心测试 69 项通过、5 项跳过。DatabaseChecks、TerminalTests、VaultTests 通过。未执行 Windows 原生 UI 烟测、真实云账号及数据库 TLS 联调。正式发布前还需要验证中文 IME、高 DPI、多屏、WebView2 焦点、升级后解锁及签名。不要把本轮交叉编译视为完成这些验收。
