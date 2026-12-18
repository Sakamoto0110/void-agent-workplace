using System.Diagnostics;
using System.Windows;
using Vaw.Deployment;

namespace Vaw.Setup;

internal sealed partial class DeploymentPanel
{
    private readonly Func<CancellationToken, Task<GitHubCliStatus>> checkGitHub;
    private readonly Func<CancellationToken, Task> signIn;
    private CancellationTokenSource? gitHubCheck;

    private static async Task SignInAsync(CancellationToken stop)
    {
        stop.ThrowIfCancellationRequested();
        var info = GitHubCliSession.LoginStartInfo() ?? throw new InvalidOperationException();
        using var terminal = Process.Start(info) ?? throw new InvalidOperationException();
        // The CLI owns the terminal and browser. Closing the viewer only stops
        // waiting. Verify the active session again regardless of the exit code.
        await terminal.WaitForExitAsync(stop);
    }

    private async void CheckGitHub_Click(object sender, RoutedEventArgs e) => await RefreshGitHubAsync();

    private async void SignInGitHub_Click(object sender, RoutedEventArgs e)
    {
        if (SignInGitHub.IsEnabled && SignInGitHub.Visibility == Visibility.Visible)
            await RefreshGitHubAsync(true);
    }

    private void GitHubMessage(string text, string color, bool offerLogin = false)
    {
        GitHubStatus.Text = text;
        GitHubStatus.Foreground = ColorFor(color);
        SignInGitHub.IsEnabled = offerLogin;
        SignInGitHub.Visibility = GitHubCommand.Visibility = offerLogin ? Visibility.Visible : Visibility.Collapsed;
    }

    // Explicitly separate sign-in from journal polling and operation approval.
    internal async Task RefreshGitHubAsync(bool interactive = false)
    {
        if (gitHubCheck != null) return;
        using var check = new CancellationTokenSource();
        gitHubCheck = check;
        signedIn = null;
        if (host != null) LockControls(reading);
        CheckGitHub.IsEnabled = false;
        try
        {
            if (interactive)
            {
                GitHubMessage("Follow the prompts in the GitHub CLI window to finish signing in.", "Accent");
                await signIn(check.Token);
                if (check.IsCancellationRequested) return;
            }
            GitHubMessage("Checking sign-in…", "Muted");
            var session = await checkGitHub(check.Token);
            if (check.IsCancellationRequested) return;
            switch (session.Status)
            {
                case "authenticated" when session.AccountId > 0 && !string.IsNullOrWhiteSpace(session.Login):
                    signedIn = session;
                    GitHubMessage($"Signed in as @{session.Login} on github.com", "Accent");
                    break;
                case "missing":
                    GitHubMessage("Install GitHub CLI in Program Files, then check sign-in again.", "Warning");
                    break;
                case "unauthenticated":
                    GitHubMessage("Sign in to github.com to use your account for agent deployments.", "Warning", true);
                    break;
                default:
                    GitHubMessage("Could not verify sign-in. Check your connection and try again.", "Warning");
                    break;
            }
        }
        catch (Exception)
        {
            if (!check.IsCancellationRequested)
                GitHubMessage("Could not complete sign-in. Try GitHub CLI in a terminal.", "Warning", true);
        }
        finally
        {
            gitHubCheck = null;
            if (!check.IsCancellationRequested) CheckGitHub.IsEnabled = true;
            if (host != null) LockControls(reading);
        }
    }
}
