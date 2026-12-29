# PocketSSH Windows 与 macOS 功能及体验审计

2026-12-29 · 0.9.1 · 基于当前工作区源码，含尚未提交的 Windows 文件。按 ui-craft 的键盘、焦点、可访问名称、对比度及错误恢复规则检查。以下路径以仓库根为起点，W 指 windows/PocketSSH，M 指 macos/Sources/PocketSSH。未运行 Windows GUI，复现步骤均为待执行的验收用例。优先级按数据风险和操作频率排序。

## 2026-12-29 整改复核

下表对应原审计的 6 项 P1 和 12 项 P2。后文保留整改前的定位和验收场景，行号对应旧快照。当前结论来自源码、自动测试和交叉构建，Windows 桌面交互仍待实机验收。

| 原审计项 | 本次实现 | 重点复验 |
|---|---|---|
| P1 退出 | SyncWorkspace.cs 在关闭标签前等待便签快照与同步，取消后恢复焦点 | 断网取消后继续编辑 SQL |
| P1 改密 | SyncLifecycle.cs 先合并，确认后按云端版本条件重建，成功后切换本机密码 | 另一设备并发写入、断网、拒绝重建 |
| P1 便签同步 | 同步前后读取编辑快照，本地发生变化时阻止旧结果覆盖，刷新变更标签 | 多设备同时编辑 |
| P1 关闭便签 | Notes.cs 在关闭单个、批量或退出时读取编辑器，读取失败时中止关闭 | 中文上屏后立即关闭 |
| P1 复制 | TerminalScreen.cs 处理宽字符，内容、滚动或尺寸变化使原选区失效 | 连续输出时复制 |
| P1 锁定 | AuthenticatorPrivacy.cs 限时展示与失焦保护，剪贴板延时清除前检查内容，锁定覆盖子窗口 | 弹窗闲置、剪贴板被其他应用覆盖 |
| P2 SSH | HostEditor.cs 支持仅连接一次，复制配置去除凭据，可复制地址 | 重启后临时主机不存在 |
| P2 标签 | Navigation.cs 增加重命名、关闭其他或右侧、同主机新开。Ctrl+1 至 9 切换，Ctrl+Shift+B 切换侧栏，Ctrl+Shift+T 同主机新开 | 批量关闭取消与快捷键焦点 |
| P2 项目 | 分类与详情、组内新建、移动菜单、拖放、在线标记、选择恢复和折叠记忆 | 搜索不改变原折叠状态 |
| P2 数据库连接 | 支持试连而不保存配置 | 临时改地址后核对原配置 |
| P2 SQL | AvalonEdit 行号与高亮、分层对象、结果复制菜单、当前页 CSV | 多行字段、引号、分页、手选复杂语句 |
| P2 便签 | NoteActions.cs 支持复制、全文及带图片目录的 Markdown 导出，回收无引用附件 | 共享图片及撤销 |
| P2 保存性能 | VaultBodies.cs 复用未改变的加密正文 | 元数据仍需写盘，大型工作区需测界面延迟 |
| P2 验证器 | 屏幕框选识别，重新验证后限时查看、复制密钥 | 多屏混合 DPI、失焦 |
| P2 设置 | DPAPI 可选自动解锁、界面字号、紧凑布局、终端字体字号、多行粘贴确认 | 重启和手动锁定 |
| P2 终端 | 等待核心变化、按行重绘、预编辑和候选窗定位、原始按键修正 | 中文输入法及高吞吐输出 |
| P2 可访问性 | 终端光标对比度、带目标名的关闭按钮、UI Automation 文本提供程序 | Narrator、键盘焦点 |
| P2 语言与窗口 | 已开标签响应偏好变化，补充多语言反馈，保存窗口尺寸与侧栏布局 | 语言来回切换、跨屏恢复，外部错误可保留原文 |

自动回归覆盖 Rust 核心、DatabaseChecks、TerminalTests、VaultTests。Windows UI 烟测仍需在 Windows 上执行，未覆盖全部手动验收路径。

