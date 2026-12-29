# PocketSSH Windows 全界面审计与整改记录

2026-12-29 · 0.9.1 x64 · 源码复核通过，实机视觉验收待完成。W 指 windows/PocketSSH，M 指 macos/Sources/PocketSSH。Mac 当前 SwiftUI 源码为基准，仓库中的历史宣传图只辅助理解。用户两张截图属于整改前的 Windows 实机证据。

## Windows 系统字体、DPI 与 Markdown 图片复审 · 2026-12-29

本节取代下方旧版的字号和终端度量结论。已核查 Release EXE 的 PerMonitorV2 清单及包内编辑器与构建产物的一致性。专职审核提出的三处问题均已复验关闭。没有在 Windows 上进行视觉验收。

| 区域 | 本次实现 | 验证边界 |
| --- | --- | --- |
| 应用界面 | 优先使用 Segoe UI Variable Text、Segoe UI Variable，回退到系统消息字体、Segoe UI 和微软雅黑 UI。标准正文 14、辅助文字 12、标题 16 DIP。保留现有小、标准、大偏好。 | WPF 字族回退、中文字形及光学尺寸与资源管理器的实际差别仍需实机核对。 |
| 缩放 | 单独读取 Windows 辅助功能文字比例，显示器 DPI 交给 WPF。调整分组、项目和标签栏空间，设置导航允许换行。 | 3 档字号 × 6 档文字比例 × 5 档 DPI 的 90 组公式检查通过。尚未执行 Windows UIA 或跨屏拖动。 |
| 终端 | 设置、预览、历史与会话统一使用磅值换算。15 pt 对应 20 DIP，之前为 15 DIP。终端单元格按设备像素取整。 | 同一窗口可显示的行列会减少。实机需核对中英文混排、选择区域、输入法和光标位置。 |
| Markdown | Windows 标准正文 14 CSS px。静态资源和加密附件分开处理。仅允许读取当前便签引用或本次插入的附件，默认失败响应禁止缓存，网络图片保持按需加载。 | WKWebView 实图插入、粘贴、拖放、放大和导出测试通过。模拟 Windows 路径测试覆盖 URL、失败重试、源码保留和字号。WebView2 实机需复验本地图片、重开便签、同步附件断网后重试。 |

## 字体、分类和便签性能复核 · 2026-12-29

- 用户截图中，深色侧栏详情和新建项目弹窗的小字较桌面文字模糊。应用清单已声明 PerMonitorV2。W/App.xaml 与 App.xaml.cs 为普通窗口及各派生窗口统一使用 Display 排版、ClearType、布局取整和像素对齐，中文后备字体为 Microsoft YaHei UI。终端继续使用独立的字符网格度量。按色值计算，侧栏辅助文字在深色下的对比度由 5.17 提升至 7.12，浅色下由 4.97 提升至 6.21。需在 Windows 本机原始分辨率下，以 100%、125%、150% 与资源管理器并排核对，并检查跨屏移动后的文字和裁切。
- M/WorkspaceTree.swift 固定使用 SSH、数据库、便签、验证器顺序，隐藏空分类。W/Groups.cs 跟随该顺序，项目按修改时间降序、自然名称、ID 排列。中英文环境的隔离排序测试均通过。便签保存后更新排序，移动项目时更新时间，正文搜索命中时显示最多 72 个字素。
- 共享编辑器首次打开预览时跳过隐藏源码的全文高亮。长文复用未变更块的 Markdown，连续输入时源码高亮等待 120 毫秒，正文和撤销记录仍同步更新。用 400 组标题、加粗、中文、链接、列表，在 macOS WKWebView 各运行三次，计入布局。12 次插入的中位耗时，预览由 117 降至 40 毫秒，源码由 104 降至 76 毫秒。首次打开中位耗时由 141 降至 130 毫秒，首次切换源码由 17 增至 23 毫秒。上述数据不含 Windows WebView2 冷启动、跨进程传输和磁盘保存，实际 Windows 使用延迟仍待测。

## 工作区间距复核 · 2026-12-29

