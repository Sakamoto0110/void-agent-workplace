using System.IO;
using System.Windows;
using Microsoft.Data.Sqlite;

namespace Vaw.Setup;

public partial class App : Application
{
    protected override void OnStartup(StartupEventArgs e)
    {
        if (e.Args is not ["--verify-package"])
        {
            StartupUri = new Uri("MainWindow.xaml", UriKind.Relative);
            base.OnStartup(e);
            return;
        }

        // Run the published app itself without opening a window, inspecting a
        // registration, starting the Bridge or touching the live SQLite store.
        try
        {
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
            Shutdown(0);
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine(ex.Message);
            Shutdown(1);
        }
    }
}
