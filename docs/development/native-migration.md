# Rust 与原生界面迁移

macOS 与 Android 均继续开发与打包。Android 已按用户要求恢复，以最新 macOS 工作区设计为参考。

## 实现

Rust 核心使用 russh 提供 SSH、vt100 解析屏幕、reqwest/rustls 提供 S3 HTTPS 传输。
SwiftUI 通过 C ABI、Kotlin 通过 JNI 交换内存中的 JSON 请求与响应，不将请求或凭据写日志。
SSH 异步任务与界面独立；输入、尺寸调整通过有界通道发送；断开会取消连接任务，不重放输入。

主机指纹在密码或私钥认证前核验。首次明确确认后保存；已知指纹变化拒绝连接。
支持密码、私钥及私钥口令；私钥算法与格式受 russh/ssh-key 支持范围约束，未实现用户 CA 证书管理。

终端支持颜色、光标、宽字符、备用屏幕、应用方向键模式、括号粘贴、常见终端查询响应、最多 5000 行滚动历史。
macOS 使用 NSTextInputClient 接收中文输入法；Android 使用 InputConnection 提交合成文本。
复制为当前屏幕全文，尚未实现文字选择与查找。没有以演示文字替代服务器输出。

macOS 主机、可选凭据、指纹及 S3 配置使用统一加密密码保存在本机密文文件中；Android 仍使用 AES-GCM 加密偏好数据，密钥位于 Keystore。
本机读取失败时禁止覆盖原数据；临时连接可取消保存后使用。凭据的保存是用户主动勾选，发生在连接尝试前，不表示认证成功。

## 加密同步

完整 HTTPS Endpoint 支持虚拟主机式与路径式，无法识别的地址可单独指定 Bucket，不能使用 CDN 下载地址。
S3 SigV4 签名固定长度请求，不发送 Expect 握手，不自动跟随重定向、不盲目自动重试写入。
普通 S3 使用 ListObjectsV2 continuation 分页；官方七牛 *.qiniucs.com 使用 ListObjects Marker 分页。

加密密码由用户自行输入两次，至少 6 个字符，不生成。macOS 本机资料与同步使用统一密码，可选择在本机保存以自动解锁；未保存时每次启动输入一次。Argon2id：19 MiB、2 次、并行度 1，派生 256 位密钥；
XChaCha20-Poly1305 加密并认证完整快照，每次随机 16 字节盐和 24 字节 nonce。
封装兼容先前 Dart 实现的 format/salt/box（nonce + ciphertext + tag）结构；业务快照 version=1。
不引入数据库或数据库字段。

只追加密文 SHA-256 命名版本，父版本关系同样加密。读取时校验摘要、格式及父版本完整性，合并所有末端与本地资料。
主机按名称、地址、用户名、端口、分组识别，每台主机只保留一条记录。全部已保存凭据均参与加密同步，没有修改时不新增快照。
上传并读回验证成功后才保存本机结果，未知上传结果可重试核对已有版本。
本机加密存储保存上次成功同步的基准，用于传播主机修改和删除。双方同时修改同一主机时，以本次发起同步的本地修改为准；本地未修改时采用云端结果。首次接入合并两端主机，同一主机采用本地记录。历史快照仅用于版本校验，不把旧凭据重新合并到当前资料。
单对象上限 8 MiB、版本上限 10000；历史清理、原地密码更换与定时自动同步尚未开放。

## 旧数据

不清空或改写旧钥匙串及 Flutter 安全存储。macOS 首次设置统一密码时可选择迁移旧资料，优先读取原生 hosts.v1，缺失时读取旧默认服务中的 workspace.v1，同时迁移指纹和 S3 配置。只有读取、校验和加密保存成功才进入工作空间；失败不覆盖原件。
旧 Android Flutter 加密存储格式尚未提供直接导入，保留其数据不动；可通过原客户端已上传的加密 S3 资料恢复。
此路径只能恢复已同步的数据，未同步的旧凭据应先在原客户端确认备份，不能把当前原生版当作旧安全存储的无损升级。