第三张浅色截图中，验证器选中背景提前结束，右侧留白过大，名称和详情过早省略。便签标题与编辑工具栏之间还有一条空带。对照 M/WorkspaceSidebar.swift、Workspace.swift 与 W/MainWindow.xaml、SidebarChrome.cs、Navigation.cs、Notes.cs 复核，以下数值为逻辑单位，不能直接和缩放后的截图像素比较。

| 区域 | Windows 调整与验收标准 |
| --- | --- |
| 侧栏 | 初始宽 280，可调 220–380，保留用户已保存的宽度。标题高 38，搜索框高 28。 |
| 分组与项目 | 列表水平留白 8、垂直 4。分组高 28，普通行高 28，详情行高 46。取消树控件额外缩进和标题固定宽度，项目左侧 32、右侧 8，图标宽 16、距文字 7。右侧优先保留数量、验证码或连接状态。 |
| 便签 | 标题栏高 46，左右各 18。无错误时收起提示行。字号变化同步更新已打开的标题。 |
| 状态栏 | 左右各 18，左侧显示类型和字数，右侧显示短时间与保存状态。切回终端恢复会话信息。 |
| 键盘 | 树内 Enter 切换分组或打开项目，按钮保留默认操作。Esc 先清除筛选，无筛选时返回当前终端。 |

专职审核已静态复验上述改动。scripts/test-windows-package.ps1 增加按窗口 DPI 折算的行高、分组间距和右缘检查，切换详情后重新定位控件并等待布局完成。Windows 实机尚未运行该脚本。实机复验需在 100%、125%、150% 缩放下分别检查窄栏、默认宽度和宽栏，尤其关注长名称、验证码完整性、选中背景、字号变化及便签工具栏上方空隙。普通详情按实际字体和可用宽度进行中间省略，保留完整的辅助功能名称。需检查拖动侧栏时首尾显示与放宽后的还原。

## 两张截图揭示的问题

1. 新建项目原先使用独立窗口标题和重复的正文标题，分组占一整行，六种类型用两列三行纯文字按钮表示。数字与标题混排，难以按图识别，键盘方向与 Mac 不一致。M/ProjectChooser.swift:44–155 使用宽 540 的选择器，边距 22，标题、目标组、关闭同排，3 × 2 网格，间隔 12，卡片高 118、圆角 12，右上角数字单独呈现。W/WorkspaceUI.cs、ProjectArtwork.cs、App.xaml 已按这些逻辑尺寸重写。数据库图标来自 Mac 同一资源。焦点和悬停使用强调色，方向键按三列移动，边缘停止。
2. 验证器原先把导入入口放到字段之后，密码操作与保存同等突出，八个字段全部垂直排列，窗口接近屏幕全高。M/Authenticator.swift:21–67 的重点是先导入再核对。W/Authenticator.cs 现从屏幕选区、图片和受保护链接导入开始，名称、分组、服务、账号各一行，密钥操作靠近字段，算法、位数、周期同行，底部固定取消和保存，错误在表单内反馈。
3. 共因在 W/App.xaml 与 MainWindow.xaml 的资源作用域。原先主窗口独有按钮模板，独立窗口只能获得内边距，ComboBox 使用系统默认外观。现由应用统一切换 WPF Fluent 深浅主题，按钮与输入框使用公共模板，弹窗支持键盘焦点、禁用和主次操作。独立窗口仍须实测下拉列表、菜单和滚动条的展开状态。

## 逐屏检查表

每行是源码已检查的范围和实机验收要求。保留系统文件选择、平台快捷键、窗口管理、输入法及凭据保护的原生行为。

