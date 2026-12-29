# PocketSSH Windows 对照 macOS 第二轮审计

## 整改结果 · Windows x64 0.9.1

2026-12-29。下列 16 项均已修改代码。后文保留整改前的依据和复验步骤，原行号指向当时的代码。Windows 交互验收仍需在实机执行。

| 编号 | 改动 | 主要实现文件（windows/PocketSSH） |
|---|---|---|
| 01 | 主窗失焦、锁定或切走标签时遮蔽动态码，恢复时重新计算 | Authenticator.cs |
| 02 | 导入和清除私钥时清空无关输入，保存和连接时只构造当前方式的凭据 | HostEditor.cs、Vault.cs |
| 03 | 自动同步和应用云端结果时排除非模态文件浏览器，保留编辑窗口和快照检查 | SyncWorkspace.cs |
| 04 | 监听加载超时、导航失败和进程退出。显示最后收到的正文，可重试、另存或核对后继续。恢复正文副本不含图片文件 | Notes.cs、NoteActions.cs |
| 05 | 复制数据库配置去掉密码，删除关联主机可批量换绑，当前会话内可编辑配置 | DatabaseActions.cs、DatabaseProfiles.cs、DatabaseTab.cs |
| 06 | 显示 SQL 执行范围，Ctrl+Shift+Enter 运行全部，关闭和退出按执行状态与草稿确认 | DatabaseTab.cs、DatabaseActions.cs、Navigation.cs |
| 07 | 禁用 TLS 时展示风险提示，隐藏 CA 且连接请求不携带 CA | Database.cs |
| 08 | 直接编辑已打开便签和验证器，保留编辑器，更新标题。确认删除后再清理标签 | NoteLifecycle.cs、Authenticator.cs、WorkspaceUI.cs |
| 09 | 历史搜索实时计数、双向循环，读取失败时回退到当前屏幕并支持重试 | Transfer.cs、TerminalScreen.cs |
| 10 | 补充控制字符和左 Alt 的 Meta 输入，排除 AltGr 组合，保留 Ctrl+空格给输入法 | TerminalInput.cs、TerminalView.cs、TerminalScreen.cs |
| 11 | 同步错误、冲突及退出进度使用独立区域，状态栏保留最近同步时间 | MainWindow.xaml、SyncWorkspace.cs |
| 12 | 标签标记、快捷键提示动态绑定主题，新建按钮辅助名称随语言更新 | MainWindow.xaml.cs、WorkspaceUI.cs |
| 13 | 剪贴板 30 秒后若被占用，最多追加 20 次重试，每次间隔 250 毫秒，清除前复核序列号 | AuthenticatorPrivacy.cs |
| 14 | 动态码显示剩余秒数，复制成功反馈持续两秒 | Authenticator.cs |
| 15 | 按当前标签显示便签字数、修改时间及保存状态或数据库引擎。会话数只含 SSH 和数据库 | MainWindow.xaml.cs、NoteLifecycle.cs、DatabaseActions.cs |
| 16 | 新建项目支持方向键、回车和数字 1–6，依次为 SSH、MySQL、PostgreSQL、便签、验证器、分组。可指定分组并预置对应端口 | WorkspaceUI.cs、DatabaseActions.cs |

### 本次验证

- WPF Release 编译无警告和错误。DatabaseChecks、TerminalTests、VaultTests 通过，新增覆盖数据库复制与换绑、历史检索、控制键、Meta 和凭据筛选。
- Rust 共享核心 69 项通过，5 项跳过。Windows x64 交叉构建、PE 与 DLL 导出、ZIP CRC 和 SHA-256 校验通过。交叉构建的 SQLx 依赖有编译警告。
- 已扩展 scripts/test-windows-package.ps1 验证两个引擎的预设端口。本轮在 macOS 上执行，未运行 Windows 原生 UI 烟测、WebView2 故障注入、剪贴板争用、读屏、实际键盘布局、SFTP 与云端并发或数据库 TLS 联调。交付包未签名。

## 整改前审计快照

2026-12-29 · 0.9.1 · 当前工作区，含未提交的 Windows 实现。仅审计，不改产品。W 为 windows/PocketSSH，M 为 macos/Sources/PocketSSH。对照 [上轮清单](windows-macos-parity-audit.md) 的实现和验收路径，按 ui-craft 检查焦点、键盘、名称、对比度、状态和错误恢复。以下 16 项按用户场景合并，优先级是整改建议。代码路径已核对，触发步骤供 Windows 11 实机验收，未声称实机复现。

## P1　建议内测扩大前优先修复