## 验证

`cargo test --lib` 包括：
- 临时生成密钥的本机 SSH 服务器：信任确认前未认证、密码、带口令私钥、中文输出、PTY、输入回显、尺寸调整、指纹变化拒绝及拒绝信任。
- 终端颜色、宽字符、备用屏幕、滚动、应用方向键、括号粘贴模式和光标查询响应。
- 本机 S3 协议服务：V2 与 Marker 分页、SigV4、固定长度上传、读回校验；只在测试模块允许明文 loopback，产品必须 HTTPS。
- 加密往返、错误密码、篡改拒绝、并发分支保留、凭据上传开关、相同内容重试、缺失父版本与上传后读取失败。

测试凭据均在运行时随机生成，不使用真实 SSH 或云端账号。Clippy 严格检查及两端构建通过。
七牛实站、Android 真机输入法/Keystore、macOS Keychain 权限交互及真实 vim/tmux 工作流仍需联调。
Android 真机和模拟器验证尚未完成。macOS 原生窗口启动、SSH 连接表单必填校验、同步加密密码必填与二次确认校验已通过 CUA 检查；未输入真实凭据或连接用户服务器。

macOS 打包显式静态链接 Rust 核心，检查产物不存在工作区 Rust dylib 依赖；签名完整性验证通过。图标从迁移归档原样恢复，打包脚本自动复制 ICNS 并设置 CFBundleIconFile。

## macOS 界面完善

采用 SecureCRT 风格的左右分栏：左侧分组和主机树支持展开、收起与搜索，右侧固定显示会话标签和终端；分栏宽度可调整。双击主机时使用已保存凭据直接连接，无凭据时打开连接表单，右键可编辑连接。只显示真实保存的主机与实际会话，不放入演示连接。
图标同时配置包内 ICNS、CFBundleIconFile/CFBundleIconName 与 NSApplication 运行时加载。
原生窗口检查已确认新工作空间、会话导航、连接表单校验和同步密码校验；关于窗口显示归档中的旧蓝色图标。
上述 macOS 界面完善阶段仅构建 macOS；Android 后续已恢复开发。

## 记住密码与重建云端同步

macOS 同步设置使用已解锁的统一密码，可切换本机自动解锁。测试连接只保存 S3 配置，不更换统一密码。
忘记旧密码或远端格式不兼容时，用户可确认“用本机资料重建云端同步”。重建无需解密旧资料，先在随机新空间上传本机快照并读回验证，然后写入只包含版本号与随机空间标识的 current.json 入口。
旧 versions/ 或旧空间密文保留为归档；不删除、不合并仅存在于旧云端的资料。新入口发布前失败时旧入口保持不变；若发布响应丢失，可重新读取入口核对。
普通同步先读取当前入口，完成后再次核对入口未变化，避免重建期间把旧空间结果写回本机。没有入口的旧资料继续使用原 versions/ 格式。
其他设备需要更新客户端并使用新密码；旧客户端不识别 current.json，会继续写旧空间。重建时应暂停其他设备同步；同时重建以最后成功发布的入口为准。
权限需要允许配置前缀内 current.json 及 spaces/ 的 GetObject/PutObject 和 ListBucket，不需要 DeleteObject。
新增本机协议测试验证：先完成新空间密文上传与读回验证，随后才发布入口，重新读取能选中新空间。

## 同步不兼容提示与打包重启

点击“立即同步”读取到密码不匹配、加密格式/资料版本不兼容或远端版本链损坏时，弹窗提供“用本机资料重建”和“取消”。取消不重建，网络或权限错误不会触发重建引导。
macOS 打包签名及完整性检查成功后，按 bundle ID 退出所有旧 PocketSSH 实例；正常退出最多等待 45 秒，仍未退出则停止重启，保留退出同步或确认弹窗，然后打开本次打包的绝对路径。退出会断开 SSH 会话。构建失败不执行重启；无法退出旧实例时停止，避免并存新旧实例。

## 统一加密密码与本机自动解锁

