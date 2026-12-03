$ErrorActionPreference = 'Stop'
$package = Join-Path (Split-Path $PSScriptRoot -Parent) 'build/windows/PocketSSH'
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class PocketNativeSmoke {
    [DllImport("kernel32", CharSet=CharSet.Unicode, SetLastError=true)] public static extern bool SetDllDirectory(string path);
    [DllImport("pocketssh_core", CallingConvention=CallingConvention.Cdecl)] public static extern IntPtr pocketssh_call([MarshalAs(UnmanagedType.LPUTF8Str)] string request);
    [DllImport("pocketssh_core", CallingConvention=CallingConvention.Cdecl)] public static extern void pocketssh_free(IntPtr pointer);
}
'@
if (-not [PocketNativeSmoke]::SetDllDirectory($package)) { throw 'Cannot configure the native DLL path' }
$pointer = [PocketNativeSmoke]::pocketssh_call('{"op":"wait_changes","after":0,"timeout_ms":1}')
if ($pointer -eq [IntPtr]::Zero) { throw 'Rust core returned a null pointer' }
try {
    $response = [Runtime.InteropServices.Marshal]::PtrToStringUTF8($pointer) | ConvertFrom-Json
    if (-not $response.ok) { throw 'Rust C ABI smoke check failed' }
} finally { [PocketNativeSmoke]::pocketssh_free($pointer) }
Write-Output 'PASS: packaged Rust DLL loads and responds through C ABI'
$process = Start-Process (Join-Path $package 'PocketSSH.exe') -PassThru
try {
    if (-not $process.WaitForInputIdle(20000)) { throw 'WPF startup did not reach an idle message loop' }
    $deadline = (Get-Date).AddSeconds(20)
    do {
        $process.Refresh()
        if ($process.HasExited) { throw "WPF exited during startup: $($process.ExitCode)" }
        if ($process.MainWindowHandle -ne 0) { break }
        Start-Sleep -Milliseconds 250
    } while ((Get-Date) -lt $deadline)
    if ($process.MainWindowHandle -eq 0 -or $process.MainWindowTitle -ne 'PocketSSH') { throw 'PocketSSH main window did not appear' }
    Write-Output 'PASS: packaged WPF app starts and exposes its PocketSSH main window on Windows'
    Add-Type -AssemblyName UIAutomationClient
    Add-Type -AssemblyName UIAutomationTypes
    $root = [System.Windows.Automation.AutomationElement]::FromHandle($process.MainWindowHandle)
    $settings = $root.FindFirst([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.PropertyCondition]::new([System.Windows.Automation.AutomationElement]::NameProperty, '⚙  设置'))
    if ($null -eq $settings) { throw 'Settings button is missing' }
    $settings.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    $deadline = (Get-Date).AddSeconds(15)
    do {
        $about = [System.Windows.Automation.AutomationElement]::RootElement.FindFirst([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.AndCondition]::new(
            [System.Windows.Automation.PropertyCondition]::new([System.Windows.Automation.AutomationElement]::ProcessIdProperty, $process.Id),
            [System.Windows.Automation.PropertyCondition]::new([System.Windows.Automation.AutomationElement]::NameProperty, '设置 · 关于')))
        if ($null -ne $about) { break }
        Start-Sleep -Milliseconds 250
    } while ((Get-Date) -lt $deadline)
    if ($null -eq $about) {
        $process.Refresh()
        Write-Output "Process exited: $($process.HasExited)"
        $elements = [System.Windows.Automation.AutomationElement]::RootElement.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.PropertyCondition]::new([System.Windows.Automation.AutomationElement]::ProcessIdProperty, $process.Id))
        foreach ($element in $elements) { Write-Output "UI: $($element.Current.ControlType.ProgrammaticName) $($element.Current.Name)" }
        Get-WinEvent -FilterHashtable @{LogName='Application'; StartTime=(Get-Date).AddMinutes(-3)} -ErrorAction SilentlyContinue | Where-Object { $_.ProviderName -in @('.NET Runtime','Application Error') } | ForEach-Object { Write-Output $_.Message }
        throw 'About settings window did not appear'
    }
    foreach ($name in @('PocketSSH', '版本 0.3.7', '检查更新', '查看发布页面')) {
        if ($null -eq $about.FindFirst([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.PropertyCondition]::new([System.Windows.Automation.AutomationElement]::NameProperty, $name))) { throw "About content missing: $name" }
    }
    Write-Output 'PASS: Windows Settings opens About with product, version, update check and releases link'

} finally {
    if (-not $process.HasExited) { Stop-Process -Id $process.Id -Force }
}
