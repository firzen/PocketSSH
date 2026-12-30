$ErrorActionPreference = 'Stop'
$package = Join-Path (Split-Path $PSScriptRoot -Parent) 'build/windows/portable/PocketSSH'
$app = Join-Path $package 'App'
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class PocketNativeSmoke {
    [DllImport("user32.dll")] public static extern uint GetDpiForWindow(IntPtr window);
    [DllImport("kernel32", CharSet=CharSet.Unicode, SetLastError=true)] public static extern bool SetDllDirectory(string path);
    [DllImport("pocketssh_core", CallingConvention=CallingConvention.Cdecl)] public static extern IntPtr pocketssh_call([MarshalAs(UnmanagedType.LPUTF8Str)] string request);
    [DllImport("pocketssh_core", CallingConvention=CallingConvention.Cdecl)] public static extern void pocketssh_free(IntPtr pointer);
}
'@
if (-not [PocketNativeSmoke]::SetDllDirectory($app)) { throw 'Cannot configure the native DLL path' }
$pointer = [PocketNativeSmoke]::pocketssh_call('{"op":"wait_changes","after":0,"timeout_ms":1}')
if ($pointer -eq [IntPtr]::Zero) { throw 'Rust core returned a null pointer' }
try {
    $response = [Runtime.InteropServices.Marshal]::PtrToStringUTF8($pointer) | ConvertFrom-Json
    if (-not $response.ok) { throw 'Rust C ABI smoke check failed' }
} finally { [PocketNativeSmoke]::pocketssh_free($pointer) }
Write-Output 'PASS: packaged Rust DLL loads and responds through C ABI'