macOS 不再使用钥匙串进行日常读写。首次启动设置或输入现有同步密码，可选择迁移旧钥匙串资料；已有密文文件时，先解锁再加载工作空间，密码错误或资料损坏时禁止覆盖。
本机加密复用 Rust Argon2id 与 XChaCha20-Poly1305，随机盐与 nonce；云端格式保持不变。
密文文件位于 `~/Library/Application Support/PocketSSH/vault/workspace.enc`，目录权限为 0700，文件权限为 0600，通过受限临时文件原子替换。
勾选「在本机保存密码，自动解锁」后，统一密码写入同目录独立的 `auto-unlock.secret` 文件，权限为 0600；这是用户选择的便利模式，能够以当前用户身份读取这两个文件的程序可以解密资料。该文件不进入源码、普通配置或日志，也不会上传。
取消保存立即删除自动解锁文件，当前进程仍保持解锁，下次启动需输入密码。遗留钥匙串原件保留，迁移成功后不再读取。
同步表单默认填入已解锁的统一密码。成功同步或确认重建云端后，本机资料一起使用本次密码重新加密；失败不更换本机密码。不同同步目标也默认使用同一个密码。
`scripts/test-local-vault.sh` 使用 Swift 独立测试程序和本机临时目录，覆盖：自动解锁与重启、取消保存后手动解锁、目录和文件权限、错误密码、密文损坏、改密、已有文件保护及旧实例覆盖拦截；不读取实际钥匙串资料。

## 会话默认焦点

新连接、切换会话、连接表单或同步窗口关闭后，将键盘焦点交给当前终端。SSH 连接成功后再次请求焦点，指纹确认期间不抢占弹窗。
原生终端仅响应明确的焦点请求；普通屏幕刷新不会抢走主机搜索框等输入位置。窗口未激活或有表单时延后处理，窗口激活或表单关闭后完成请求。
`scripts/test-terminal-focus.sh` 使用不显示的 AppKit 测试窗口检查新终端焦点、普通刷新不抢焦点、会话激活、表单关闭及非活动窗口的延后聚焦。不连接实际服务器。

## 关闭会话与恢复窗口

⌘W 优先关闭当前会话；已退出、断开或连接失败且后台任务已结束的会话直接关闭标签，仍在连接或已连接的会话保留确认。关闭前核对核心的结束状态，不根据界面错误文字猜测。关闭最后一个会话后保留窗口，再按 ⌘W 关闭空窗口。表单或模态提示打开时不拦截其快捷键。
主界面使用单一命名窗口，关闭最后一个窗口后应用保持运行；点击 Dock 图标可重新打开主窗口，同一进程内保持已解锁状态。
`scripts/test-window-behavior.sh` 检查当前会话、最后一个会话、空窗口、取消关闭、快捷键范围、表单及 Dock 重开请求。

## SSH 交互性能

macOS 通过 Rust 变化序号和条件变量等待数据或状态变化，取消固定 80 毫秒屏幕轮询。通知带序号，等待前已发生的变化也不会遗漏；等待上限为 250 毫秒用于结束已取消的观察任务，超时且无变化时不生成终端快照。
快照读取和 JSON 转换在后台任务执行，界面主线程只更新模型与原生视图；连续输出按约 16 毫秒间隔合并，实际帧率取决于负载。完整 JSON 快照格式继续保留，没有实现跨接口的增量帧协议。
Rust 在锁内采集屏幕内容后释放会话锁，再构建单元格 JSON；读取快照不再长时间持有全局会话表锁。TCP 启用 NODELAY，输入只有在恢复历史滚动位置时才产生屏幕变化通知，字符回显仍来自服务器。
终端缓存字宽、粗体字体、颜色和文字属性，只使内容变化的行与新旧光标行失效；相同版本或仅状态变化时不重复绘制。没有输入法组合文本时，输入本身不强制整屏重绘。
回归测试覆盖通知等待及真实本机 SSH 的指纹确认、认证、输入回显和尺寸变化，以及不变快照、变化行、光标、输入与焦点。未对实际远程线路或 SecureCRT 做端到端延迟对比。

