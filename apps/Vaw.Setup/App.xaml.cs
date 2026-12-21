using System.IO;
using System.Windows;
using Microsoft.Data.Sqlite;

namespace Vaw.Setup;

public partial class App : Application
{
#if VAW_DATA_LAB
    internal DataLabWindow PrepareLaboratory(string[] args)
    {
        if (args is not ["--data-lab", var root] || !Path.IsPathFullyQualified(root))
            throw new ArgumentException("Use --data-lab <absolute laboratory directory>.");
        var window = new DataLabWindow(new Vaw.Data.LabBrowser(root));
        MainWindow = window;
        return window;
    }
#endif

    protected override async void OnStartup(StartupEventArgs e)
    {
        if (e.Args is not ["--verify-package"])
        {
#if VAW_DATA_LAB
            // The laboratory build must never fall through to discovery or live settings.
            try
            {
                PrepareLaboratory(e.Args);
                base.OnStartup(e);
                MainWindow.Show();
            }
            catch (Exception ex)
            {
                Console.Error.WriteLine(ex.Message);
                Shutdown(2);
            }
#else
            base.OnStartup(e);
            // An offline host can own the window before pumping the dispatcher.
            if (MainWindow == null) new MainWindow().Show();
#endif
            return;
        }

        // Run the published app itself without opening a window, inspecting a
        // registration, starting the Bridge or touching the live SQLite store.
        ShutdownMode = ShutdownMode.OnExplicitShutdown;
        try
        {
            Environment.SetEnvironmentVariable("VAW_SETUP_SETTINGS_DIR",
                Path.Combine(Path.GetTempPath(), Path.GetRandomFileName()));
            string root = AppContext.BaseDirectory;
            foreach (string path in new[] { "Support/setup-backend.ps1", "Support/setup-deployment.ps1",
                "Support/setup-review.ps1", "Support/setup-catalog.ps1", "Support/setup-profile.ps1", "Support/setup-update.ps1",
                "runtime/vaw.ps1", "powershell/pwsh.exe", "bridge/Vaw.Bridge.exe" })
                if (!File.Exists(Path.Combine(root, path))) throw new FileNotFoundException(path);
            using var connection = new SqliteConnection("Data Source=:memory:");
            connection.Open();
            using var command = connection.CreateCommand();
            command.CommandText = "SELECT 1";
            if (command.ExecuteScalar() is not 1L) throw new InvalidDataException();
            var scope = new Installation("probe", root, "project", "resolved", "", "", "", false, false);
            var panel = new DeploymentPanel(scope, scope.Id, true,
                (_, _) => throw new InvalidOperationException(), (_, _) => false);
            if (panel.FindName("Refresh") == null || panel.FindName("CheckGitHub") == null ||
                panel.FindName("SignInGitHub") == null || panel.FindName("Deploy") == null ||
                panel.FindName("SubmitPlan") == null) throw new InvalidDataException();
            var shell = new MainWindow();
            try
            {
                await shell.NavigationReady.WaitAsync(TimeSpan.FromSeconds(10));
                if (shell.IsLoaded || NekoLib.Navigation.NavigationService.Current is not InstallationsPage)
                    throw new InvalidDataException("Control Center did not mount its initial page offline.");
            }
            finally { shell.Close(); }
            Shutdown(0);
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine(ex.Message);
            Shutdown(1);
        }
    }
}
