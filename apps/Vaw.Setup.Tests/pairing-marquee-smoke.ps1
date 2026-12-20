# Run in a fresh PowerShell 7 -STA process. No windows, mouse or client sessions.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$AssemblyPath)
$ErrorActionPreference='Stop'
Add-Type -AssemblyName PresentationFramework
$assembly=[Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath $AssemblyPath).ProviderPath)
$type=$assembly.GetType('Vaw.Setup.PairingMarquee',$true)
$flags=[Reflection.BindingFlags]'NonPublic,Instance'
$theme=Get-Content -LiteralPath "$PSScriptRoot/../Vaw.Setup/App.xaml" -Raw
$app=[Windows.Markup.XamlReader]::Parse($theme.Replace('x:Class="Vaw.Setup.App"',''))
$canvas=[Windows.Documents.AdornerDecorator]::new()
$list=[Windows.Controls.ListBox]::new()
$list.SelectionMode='Extended'
[Windows.Controls.ScrollViewer]::SetCanContentScroll($list,$false)
[Windows.Controls.ScrollViewer]::SetHorizontalScrollBarVisibility($list,'Disabled')
$canvas.Child=$list
$marquee=[Activator]::CreateInstance($type,$flags,$null,@($list),$null)
function Invoke-Gesture([string]$Method,[object[]]$Arguments=@()){
    $type.GetMethod($Method,$flags).Invoke($marquee,$Arguments)
}
function Update-Viewport {
    $canvas.Measure([Windows.Size]::new(350,165))
    $canvas.Arrange([Windows.Rect]::new(0,0,350,165))
    $canvas.UpdateLayout()
}
function Assert-SelectedRows([int[]]$Expected) {
    $selected=@($list.SelectedItems | ForEach-Object { $_.Content } | Sort-Object)
    if(($selected -join ',') -ne ($Expected -join ',')){throw "Selected rows $selected, expected $Expected"}
}
try {
    foreach($number in 0..2){
        $item=[Windows.Controls.ListBoxItem]::new()
        $item.Height=30
        $item.Content=$number
        [void]$list.Items.Add($item)
    }
    Update-Viewport
    $viewport=$type.GetMethod('Viewport',[Reflection.BindingFlags]'NonPublic,Static').Invoke($null,@($list))
    $viewer=$viewport.TemplatedParent
    Invoke-Gesture Arm @($viewport,$viewer,[Windows.Point]::new(100,120),$false,$true)
    Invoke-Gesture Drag @([Windows.Point]::new(40,43))
    Assert-SelectedRows @(1,2)
    $adorner=$canvas.AdornerLayer.GetAdorners($viewport)
    if($adorner.Count -ne 1 -or $adorner[0].IsHitTestVisible){throw 'Selection overlay missing or intercepting input'}
    Invoke-Gesture Finish @($false)
    if($canvas.AdornerLayer.GetAdorners($viewport)){throw 'Selection overlay survived release'}
    Invoke-Gesture Arm @($viewport,$viewer,[Windows.Point]::new(50,12),$true,$false)
    Invoke-Gesture Drag @([Windows.Point]::new(200,50))
    Assert-SelectedRows @(0,2)
    Invoke-Gesture Drag @([Windows.Point]::new(200,21))
    Assert-SelectedRows @(0,1,2)
    Invoke-Gesture Finish @($false)
    'PASS Blank-space selection, Ctrl toggling, drag reversal and noninteractive overlay'

    foreach($number in 3..15){
        $item=[Windows.Controls.ListBoxItem]::new()
        $item.Height=30
        $item.Content=$number
        [void]$list.Items.Add($item)
    }
    Update-Viewport
    Invoke-Gesture Arm @($viewport,$viewer,[Windows.Point]::new(20,42),$false,$false)
    Invoke-Gesture Drag @([Windows.Point]::new(20,240))
    foreach($tick in 1..6){Invoke-Gesture Scroll; Update-Viewport}
    if($viewer.VerticalOffset -le 60){throw 'Dragging below the viewport did not scroll'}
    Assert-SelectedRows (1..([Math]::Floor(($viewer.VerticalOffset+$viewport.ActualHeight)/30)))
    Invoke-Gesture Drag @([Windows.Point]::new(40,-80))
    foreach($tick in 1..8){Invoke-Gesture Scroll; Update-Viewport}
    if($viewer.VerticalOffset -ne 0){throw 'Dragging above the viewport did not reach the top'}
    Assert-SelectedRows @(0,1)
    $list.Items.RemoveAt(15)
    if($type.GetProperty('IsSelecting',$flags).GetValue($marquee) -or
        $type.GetField('timer',$flags).GetValue($marquee).IsEnabled){throw 'Item refresh left a stale gesture'}
    'PASS Auto-scroll in both directions, offscreen selection and cancellation on item refresh'
} finally {
    Invoke-Gesture Finish @($false)
    $app.Shutdown()
}