## 首次连接的临时故障

认证前的连接或握手遇到短暂断流、重置或超时时，最多等待 250 毫秒后自动重试一次。已验证的主机指纹会固定用于重试，仍要求密钥匹配；拒绝信任、指纹变化、协议或算法错误不自动重试，认证失败也不重试。
指纹拒绝、确认超时、算法不兼容、网络读写错误和协议错误分别提示，不再合并为同一条握手失败信息。只显示本机定义的错误分类，不输出服务器原始报错内容或凭据。
本机 SSH 测试增加首次连接主动断开、第二次转发至 SSH 服务的场景，验证能恢复且只认证一次。
打包时若 Rust 静态库比 Swift 可执行文件更新，删除生成目录中的旧可执行文件并重新链接，确保新包包含最新核心。


## Android 工作区重新设计

沿用 macOS 的深色背景、侧栏和面板层次、薄荷绿强调色。主机按分组显示，可折叠、按名称排序，并支持名称、地址、用户名和分组搜索。点击主机使用已有凭据连接；缺少凭据时打开连接表单，长按主机可编辑。

手机通过底部「主机」「会话」切换；宽度至少 720 dp 时并列显示主机侧栏与终端。每个会话保留独立标签、连接状态和关闭操作，关闭前确认断开；横竖屏切换保留现有会话。连接表单支持系统文件选择器导入不超过 1 MiB 的 UTF-8 私钥。同步密码最低长度与共享核心一致，为 6 个 Unicode 字符。

保留 Android Keystore 存储，不新增数据库字段；不将 macOS 统一密码解锁、自动解锁和云端重建界面标记为 Android 已实现。后台常驻与系统终止后的会话恢复仍不提供。当前尚未连接真机验证输入法、文件选择器和 Keystore。

本轮验证：共享核心 15 项测试通过；ARM64 Rust release 编译、Android `assembleDebug` 和 `lintDebug` 通过。APK 的 v2 签名、16 KB ZIP 对齐和原生库 LOAD 段 16 KB 对齐检查通过。安装包为 `build/PocketSSH-android-arm64-debug.apk`，使用调试签名，最低 Android 8（API 26）。没有连接 Android 设备，未做真机运行验证。

## 启动与退出自动同步

macOS 与 Android 在一次完整手动同步成功、本机保存成功后启用后续自动同步；测试连接和失败尝试不启用。上次验证成功的同步目标另存于加密资料，测试其他地址不会改变自动同步目标。
macOS 解锁后每进程启动同步一次；关闭窗口后仍可继续完成同步，点击 Dock 恢复窗口不会重复启动同步。正常退出（⌘Q）等待当前同步结束后再同步一次；失败可取消退出或保留本机资料仍然退出。不自动重建云端，也不弹出无人确认的改密操作。
未在本机保存统一密码时，输入密码解锁后才执行启动同步；退出时使用当前已解锁密码。自动同步期间主机保存暂停，避免远端合并结果覆盖并发本机编辑。
Android 启动后及通过返回键正常退出时同步；成功手动同步后将同步密码和已验证目标一起保存到 Android Keystore 保护的密文存储。退出同步失败可取消退出。系统强制停止、划掉任务或直接终止进程不保证执行退出回调，不承诺此类情况下同步完成。
自动同步标记及配置属于既有加密键值资料，没有新增数据库字段。`scripts/test-auto-sync.sh` 使用临时目录、随机密码和模拟传输验证启用条件、单次启动、目标隔离及失败保护，不访问真实云端。

## Cloudflare R2 同步

macOS 与 Android 同步设置提供「使用 Cloudflare R2」，填写 Region 为 `auto`，其余沿用 S3 加密同步。

