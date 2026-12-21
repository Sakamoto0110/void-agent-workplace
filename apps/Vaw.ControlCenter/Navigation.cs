using System.Windows;
using System.Windows.Controls;
using System.Windows.Data;
using NekoLib.Navigation;
using NekoLib.Navigation.Bootstrap;
using NekoLib.Navigation.Metadata;
using NekoLib.Navigation.Metadata.Attributes;
using NekoLib.Navigation.Wpf.Adapters;
using NekoLib.Navigation.Wpf.Hosting;

namespace Vaw.Setup;

// Keep each form in the shell's XAML namescope so the shared handlers retain
// their exact controls. A pane enters the visual tree only through Navigation.
public sealed class SectionItem : ListBoxItem
{
    public Type Destination { get; set; } = null!;
    public FrameworkElement Pane { get; set; } = null!;
}

public abstract class SectionPage : PageView
{
    protected SectionPage()
    {
        HorizontalContentAlignment = HorizontalAlignment.Stretch;
        VerticalContentAlignment = VerticalAlignment.Stretch;
    }

    public override Task OnNavigatedToAsync(NavigationArgs args)
    {
        if (args.Payload is not SectionItem item || item.Destination != GetType())
            throw new InvalidOperationException("Navigation target does not match its view.");
        if (Content == null)
        {
            SetBinding(IsEnabledProperty, new Binding(nameof(IsEnabled)) { Source = item, Mode = BindingMode.OneWay });
            Content = item.Pane;
        }
        return Task.CompletedTask;
    }
}

[PageReuse(PageReusePolicy.StrongSingleton)]
public sealed class InstallationsPage : SectionPage { }

[PageReuse(PageReusePolicy.StrongSingleton)]
public sealed class SetupPage : SectionPage { }

[PageReuse(PageReusePolicy.StrongSingleton)]
public sealed class McpPage : SectionPage { }

[PageReuse(PageReusePolicy.StrongSingleton)]
public sealed class ActivityPage : SectionPage { }

public partial class MainWindow
{
    private bool navigating;
    private bool navigationClosed;
    private SectionItem? displayed;
    internal Task NavigationReady { get; private set; } = Task.CompletedTask;

    protected override void OnInitialized(EventArgs e)
    {
        base.OnInitialized(e);
        InitializeOverflow();
        FilterHint.SetBinding(DataContextProperty, new Binding(nameof(TextBox.Text)) { Source = ScopeSearch });
        LifecycleActions.SetBinding(VisibilityProperty, new Binding(nameof(Visibility)) { Source = InstalledActions });
        PageNavBootstrap.Use<WpfPlatformAdapter>(PageHost)
            .RegisterPagesFromAssembly(typeof(SectionPage).Assembly)
            .Start();
        Closed += async (_, _) =>
        {
            navigationClosed = true;
            await NavigationService.Shutdown();
        };
        MainTabs.SelectionChanged += SectionChanged;
        MainTabs.SelectedItem = InstalledTab;
    }

    private void SectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (e.OriginalSource != MainTabs || navigating || navigationClosed) return;
        // The shell can be constructed by an STA host before WPF starts its
        // message loop. Start transitions on the WPF dispatcher in both cases.
        NavigationReady = Dispatcher.InvokeAsync(NavigateAsync).Task.Unwrap();
    }

    private async Task NavigateAsync()
    {
        if (navigating || navigationClosed) return;
        navigating = true;
        try
        {
            // A built-in action may redirect to another section while a page
            // mounts. Only the most recent selection should remain visible.
            while (!navigationClosed)
            {
                if (MainTabs.SelectedItem is not SectionItem { IsEnabled: true } item)
                {
                    MainTabs.SelectedItem = displayed is { IsEnabled: true } ? displayed : InstalledTab;
                    break;
                }
                if (item == displayed) break;
                await NavigationService.SwitchPage(item.Destination, NavigationArgs.Default(item));
                if (navigationClosed) return;
                if (NavigationService.Current?.GetType() != item.Destination)
                    throw new InvalidOperationException($"Could not open {item.Content}.");
                displayed = item;
                PageTitle.Text = item.Content.ToString();
                AddInstallation.Visibility = item == InstalledTab ? Visibility.Visible : Visibility.Collapsed;
            }
        }
        catch (Exception ex)
        {
            if (navigationClosed) return;
            MainTabs.SelectedItem = displayed;
            Status.Text = "Navigation failed. " + ex.GetBaseException().Message;
        }
        finally { navigating = false; }
    }

    private void OpenSetup_Click(object sender, RoutedEventArgs e) => MainTabs.SelectedItem = SetupTab;

}