## 原审计记录

### P1　发布前优先处理

| 场景 | Windows 现状及影响 | 对照和验收 |
|---|---|---|
| 退出同步失败后取消 | W/MainWindow.xaml.cs:269 先调用所有工具标签的清理函数并移除标签，再由 W/SyncWorkspace.cs:26 等待同步。数据库清理会关闭连接，见 W/DatabaseTab.cs:260。选择不退出时无法恢复 SQL 草稿。若后面的便签保存失败，排在前面的标签也已关闭。 | M/PocketSSHApp.swift:550 等待退出决定。打开 SQL 草稿和便签，模拟断网退出再取消，须保留原标签、查询文本、连接和焦点。只在最终确认退出后释放资源。 |
| 更换加密密码 | W/WorkspaceUI.cs:59、W/Vault.cs:79 直接用新密码重包本机密钥，W/SyncWorkspace.cs 随后使用新密码访问仍由旧密码保护的云端。已有同步用户可能从此无法正常同步。 | M/Settings.swift:95、M/AutoSync.swift:185 将新密码提交与成功同步或明确重建关联。验收错误密码、断网和取消重建后仍可使用原密码解锁并同步。 |
| 便签长期打开 | W/Notes.cs:18、65、87 从打开到关闭一直标记忙碌。W/SyncWorkspace.cs:68、160 跳过自动同步并拒绝手动同步，切回 SSH 也不解除。关闭没有新改动的便签不会立即补跑被跳过的同步。 | M/AutoSync.swift:79、185 用发送快照合并。打开已保存便签后修改主机，切回 SSH，验证可同步，远端变更不能覆盖未提交编辑。 |
| 输入后立即关闭便签 | W/Notes.cs:75–87 只保存已收到的 WebView 消息，随后释放控件。最后一次输入还在消息队列时存在丢字风险，未实机复现。 | M/NoteEditor.swift:211、M/Workspace.swift:873 关闭前读取编辑器快照。中文上屏或粘贴后立即关闭、退出并重开，核对最后一段。取快照失败应保留标签。 |
| 终端复制 | W/TerminalView.cs:25、106 用旧坐标读取当前帧，新输出和滚动不清选区。选中日志后继续滚动，复制内容可能已换成其他行。 | M/TerminalView.swift:65 在文本或尺寸变化时清选区。持续输出、滚动、宽字符场景下只复制原选区或明确取消选择。 |
| 验证器与锁定 | W/Authenticator.cs:90–99 复制动态码后未延时清除。迁移二维码虽需二次解锁，但未限时或失焦隐藏。W/WorkspaceUI.cs:99 仅在主窗启用时自动锁定，模态窗口打开期间跳过。 | M/Authenticator.swift:118、M/PocketSSHApp.swift:467、523 对敏感内容有超时及失焦保护。二维码属于 Windows 额外暴露面。验证离开应用时遮蔽二维码、超时关闭、30 秒后只清除本应用写入且未被替换的动态码。 |

### P2　日常操作缺口