- Endpoint：`https://<账户ID>.r2.cloudflarestorage.com/<桶名>`；也可填写不含桶名的 API 地址，在高级设置指定 Bucket。
- 区域限定桶使用控制台提供的对应 API 地址，例如欧盟桶的 `<账户ID>.eu.r2.cloudflarestorage.com`。
- 创建私有 Standard 桶，访问密钥选择仅限该桶的 Object Read & Write；不使用公开下载域名。
- R2 地址的空 Region 自动使用 `auto`，`us-east-1` 归一为 `auto`，其他区域值提示修正。
- 传输与加密格式不变，不新增存储字段。测试连接仅验证列举权限；完整同步才验证上传和读回。
- 官方参考：https://developers.cloudflare.com/r2/api/tokens/ 、https://developers.cloudflare.com/r2/api/s3/api/ 。
- 尚未使用真实 R2 账户验证，不把本地协议测试视为云端实测。

## OneDrive 加密同步

- macOS「设置 → 同步」选择 OneDrive；Android「同步存储 → OneDrive」。使用已登记的个人账户应用 Client ID，登录走系统浏览器授权码 + PKCE（S256），校验回调地址及随机 state，不使用 Client Secret。
- macOS 使用 ASWebAuthenticationSession 接收 `msauth.com.example.pocketssh://auth`；Android 接收 `msauth://com.example.pocketssh/lQcMcavC8A36Rnh6zy2uEPcWmCA%3D`，对应当前调试证书。正式签名或包名变更时需登记对应回调并更新客户端，不需每次打包登记。
- Android 登录待处理状态保存在 Keystore 保护的密文中，有效期 10 分钟，回调交换前即清除；重复或过期回调被拒绝。macOS 待处理状态仅保留在当前登录会话内。
- 授权范围为 `Files.ReadWrite.AppFolder offline_access`，通过 Graph 的 `special/approot` 读取应用目录身份。令牌只保存在已有加密存储中，不进入同步快照、普通配置或日志。
- 同步复用现有加密完整快照、合并、摘要、读回校验与明确确认后的云端重建。OneDrive 将逻辑对象映射为应用目录中的 `v1-<快照摘要>.enc`、`v1-<空间标识>-<快照摘要>.enc` 与 `current.json`，避开跨平台目录及大小写差异。
- 分页只接受 Graph 同源地址；下载跳转使用无 Authorization 的独立请求，限制 HTTPS 与单对象 8 MiB。当前空间最多 10000 个版本，应用目录扫描最多 20000 个对象／100 页；不自动删除历史文件。
- 成功手动同步后才选定自动同步存储；S3 与 OneDrive 各自保留基准。账号切换后必须手动同步验证，自动同步不会使用旧账号基准。断开保留本机与云端资料，并停用该 OneDrive 目标的自动同步。
- 本地验证包含 PKCE/state、对象映射、Graph 分页、上传、下载不携带令牌、云端入口，以及 macOS 自动同步令牌续期、目标隔离、错误保留资料和断开行为。真实 Microsoft 账户授权、云端读写与 Android 真机登录尚未完成验证。
- 官方协议参考：https://learn.microsoft.com/en-us/entra/identity-platform/v2-oauth2-auth-code-flow 、https://learn.microsoft.com/en-us/graph/onedrive-sharepoint-appfolder 。

OneDrive 登录回调校验兼容浏览器为 macOS 自定义协议补根路径 `/`、以及微软返回地址末尾的空 `#`；仍拒绝非空 fragment、不同 scheme/host、用户信息、端口与其他路径。PKCE 和 state 校验保持不变。客户端分阶段显示等待登录、验证授权与连接应用目录，避免登录处理中没有状态反馈。相关回归测试已通过，真实账户重试结果仍待确认。

## 同步耗时优化

S3 / R2 与 OneDrive 每批最多 4 路并发读取历史快照，批次按原列举顺序合并；并发失败仍停止同步。HTTPS 连接池跨同步复用，认证信息仍逐请求设置。

历史快照每次仍从远端读取并验证内容摘要；已认证解密结果在当前进程内按内容与密码隔离缓存，最多 256 项／32 MiB，不写磁盘。缓存查找使用进程随机密钥保护的 HMAC，密码改变不命中，淘汰时清零明文缓冲。密码派生参数、完整版本链校验、上传后读回校验保持不变。