foreach ($file in @('.pocketssh-portable','PocketSSH.exe','Editor/editor.js','Editor/editor.css','Editor/index.html','WebView2Loader.dll','zxing.dll','ICSharpCode.AvalonEdit.dll')) {
    if (-not (Test-Path (Join-Path $app $file))) { throw "Missing $file" }
}
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
function Wait-Element([string]$name, $kind = $null, [switch]$AllowDisabled, [double]$ExpectedHeightPx = 0, [double]$TolerancePx = 0) {
    $deadline = (Get-Date).AddSeconds(25)
    $filter = [System.Windows.Automation.AndCondition]::new(
        [System.Windows.Automation.PropertyCondition]::new([System.Windows.Automation.AutomationElement]::ProcessIdProperty,$process.Id),
        [System.Windows.Automation.PropertyCondition]::new([System.Windows.Automation.AutomationElement]::NameProperty,$name))
    if ($null -ne $kind) {
        $filter = [System.Windows.Automation.AndCondition]::new($filter,
            [System.Windows.Automation.PropertyCondition]::new([System.Windows.Automation.AutomationElement]::ControlTypeProperty,$kind))
    }
    do {
        if ($process.HasExited) { throw 'Application exited unexpectedly' }
        try {
            $element = [System.Windows.Automation.AutomationElement]::RootElement.FindFirst([System.Windows.Automation.TreeScope]::Descendants,$filter)
            if ($null -ne $element -and ($AllowDisabled -or $element.Current.IsEnabled)) {
                if ($ExpectedHeightPx -eq 0 -or [Math]::Abs($element.Current.BoundingRectangle.Height - $ExpectedHeightPx) -le $TolerancePx) {
                    return $element
                }
            }
        } catch [System.Windows.Automation.ElementNotAvailableException] {
            # Tree rows can be replaced while layout changes.
        }
        Start-Sleep -Milliseconds 200
    } while ((Get-Date) -lt $deadline)
    if ($ExpectedHeightPx -gt 0) { throw "Control '$name' did not reach height $ExpectedHeightPx px" }
    throw "Missing control: $name"
}
function Invoke-Control([string]$name) {
    (Wait-Element $name ([System.Windows.Automation.ControlType]::Button)).GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
}
# Separate data directory, never enter a password into an existing workspace.
$runId = [Guid]::NewGuid().ToString('N')
$testPath = Join-Path $package "Smoke-$runId"
if (Test-Path -LiteralPath $testPath) { throw 'Smoke directory must not already exist' }
$env:POCKETSSH_SMOKE_ID = $runId
$launcher = $null
$process = $null
try {
    try { $launcher = Start-Process (Join-Path $package 'PocketSSH.exe') -PassThru }
    finally { Remove-Item Env:POCKETSSH_SMOKE_ID }
    $deadline = (Get-Date).AddSeconds(25)
    do {
        $child = Get-CimInstance Win32_Process -Filter "ParentProcessId = $($launcher.Id)" |
            Where-Object { $_.ExecutablePath -eq (Join-Path $app 'PocketSSH.exe') } | Select-Object -First 1
        if ($child) { $process = Get-Process -Id $child.ProcessId -ErrorAction SilentlyContinue }
        if ($process) { break }
        if ($launcher.HasExited) { throw 'Launcher exited before starting the application' }
        Start-Sleep -Milliseconds 200
    } while ((Get-Date) -lt $deadline)
    if (-not $process) { throw 'Launcher did not start App/PocketSSH.exe' }
    $null = Wait-Element '创建加密工作区'
    $secret = [Guid]::NewGuid().ToString('N')
    $passwords = (Wait-Element '创建').Current.ProcessId
    $filter = [System.Windows.Automation.AndCondition]::new(
        [System.Windows.Automation.PropertyCondition]::new([System.Windows.Automation.AutomationElement]::ProcessIdProperty,$passwords),
        [System.Windows.Automation.PropertyCondition]::new([System.Windows.Automation.AutomationElement]::IsPasswordProperty,$true))
    $boxes = [System.Windows.Automation.AutomationElement]::RootElement.FindAll([System.Windows.Automation.TreeScope]::Descendants,$filter)
    if ($boxes.Count -ne 2) { throw 'Expected two password inputs' }
    foreach ($box in $boxes) { $box.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).SetValue($secret) }
    Invoke-Control '创建'
    Invoke-Control '新建项目'
    $cards = foreach ($label in @('SSH 连接','MySQL','PostgreSQL','Markdown 便签','验证器','新建分组')) {
        (Wait-Element $label ([System.Windows.Automation.ControlType]::Button)).Current.BoundingRectangle
    }
    for ($i = 0; $i -lt 3; $i++) {
        if ($cards[$i].Width -le 0 -or [Math]::Abs($cards[$i].Top - $cards[0].Top) -gt 2 -or
            [Math]::Abs($cards[$i].Left - $cards[$i+3].Left) -gt 2 -or $cards[$i].Bottom -ge $cards[$i+3].Top) {
            throw 'Expected three columns and two rows of project cards'
        }
    }
    Invoke-Control '验证器'
    $scan = Wait-Element '识别屏幕选区' ([System.Windows.Automation.ControlType]::Button)
    $nameBox = Wait-Element '名称' ([System.Windows.Automation.ControlType]::Edit)
    $save = Wait-Element '保存' ([System.Windows.Automation.ControlType]::Button) -AllowDisabled
    if ($scan.Current.BoundingRectangle.Top -ge $nameBox.Current.BoundingRectangle.Top -or $save.Current.IsOffscreen) {
        throw 'Authenticator import must precede fields and Save must be visible'
    }
    Invoke-Control '取消'
    foreach ($engine in @(@{Name='MySQL'; Port='3306'}, @{Name='PostgreSQL'; Port='5432'})) {
        Invoke-Control '新建项目'
        Invoke-Control $engine.Name
        $port = Wait-Element '端口' ([System.Windows.Automation.ControlType]::Edit)
        if ($port.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).Current.Value -ne $engine.Port) {
            throw 'Unexpected database port in new project'
        }
        Invoke-Control '取消'
    }
    # Compare logical dimensions, not device pixels, in the isolated smoke vault.
    Invoke-Control '新建项目'
    Invoke-Control 'Markdown 便签'
    $title = Wait-Element '名称' ([System.Windows.Automation.ControlType]::Edit)
    $title.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).SetValue('Layout sample')
    Invoke-Control '保存'
    $row = Wait-Element '便签 Layout sample' ([System.Windows.Automation.ControlType]::TreeItem)
    $folder = Wait-Element '未分组' ([System.Windows.Automation.ControlType]::TreeItem)
    $process.Refresh()
    $scale = [PocketNativeSmoke]::GetDpiForWindow($process.MainWindowHandle) / 96.0
    if ($scale -le 0) { throw 'Cannot determine workspace DPI' }
    $textPercent = Get-ItemPropertyValue -Path 'HKCU:\Software\Microsoft\Accessibility' -Name TextScaleFactor -ErrorAction SilentlyContinue
    $textScale = [Math]::Min(225.0, [Math]::Max(100.0, [double]$textPercent)) / 100.0
    $rowDip = [Math]::Max(28.0, [Math]::Ceiling(14 * $textScale * 1.6 + 4))
    $detailDip = [Math]::Max(46.0, [Math]::Ceiling(26 * $textScale * 1.5 + 6))
    $itemBounds = $row.Current.BoundingRectangle
    $folderBounds = $folder.Current.BoundingRectangle
    if ([Math]::Abs($itemBounds.Height / $scale - $rowDip) -gt 1.5 -or
        [Math]::Abs(($itemBounds.Top - $folderBounds.Top) / $scale - $rowDip) -gt 1.5 -or
        [Math]::Abs(($itemBounds.Right - $folderBounds.Right) / $scale) -gt 1.5) {
        throw 'Sidebar row height, folder spacing or trailing alignment changed'
    }
    Invoke-Control '设置'
    $details = Wait-Element '工作区显示详情' ([System.Windows.Automation.ControlType]::CheckBox)
    $details.GetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern).Toggle()
    $null = Wait-Element '便签 Layout sample' ([System.Windows.Automation.ControlType]::TreeItem) -AllowDisabled -ExpectedHeightPx ($detailDip * $scale) -TolerancePx (1.5 * $scale)
    Invoke-Control '终端'
    $null = Wait-Element '等宽字体'
    Invoke-Control '同步设置'
    $null = Wait-Element '使用 Cloudflare R2'
    Invoke-Control '关于 PocketSSH'
    foreach ($name in @('版本 0.9.2 · 预览版 1','检查更新','查看发布页面')) { $null = Wait-Element $name }
    if (-not (Test-Path (Join-Path $testPath 'workspace.enc'))) { throw 'Vault creation failed' }
    Write-Output 'PASS: WPF startup, encrypted vault creation, project grid, authenticator, database presets, settings and About'
} finally {
    if ($process -and -not $process.HasExited) {
        Stop-Process -Id $process.Id -Force
        $null = $process.WaitForExit(5000)
    }
    if ($launcher -and -not $launcher.HasExited) { Stop-Process -Id $launcher.Id -Force }
    if (Test-Path $testPath) { Remove-Item -Recurse -Force -LiteralPath $testPath }
}