| 模块 | 缺少或行为不同 | 代码依据 |
|---|---|---|
| SSH 新建 | 新建只能保存后再连接。取消保存凭据仍会保存主机，下次连接要重输。缺少仅连接一次、复制连接并剔除凭据、复制主机地址。 | M/PocketSSHApp.swift:255、M/Workspace.swift:295，W/HostEditor.cs:29、W/MainWindow.xaml.cs:39 |
| 标签与侧栏 | 没有标签菜单中的重命名、关闭其他、关闭右侧、同主机新开快捷操作。缺少数字切换和隐藏侧栏。已有 Ctrl+Tab、项目选择器和手动重连。 | M/Workspace.swift:274、607、648、714，W/MainWindow.xaml.cs:195 |
| 项目组织 | 缺少分类视图、详情模式、组内新建、移动菜单、拖到分组、已连接主机标记。刷新重建树且默认展开，折叠与选择状态易丢。 | M/Workspace.swift:51、287、315、927，W/Groups.cs、W/MainWindow.xaml.cs:29 |
| 数据库连接 | Windows 连接成功后调用 Save(profile)，无法选择这次不保存配置。修改已存连接后试用另一地址也会改写原记录。 | M/PostgresWorkspace.swift:1158、1249，W/Database.cs:124 |
| SQL 与结果 | 缺少当前页 CSV 导出、SQL 高亮与行号、分层对象树及复制表名、单元格、行和带表头行的独立菜单。已有表格复制和详情。含美元符号、反斜杠等语句可能需手选。 | M/PostgresWorkspace.swift:440、729、793、878、1458，W/DatabaseTab.cs:15、78、130 |
| 便签与附件 | 缺少复制便签、复制全文、带图片目录的 Markdown 导出。删除最后一个引用后，Windows 本机附件和密钥没有对应回收路径，云端清理不能替代本机清理。 | M/Workspace.swift:974、M/Notes.swift:199、M/Attachments.swift:30，W/Notes.cs:50、W/SyncWorkspace.cs:228 |
| 本地保存性能 | Windows 便签停输约 450 ms 后在界面线程序列化、加密、写入整个工作区。macOS 复用未变正文。大量便签时可能卡顿，需基准测试。 | W/Notes.cs:74、W/Vault.cs:88，M/Notes.swift:104 |
| 验证器 | 已有图片识别和链接导入，缺少框选屏幕二维码、验证密码后短时查看和复制 Base32 密钥。 | M/AuthenticatorQR.swift:49、M/PocketSSHApp.swift:422，W/Authenticator.cs:26 |
| 设置 | 缺少可选自动解锁、界面字号、紧凑布局、终端字体和持久字号、多行粘贴确认开关。Windows 当前每个终端可缩放，多行粘贴始终确认。 | M/Settings.swift:91、132–143，W/WorkspaceUI.cs:104、W/TerminalView.cs:14、136 |
| 终端与输入法 | Windows 按 50 ms 顺序轮询会话并整屏重绘，未见 macOS 的逐行刷新、预编辑文字绘制及候选窗光标定位。不能据此判定中文不可用。 | M/PocketSSHApp.swift:100、M/TerminalView.swift:65、235、323，W/MainWindow.xaml.cs:15、140、W/TerminalView.cs:193 |
| 主题与可访问性 | 浅色主题光标取 #19252F，终端底色固定 #12151C，默认背景下对比度约 1.17∶1。标签关闭按钮以 × 命名，多个标签不易区分。自绘终端未见专用 UI Automation 文本提供程序。 | W/App.xaml:11、W/WorkspaceUI.cs:125、151、W/TerminalView.cs:217，M/TerminalView.swift:236。验收光标至少 3∶1，读屏能报告关闭目标、终端内容和焦点。 |
| 语言与窗口 | Windows 语言和主题设置后跳过已打开标签的刷新，部分按钮、错误、验证码及文件操作仍硬编码中文。未见主窗口尺寸持久化。 | W/WorkspaceUI.cs:126、W/Transfer.cs、W/Authenticator.cs、W/MainWindow.xaml:1，M/WindowBehavior.swift:30 |

## 验证边界

- 当前 Windows 烟测脚本检查 DLL 调用、创建资料库、设置和关于，未覆盖以上高风险路径。建议先增加取消退出、改密失败回退、便签关闭快照、同步恢复、选区和剪贴板用例。
- Windows 11 实机仍需验证中文输入、100%/150%/200% 混合 DPI、WebView2 标签切换、键盘与读屏、持续输出、SFTP 和 ZMODEM 取消。用隔离账户验证 S3/R2、OneDrive 回调和数据库隧道 TLS。OneDrive 的 localhost:51239 登记状态尚未核实。
- Windows 已有独立 SFTP 浏览和下载、迁移二维码等能力。审计未把平台专属功能、未迁移旧资料或不同快捷键本身计为缺陷。