| 编号 | 发现与证据 | 复验标准 |
|---|---|---|
| 01 | **动态码失焦仍可见。** M/Authenticator.swift:104–113 仅在应用活跃时生成并显示动态码。W/Authenticator.cs:115–125 的每秒刷新不检查应用状态。32、143 行的失焦保护只覆盖密钥和二维码。 | 打开验证码，Alt+Tab 到另一应用，原窗口应立即遮蔽，恢复后重新计算。确认锁屏和多窗口切换。 |
| 02 | **切换 SSH 认证方式会保留无关凭据。** M/PocketSSHApp.swift:216 只提交当前方式所需字段。W/HostEditor.cs:24–29、49–51 导入私钥时保留密码，清除私钥时保留口令，提交时组合三个字段。勾选保存后旧值进入加密主机记录，W/SyncWorkspace.cs:185 将主机序列化给同步核心。未发现由此产生明文日志。 | 用隔离资料分别从密码切私钥和反向切换。保存、重开、同步后检查非当前方式的字段为空，不输出真实凭据。 |
| 03 | **打开 SFTP 窗口会阻断自动同步。** W/Transfer.cs:172–175 将非模态文件窗口归属主窗。W/SyncWorkspace.cs:68–79 在有任何子窗时跳过自动同步，关闭文件窗口没有立即补跑。退出同步在 41–48、200、221–224 行先请求云端，随后可能仅因子窗仍在而拒收结果，提示本机资料已变化。Mac 的 M/AutoSync.swift:303 起不按全部子窗统一拦截。 | 保持 SFTP 浏览器打开，修改主机，验证编辑后、定时和退出同步。打开只读浏览窗口不应阻断。真实编辑冲突仍要拦截。 |
| 04 | **WebView2 运行中失败缺恢复路径。** M/NoteEditor.swift:92–97、262–267 检测导航失败和进程退出，提供重试、导出。W/Notes.cs:163–175、200–214 只对初始化阶段抛出的异常切换文本模式，未监听导航失败和进程退出。启动后快照一直失败时，关闭、同步和导出都可能受阻，见 W/Notes.cs:88–102、NoteActions.cs:11–24、33–36。 | 分别模拟页面加载失败和输入后编辑器进程终止。保留最后确认的正文，明确哪些内容未确认，允许重试或另存恢复副本，禁止静默丢弃。 |

## P2　影响高频操作和错误判断