| 界面 | Mac 对照 | Windows 实现及验收重点 |
|---|---|---|
| 首次建库、解锁、锁定、改密、再次验证 | UnlockView、Settings | WorkspaceAuthentication、WorkspaceUI。标题图标与说明、密码框、错误、取消和主操作。检查子窗锁定后遮蔽及焦点。 |
| 主窗口与空态 | Workspace、WorkspaceChrome | MainWindow.xaml。侧栏切换回顶部，工具栏 54/42、状态栏 34/24。检查最小窗口与空资料库。 |
| 工作区树、搜索、分组和分类 | WorkspaceSidebar、WorkspaceTree | SidebarChrome、Navigation、Groups。类型图标、在线状态、分组数量和悬停菜单、全部折叠与展开、上下键及清空搜索。验证码预览失焦遮盖。 |
| 多标签、重命名、同主机新开 | WorkspaceChrome、Workspace | MainWindow、Navigation。类型标志、强调底线、关闭按钮、SSH 拖动和批量关闭。长标题不应挤掉关闭入口。 |
| 新建类型、已有项目快速打开、分组编辑 | ProjectChooser、Workspace | WorkspaceUI、ProjectChooser、Groups。区分创建和打开，数字键、方向键、回车和 Esc，保持当前分组。 |
| SSH 新建、编辑、临时认证、信任确认 | PocketSSHApp | HostEditor、TerminalCredential、WorkspaceAuthentication。地址与端口同行，用户与组同行，认证方式分段，敏感值限时显示，确认指纹后再继续。 |
| 终端、历史与多行粘贴 | TerminalView、TerminalHistory | TerminalView、TerminalInput、TerminalHistory。明暗背景及默认文字映射，保留 ANSI 自定义色，检查输入法、选择、搜索、粘贴取消。 |
| 上传、SFTP、ZMODEM | Upload、Zmodem | Transfer。检查拖放落点、目录、同名处理、取消与跳过计数。独立 SFTP 浏览器是现有 Windows 扩展。 |
| 数据库连接、隧道换绑和 TLS | PostgresWorkspace、Workspace | Database、DatabaseActions。引擎、连接模式、凭据、高级区、测试和中止。检查禁用 TLS 后的警示和切换。 |
| 对象树、SQL、预览、结果、详情及导出 | PostgresWorkspace | DatabaseChrome、DatabaseTab、DatabaseEditor。对象移到左栏下部，检查分隔条、模式切换、各表预览状态、筛选、排序和结果复制。 |
| 便签新建、编辑、正文、导出与恢复 | NoteEditor、NoteActions | NoteLifecycle、Notes、NoteActions。检查标题、模式、工具菜单、编辑状态、故障恢复、未确认正文警示。便签状态栏隐藏会话计数。 |
| 验证器导入、编辑、详情、选区和迁移二维码 | Authenticator、AuthenticatorQR | Authenticator、AuthenticatorPrivacy。核对字段顺序、固定操作栏、动态码倒计时、密钥保护和二维码超时。 |
| 设置外观、终端 | Settings、AppPreferences | SettingsWindow、DisplayPreferences。统一左侧导航，主题预览、跟随系统语言、分段字号、紧凑布局、字体预览及恢复默认。 |
| 加密、S3/R2、OneDrive、冲突和退出 | Settings、AutoSync、QuitSyncProgress | SyncWindow、SyncWorkspace、SyncLifecycle。直达同步页、R2 预设、高级设置、改密确认、冲突和退出反馈。 |
| 关于和检查更新 | About | SettingsWindow。版本、更新状态、失败和发布页入口。 |

## 仍有差异和验收边界

- Windows 使用 Segoe 图标和 WPF 绘制的图形，系统字形与 SF Symbols 有轮廓差异。部分窗口大小为适配原生边框与工作区高度的近似值。新建以外的表单仍有原生标题栏。
- 首次自动解锁在 Windows 保持默认关闭，Mac 首次默认开启。Windows 保留繁中选项。数据库自动连接时仍有可取消的连接窗，退出同步使用主窗口进度区域。以上差异尚未获得一比一视觉验收。
- 专职审核两次退回后复核启动资源、弹窗按键、表单排版、紧凑模式、分组操作、设置、状态栏及烟测。修正了状态栏切回 SSH 未恢复和禁用保存按钮导致 UIA 超时的问题。
- 本轮完成 WPF Release 编译、DatabaseChecks、TerminalTests、VaultTests、Windows x64 交叉发布及压缩包校验。scripts/test-windows-package.ps1 增加项目网格、验证器顺序和保存可见性、数据库端口及设置导航检查，未执行 Windows UIA。
- 实机按同一组非敏感资料、语言、窗口逻辑尺寸和选中状态对照两端。Windows 分别检查 100%、125%、150%、200%，两种主题、正常与紧凑布局。每页保留默认、悬停、焦点、展开、错误和等待截图，检查控件裁切、焦点顺序及操作可达性。截图须遮盖动态码和所有凭据。尚无整改后 Windows 截图，不能判定视觉通过。
