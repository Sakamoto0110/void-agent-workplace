# Pump the initial WPF navigation without discovering installations or opening the desktop.
function Wait-ControlCenterPage($Window) {
    if ([Windows.Application]::Current.MainWindow -ne $Window -or $Window.IsLoaded) {
        throw 'Expected a single offline Control Center window.'
    }
    $flags = [Reflection.BindingFlags]'NonPublic,Instance'
    $Window.GetType().GetField('monitor',$flags).GetValue($Window).Stop()
    $ready = $Window.GetType().GetProperty('NavigationReady',$flags).GetValue($Window)
    $deadline = [Diagnostics.Stopwatch]::StartNew()
    while (!$ready.IsCompleted) {
        if ($deadline.Elapsed.TotalSeconds -gt 8) { throw 'Navigation timeout.' }
        $Window.Dispatcher.Invoke([Action]{},[Windows.Threading.DispatcherPriority]::ApplicationIdle)
        if (!$ready.IsCompleted) { Start-Sleep -Milliseconds 5 }
    }
    $ready.GetAwaiter().GetResult() | Out-Null
    if ($Window.IsLoaded -or $Window.IsVisible -or
        [NekoLib.Navigation.NavigationService]::Current -isnot [Vaw.Setup.InstallationsPage]) {
        throw 'Failed to mount the installations page offline.'
    }
}
