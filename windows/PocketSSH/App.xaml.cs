using System.Windows;
using System.IO;
namespace PocketSSH;

public partial class App : Application
{
    private FileStream? workspaceLease;
    protected override void OnExit(ExitEventArgs e)
    {
        workspaceLease?.Dispose();
        base.OnExit(e);
    }
    protected override void OnStartup(StartupEventArgs e)
    {
        try { workspaceLease = Vault.OpenFolder(); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or InvalidDataException or System.Security.SecurityException)
        {
            MessageBox.Show($"无法打开资料目录，请确认目录可写、资料完整且未被占用。\nCannot open the data folder. Check write access, data integrity and other running copies.\n\n{Vault.Folder}\n{ex.Message}",
                "PocketSSH", MessageBoxButton.OK, MessageBoxImage.Error);
            Shutdown(1);
            return;
        }
        // WPF resolves implicit styles by the exact type of the window.
        foreach (var type in new[] { typeof(MainWindow), typeof(SettingsWindow), typeof(HostEditor), typeof(TransferWindow) })
            Resources[type] = Resources[typeof(Window)];
        Typography.Apply(13, Typography.Scale());
        base.OnStartup(e);
    }
}
