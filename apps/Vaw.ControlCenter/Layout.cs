using System.Windows;
using System.Windows.Controls;
using System.Windows.Data;
using System.Windows.Documents;

namespace Vaw.Setup;

public partial class MainWindow
{
    // WPF measures the client area in DIPs. Reflow the existing controls
    // without restarting navigation, recreating pages or scaling the window.
    private readonly record struct Layout(bool RailOnly, bool Dense, bool Narrow, bool SplitDirectory, bool SplitMcp,
        bool Short, bool Overflow);
    private Layout? layout;

    private void ShellSizeChanged(object sender, SizeChangedEventArgs e)
    {
        var (width, height) = (e.NewSize.Width, e.NewSize.Height);
        var next = new Layout(width < 1000, width < 900 || height < 630,
            width < 860, width >= 710, width >= 830, height < 510, height < 430);
        if (layout == next) return;
        layout = next;

        Rail.Width = next.RailOnly ? 58 : 194;
        Rail.Resources["RailText"] = next.RailOnly ? Visibility.Collapsed : Visibility.Visible;
        Rail.Resources["GroupVisibility"] = next.RailOnly || next.Short ? Visibility.Collapsed : Visibility.Visible;
        Rail.Resources["RailHeight"] = next.Short ? 34d : 37d;
        RailBrand.Height = next.Short ? 50 : 66;
        BrandText.Visibility = next.RailOnly ? Visibility.Collapsed : Visibility.Visible;
        if (!next.Overflow) MoreButton.ContextMenu.IsOpen = false;
        AdminActions.Visibility = next.Overflow ? Visibility.Collapsed : Visibility.Visible;
        MoreButton.Visibility = next.Overflow ? Visibility.Visible : Visibility.Collapsed;
        Body.Margin = new Thickness(next.RailOnly ? 10 : 18, 0, next.RailOnly ? 8 : 14, 0);
        PageTitle.FontSize = next.Dense ? 19 : 23;
        PageBar.Height = next.Dense ? 52 : 65;
        TextElement.SetFontSize(ShellRoot, next.Dense ? 13 : 14);
        ShellRoot.Resources["PanelInset"] = next.Dense ? new Thickness(12, 10, 12, 10) : new Thickness(16, 14, 16, 14);
        ShellRoot.Resources["PanelSpacing"] = new Thickness(0, 0, 0, next.Dense ? 8 : 12);
        ShellRoot.Resources["ButtonInset"] = next.Dense ? new Thickness(10, 4, 10, 4) : new Thickness(12, 5, 12, 5);
        ShellRoot.Resources["ControlSpacing"] = next.Dense ? new Thickness(0, 0, 6, 4) : new Thickness(0, 0, 7, 6);
        ShellRoot.Resources["ControlHeight"] = next.Dense ? 30d : 34d;
        ActivityList.Resources["TimestampWidth"] = new GridLength(next.Narrow ? 102 : 138);
        ActivityList.Resources["OutcomeWidth"] = new GridLength(next.Narrow ? 104 : 145);
        UpdatePanes(next);
    }

    private void InitializeOverflow()
    {
        MoreAdmin.SetBinding(IsEnabledProperty, new Binding(nameof(IsEnabled)) { Source = AdvancedButton });
        MoreSettings.SetBinding(IsEnabledProperty, new Binding(nameof(IsEnabled)) { Source = SettingsButton });
        MoreButton.ContextMenu.PlacementTarget = MoreButton;
    }

    private void More_Click(object sender, RoutedEventArgs e) => MoreButton.ContextMenu.IsOpen = true;

    private void ShowConfigurationReview()
    {
        ShowDetails.IsChecked = true;
        ConfigurationReview.Visibility = Visibility.Visible;
        // Administration can request a review while the page is still mounting.
        if (ConfigurationReview.IsLoaded) ConfigurationReview.BringIntoView();
        else
        {
            ConfigurationReview.Loaded -= ScrollToReview;
            ConfigurationReview.Loaded += ScrollToReview;
        }
    }

    private void ScrollToReview(object sender, RoutedEventArgs e)
    {
        ConfigurationReview.Loaded -= ScrollToReview;
        if (ConfigurationReview.IsVisible) ConfigurationReview.BringIntoView();
    }

    private void PaneChanged(object sender, RoutedEventArgs e)
    {
        if (layout is { } current) UpdatePanes(current);
    }

    private void UpdatePanes(Layout mode)
    {
        DirectoryHeading.Visibility = mode.SplitDirectory ? Visibility.Visible : Visibility.Collapsed;
        Grid.SetRow(ScopeCount, mode.SplitDirectory ? 1 : 0);
        Grid.SetColumnSpan(ScopeCount, mode.SplitDirectory ? 2 : 1);
        BridgeHeading.Visibility = mode.SplitMcp ? Visibility.Visible : Visibility.Collapsed;
        ArrangePair(mode.SplitDirectory, ScopeSwitch, ShowDetails, ScopeContainer, ScopeDetails,
            ScopeColumn, new GridLength(mode.Narrow ? 206 : 252), mode.Narrow ? 8 : 12);
        ArrangePair(mode.SplitMcp, McpSwitch, ShowClients, BridgeAccess, McpClients,
            BridgeColumn, new GridLength(2, GridUnitType.Star), 12);
    }

    private static void ArrangePair(bool split, FrameworkElement selector, RadioButton secondChoice,
        FrameworkElement first, FrameworkElement second, ColumnDefinition column, GridLength width, double gap)
    {
        selector.Visibility = split ? Visibility.Collapsed : Visibility.Visible;
        bool showSecond = secondChoice.IsChecked == true;
        first.Visibility = split || !showSecond ? Visibility.Visible : Visibility.Collapsed;
        second.Visibility = split || showSecond ? Visibility.Visible : Visibility.Collapsed;
        first.Margin = new Thickness(0, 0, split ? gap : 0, 0);
        column.Width = split ? width : new GridLength(0);
        Grid.SetColumn(first, split ? 0 : 1);
    }
}
