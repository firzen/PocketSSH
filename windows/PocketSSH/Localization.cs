using System.Runtime.InteropServices;
using System.Text.Json;

namespace PocketSSH;

// Call only for product strings. Connection names, file names, SQL values,
// terminal output and other user-controlled strings are never catalog keys.
internal static class Localization
{
    private static readonly Dictionary<string, string> English = LoadCatalog();
    private static readonly Dictionary<string, string> Traditional = new();
    public static bool UseEnglish { get; set; }
    public static bool UseTraditional { get; set; }

    internal static (bool English, bool Traditional) SystemLanguage(System.Globalization.CultureInfo culture)
    {
        if (culture.TwoLetterISOLanguageName != "zh") return (true, false);
        for (var candidate = culture; candidate.Name.Length > 0; candidate = candidate.Parent)
            if (candidate.Name is "zh-Hant" or "zh-TW" or "zh-HK" or "zh-MO") return (false, true);
        return (false, false);
    }

    private static Dictionary<string, string> LoadCatalog()
    {
        using var resource = typeof(Localization).Assembly.GetManifestResourceStream("en.json")!;
        var labels = JsonSerializer.Deserialize<Dictionary<string, string>>(resource)!;
        foreach (var line in WindowsLabels.Split('\n', StringSplitOptions.RemoveEmptyEntries))
        {
            var fields = line.TrimEnd('\r').Split('|', 2);
            labels.TryAdd(fields[0], fields[1]);
        }
        return labels;
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern int LCMapStringEx(string locale, uint flags, string source, int length,
        [Out] char[]? destination, int capacity, IntPtr version, IntPtr reserved, IntPtr sort);

    public static string Translate(string label, string? fallbackEnglish = null)
    {
        if (UseEnglish) return English.GetValueOrDefault(label, fallbackEnglish ?? label);
        if (!UseTraditional || label.Length == 0) return label;
        if (Traditional.TryGetValue(label, out var known)) return known;
        const uint traditionalChinese = 0x04000000;
        int Map(char[]? buffer) => LCMapStringEx("zh-CN", traditionalChinese, label, label.Length, buffer,
            buffer?.Length ?? 0, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero);
        int size = Map(null);
        if (size <= 0) return label;
        var chars = new char[size];
        int count = Map(chars);
        if (count <= 0) return label;
        return Traditional[label] = new string(chars, 0, count)
            .Replace("設置", "設定").Replace("保存", "儲存").Replace("文件夾", "資料夾").Replace("文件", "檔案")
            .Replace("密鑰", "金鑰").Replace("連接", "連線").Replace("數據庫", "資料庫").Replace("賬戶", "帳戶")
            .Replace("窗口", "視窗").Replace("默認", "預設");
    }

    private const string WindowsLabels = """
Ctrl+Shift+C 复制所选内容 · Ctrl+Shift+V 粘贴|Ctrl+Shift+C Copy selection · Ctrl+Shift+V Paste
切换侧栏|Toggle sidebar
复制主机地址|Copy host address
复制连接|Duplicate connection
显示详情|Show details
关闭当前标签|Close tab
新建同主机会话|New session on this host
重命名标签|Rename tab
关闭其他标签|Close other tabs
关闭右侧标签|Close tabs to the right
终端字号|Terminal font size
保存主机|Save host
副本|Copy
工作区|Workspace
设置|Settings
同步|Sync
锁定|Lock
新建项目|New project
打开所选项目|Open selection
打开工作区项目|Open a project
双击左侧项目，或选中后按 Enter 打开。|Double-click a project or select it and press Enter.
搜索项目|Search projects
搜索项目或分组（Ctrl+Shift+F）|Search projects or groups (Ctrl+Shift+F)
⌨  会话|Sessions
暂无项目，点击 + 添加|No projects. Select + to add one.
没有匹配的项目|No matching projects
新增主机|Add host
编辑主机|Edit host
SSH 连接资料|SSH connection details
地址|Address
密码（使用私钥时可留空）|Password (optional with a private key)
替换私钥…|Replace private key…
导入私钥…|Import private key…
已导入私钥|Private key imported
清除私钥，使用密码|Remove private key and use password
私钥口令|Private key passphrase
资料由解锁密码和当前 Windows 账户共同保护。|Your unlock password and Windows account protect this data.
请输入名称、地址、用户名和有效端口|Enter a name, address, username and valid port.
设置 · 关于|Settings · About
ⓘ  关于|About
在同一工作区管理 SSH、数据库、便签和验证器。|Manage SSH sessions, databases, notes and authenticators in one workspace.
发现新版本|New version
关于 PocketSSH|About PocketSSH
深色|Dark
浅色|Light
自动锁定（分钟，0 表示关闭）|Auto-lock (minutes, 0 to disable)
更改解锁密码|Change unlock password
当前密码|Current password
新密码|New password
解锁密码|Unlock password
请输入有效分钟数|Enter a valid number of minutes.
创建加密工作区|Create encrypted workspace
至少 6 个字符。请妥善保管，丢失密码无法恢复本机资料。|Use at least 6 characters. If you lose this password, your local data cannot be recovered.
创建|Create
当前密码错误|Incorrect current password
两次密码不一致|Passwords do not match
密码错误|Incorrect password
退出并断开会话？|Quit and disconnect sessions?
退出将断开所有 SSH 会话，继续？|Quit and disconnect all SSH sessions?
文件|Files
历史|History
终端历史|Terminal history
搜索终端历史记录|Search terminal history
上一个|Previous
下一个|Next
复制所选内容|Copy selection
关闭会话（Ctrl+Shift+W）|Close session (Ctrl+Shift+W)
服务器指纹|Host fingerprint
正在连接|Connecting
正在取消|Cancelling
正在保存|Saving
正在处理…|Working…
编辑|Edit
保存密码|Save password
数据库连接|Database connection
数据库类型|Database type
连接数据库|Connect to database
CA 证书（PEM，可选）|CA certificate (PEM, optional)
请填写名称、主机、数据库和用户名|Enter a name, host, database and username.
请输入有效端口|Enter a valid port.
请重新选择 SSH 主机|Select an SSH host again.
允许写入（仅本次会话）|Allow writes for this session
可写|Writable
搜索对象|Search objects
对象|Objects
刷新对象|Refresh objects
筛选列|Filter column
排序列|Sort column
默认排序|Default order
不限列|All columns
运行所选|Run selection
影响行数|Affected rows
结果已达到上限|Result limit reached
多组结果，仅显示首组|Showing only the first result set
从图片识别二维码|Scan QR code from image
粘贴 otpauth 链接|Paste otpauth URI
显示迁移二维码|Show transfer QR code
扫码导入其他验证器|Scan to import into another authenticator
密钥|Secret key
周期（秒）|Period (seconds)
验证码不可用|Code unavailable
未找到二维码|No QR code found
请输入名称|Enter a name.
请先关闭该项目标签|Close this project's tab first.
请先解除数据库连接对该主机的引用|Remove database references to this host first.
附件已损坏|Attachment is damaged
附件校验失败|Attachment verification failed
实时预览|Live preview
转到行|Go to line
前往|Go
查找下一处|Find next
区分大小写|Match case
全字匹配|Whole words
正则表达式|Regular expression
没有匹配的文本|No matching text
查找内容，按 Enter 查找下一处|Search text, then press Enter for the next match
打开或下载|Open or download
上级|Up
上传…|Upload…
正在下载…|Downloading…
正在读取目录…|Loading folder…
ZMODEM 下载目录|ZMODEM download folder
SFTP 文件|SFTP files
浏览、上传和下载 SFTP 文件|Browse, upload and download SFTP files
全部|All
禁用|Disabled
正在同步|Syncing
已取消|Cancelled
行|Row
运行|Run
连接成功|Connected
请输入未使用的分组名|Enter a unique group name
请先设置 S3|Configure S3 first
登录回调无效|Invalid sign-in callback
附件上传验证失败|Could not verify the uploaded attachment
附件密钥缺失|Missing attachment key
附件密钥无效|Invalid attachment key
云端资料已变化，请重新同步|Cloud data changed. Sync again.
本机资料已变化，请重新同步|Local data changed. Sync again.
请选择 16 MiB 以内的图片|Choose an image up to 16 MiB
图片格式无效|Invalid image format
图片超过 16 MiB|Image exceeds 16 MiB
便签超过 2 MiB，请缩短后保存|Shorten the note to 2 MiB or less before saving
单条便签超过 2 MiB，未保存|Note exceeds 2 MiB and was not saved
便签正文校验失败|Note content verification failed
打开网页？|Open web page?
""";
}