| 编号 | 发现与证据 | 复验标准 |
|---|---|---|
| 05 | **数据库操作缺入口。** M/Workspace.swift:175–194、582–590 支持删除主机时替换关联隧道，以及复制数据库配置并去掉密码。M/PostgresWorkspace.swift:346 可从会话编辑连接。W/MainWindow.xaml.cs:78–85 只阻止删除，W/WorkspaceUI.cs:179–190、DatabaseTab.cs 缺后两项。 | 两个数据库依赖同一主机时可统一换绑。复制生成独立 ID 且密码为空。从会话修改配置不破坏当前 SQL。 |
| 06 | **SQL 写入和关闭提示欠具体。** W/DatabaseTab.cs:255–266 区分选中、当前、全部，但确认框未展示范围，也缺运行全部的组合键。W/MainWindow.xaml.cs:293、312 和 Navigation.cs:130 使用通用警告。M/PostgresWorkspace.swift:137–140、217–231、425 明确执行范围，按草稿和执行状态提示，说明取消无法撤销已生效修改。 | 用只读、可写、空白、带草稿、正在执行五种状态检查运行和关闭，确认范围与实际提交一致。 |
| 07 | **禁用数据库 TLS 缺警告。** W/Database.cs:41–43、81–82 只显示禁用选项，仍展示 CA 输入框。M/PostgresWorkspace.swift:1178–1189 在关闭时解释明文风险，验证模式才显示 CA。 | 切换 TLS 时同步更新风险提示和 CA 可用性，保持默认验证。 |
| 08 | **打开便签或验证器后需要先关标签才能编辑资料。** W/Authenticator.cs:13–16 对两类项目共用拦截，W/WorkspaceUI.cs:181–185 也限制删除。M/Workspace.swift:652–662、883–900 和 M/Authenticator.swift:128 可在当前面板改名或编辑。 | 打开便签时改名并保留光标和未落盘正文，编辑验证器后即时更新标题和动态码。删除需处理未保存状态。 |
| 09 | **历史搜索只有向后查找。** W/Transfer.cs:62–93 以 Enter 找下一条，读取失败仅报错。M/TerminalHistory.swift:43–55 有实时匹配计数、前后跳转和读取失败时的当前屏幕回退与重试。 | 多处匹配时键盘双向循环，显示位置和总数。读取失败后仍能检索当前屏幕。 |
| 10 | **终端控制键覆盖不全。** W/TerminalView.cs:164–204 显式转换 Ctrl+A 到 Z，未覆盖 Ctrl+[、Ctrl+反斜杠等控制符，也缺 Mac Option 对应的 Meta 前缀路径。M/TerminalView.swift:296–304 有相应转换。实际键盘布局与 IME 影响需实测。 | 隔离终端检查控制字节和 Meta 组合，保留 AltGr 输入与 Windows 系统快捷键。 |
| 11 | **同步失败提示会被终端输出覆盖。** W/SyncWorkspace.cs:43、78–79 与 W/MainWindow.xaml.cs:124、184–189、208–230 共用 Status，终端新帧或切换标签会重写它。退出只在状态栏提示。Mac 有 M/QuitSyncProgress.swift:9–30 及独立同步反馈。 | 持续输出时模拟断网，错误仍可追溯，退出等待状态持续可见，取消退出后焦点可恢复。 |
| 12 | **切换主题和语言未覆盖现有控件。** W/MainWindow.xaml.cs:127、272 创建时直接取画刷，W/DisplayPreferences.cs:109–124 刷新文案但没有重绑这些画刷。按 W/WorkspaceUI.cs 的调色板推算，旧提示色 #A7B4C4 在浅色背景 #F5F7FA 上仅约 1.96∶1。W/MainWindow.xaml:18 新建按钮的辅助名称固定简中。 | 深色打开会话再切浅色和英文，检查提示文字、连接标记和 Narrator 名称。用实际画刷核对小字至少 4.5∶1。 |
| 13 | **敏感剪贴板清理只有一次机会。** W/AuthenticatorPrivacy.cs:37–48 检查剪贴板序列号能避免误删其他内容，但定时器先停止，若正被占用则直接返回。此项是上轮保护目标的边界问题，未认定 Mac 一定能处理。 | 到期时短暂占用剪贴板，释放后有限重试，每次均核对序列号，用户后续复制内容必须保留。 |

## P3　信息与操作体验

| 编号 | 发现与证据 | 复验标准 |
|---|---|---|
| 14 | W/Authenticator.cs:110–125 仅进度条显示剩余时间，复制后按钮未反馈。M/Authenticator.swift:112–119 有秒数和已复制状态。 | 无需依赖进度条判断剩余时间，复制成功与失败有可读提示。 |
| 15 | W/MainWindow.xaml.cs:203–230 显示合计标签数，切非终端标签时清空状态。便签工具栏有保存反馈，但缺 M/Workspace.swift:995–1011 的字数、修改时间、数据库引擎和连接会话数区分。 | 混合打开四类项目，切换时状态栏正确反映当前内容。 |
| 16 | W/WorkspaceUI.cs:146–157 使用普通新建菜单，PostgreSQL 和 MySQL 合并一项。W/ProjectChooser.cs 是搜索已有项目。M/ProjectChooser.swift:64–111 的新建选择器可用方向、数字键选择类型，M/Workspace.swift:943–950 直接预置引擎和端口。 | 从指定分组通过键盘直接建两种数据库，保留分组并设对端口。 |

## 上轮结论复核和验证边界

- 已核对上轮 6 项 P1 的主要实现。退出延后清理、云端改密条件写入、便签同步前后快照、关闭前取快照、终端选区失效、二维码遮蔽均有代码。03、04、01、13 表明仍有边界场景未覆盖。
- 上轮 12 项 P2 中，临时连接、标签菜单、拖放与折叠记忆、数据库高亮及 CSV、便签复制和图片导出、正文复用、框选、显示偏好、输入法及逐行刷新、辅助名称和窗口布局已有实现。入口存在不能证明全流程通过。W/Notes.cs:74–87、Vault.cs:88–104 仍在界面线程处理定时保存及元数据写盘，需要测大型工作区延迟。
- 本轮重跑 DatabaseChecks、TerminalTests、VaultTests 均通过。git diff --check 通过，仅涉及已跟踪变更。scripts/test-windows-package.ps1:42–60 主要覆盖隔离建库、设置和关于，不能验证本报告的跨窗口行为。
- 未执行 Windows GUI、读屏、中文 IME、混合 DPI、WebView2 故障注入、真实云端、数据库隧道 TLS、SFTP 和 ZMODEM 传输联调。OneDrive 回调登记未核实。未把旧版迁移、系统专属差异和未实测项目直接列为缺陷。未修改应用源码或重打包。