退出同步成功后直接退出，移除两端原有的额外 1 秒等待。本地验证覆盖并发顺序、错误传播、缓存命中后错误密码与损坏密文仍被拒绝；真实网络总耗时尚未做前后对比。

Android 终端默认内置 Noto Sans Mono CJK SC 的 Regular、Bold 原始字体，中英文使用同一家族。正常与粗体均按普通字重的固定网格定位；中文占两格，英文字母占一格。旧「系统等宽」「衬线等宽」配置迁移为此默认，可在设置中手动切回「系统等宽」。字体来源和 OFL 许可随 APK 放在 `assets/fonts/`。

## 当前同步方式：单份云端资料

按最新要求，正常同步已改为一份 `workspace.enc` 加密文件，不再维护快照版本链、末端索引或历史保留数量。前文关于追加历史与云端空间重建的内容仅说明旧实现。

- 本机当前资料、上次成功同步基准和云端资料进行三方合并；本机未修改的记录跟随云端，本机修改或删除优先。首次接入合并两端，同一主机采用本机记录。
- 无差异不上传。S3/R2 使用原始 ETag 的 If-Match 条件覆盖，首次创建使用 If-None-Match: *；OneDrive 同样发送条件头，首次创建另指定 conflictBehavior=fail。条件冲突最多重新读取、合并并重试 3 次；不退化为无条件覆盖。
- OneDrive 从应用目录读取 workspace.enc 元数据及预授权下载地址，下载请求不带 Graph 令牌，并再次核对 ETag，避免读取期间发生改动。S3 不返回 ETag 时停止同步。
- 上传成功仍读回验证密文摘要。失败或持续冲突不更新本机资料与成功基准。
- 没有 workspace.enc 时，读取旧 current.json 所指空间的历史并合并末端，再写入单文件；旧文件保留，不删除、不追加。迁移后不再读取旧入口和旧历史。所有设备应升级，新旧客户端不会自动互通新旧存储。
- 明确确认「用本机资料重建」后，以本机资料条件覆盖当前 workspace.enc；不再创建新的历史空间。原有云端单文件将被替换，界面已据此更新说明。
- 本地验证包含旧资料迁移、无差异只读、修改与删除、错误密码、并发重试、冲突耗尽保留云端，以及两种传输的条件头。真实云端条件写入兼容性与网络耗时仍需实测；不声称所有 S3 兼容服务都已验证。

协议参考：https://docs.aws.amazon.com/AmazonS3/latest/userguide/conditional-writes.html 、https://developers.cloudflare.com/r2/api/s3/api/ 、https://learn.microsoft.com/en-us/graph/api/resources/driveitem 。

## Authenticator implementation

- Shared operations: `authenticator_import`, `authenticator_validate`, `authenticator_code`. TOTP uses RFC 6238 HMAC and dynamic truncation through RustCrypto `hmac`, `sha1` and `sha2`; Base32 uses `data-encoding`.
- Workspace type: `authenticator`, version 1. Common ID, name and group stay on the item. `issuer`, `account`, `secret`, `algorithm`, `digits`, `period` stay in the existing JSON `data`. Native collections use encrypted `authenticators.v1` entries. No SQL schema changes.
- The index declares the authenticator type only when present, preserving existing type declarations for workspaces without authenticators. Older readers reject new type declarations before changing cloud data. V4 index encryption and existing merge/deletion receipts are reused.
- macOS QR decoding uses Vision. Android bundles ZXing Android Embedded 4.3.0 (Apache-2.0) for in-app camera capture and ZXing image decoding, with no external scanner or network decoder. The camera feature is optional for devices without a camera.
- Checks: `cargo test --locked -p pocketssh-core --lib`, `scripts/test-authenticator.sh`, `scripts/test-auto-sync.sh`, and Android `:app:testDebugUnitTest`. QR tests create random, test-only material in memory. Device camera, OS permission prompts and real provider synchronization require device verification.
