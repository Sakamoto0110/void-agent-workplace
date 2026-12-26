# Exercise the actual report offscreen with synthetic records. No runtime or policy is opened.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$AssemblyPath, [string]$RenderDirectory)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework
$asm = [Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath $AssemblyPath).ProviderPath)
$app = [Vaw.Setup.App]::new()
$app.InitializeComponent()
try {
    $root = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
    $project = Join-Path $root 'Example'
    $second = Join-Path $root 'Secondary'
    $time = [DateTimeOffset]::Now.ToString('o')
    $data = @{
        contractId='void.workspace-cleanup/2'; policyPath=(Join-Path $root 'policy.json'); generatedAt=$time
        sweepDeletionSuspended=$true
        budgets=@(
            @{project=$second;level='unlimited';logicalBytes=0}
            @{project=$project;level='exceeded';logicalBytes=3GB;limitBytes=2GB;blockNew=$true}
        )
        items=@(
            @{path=(Join-Path $project 'compile');project=$project;logicalBytes=1GB;reclaimableBytes=256MB
              responsible='builder';task='check';category='Temporary';retentionStatus='retained';verdict='active'
              reasons=@('closed_recently');eligibleAt=$time;uses=@();finishEligible=$null}
            @{path=(Join-Path $project 'package');project=$project;logicalBytes=2GB;reclaimableBytes=1GB
              responsible='builder';task='publish';campaign='qualification';retentionStatus='protected'
              category='Intermediate';verdict='in-use';reasons=@('declared_use');reviewAt=$time
              finishEligible=$false;finishReasons=@('declared_use');dependencies=@('sample-build')
              uses=@(@{by='consumer';task='verify';since=$time})}
        )
    }
    $json = [Text.Json.Nodes.JsonNode]::Parse(($data | ConvertTo-Json -Depth 10))
    $reader = $asm.GetType('Vaw.Setup.ArtifactReport').GetMethod('Read')
    $inputs = [object[]]::new(1)
    $inputs[0] = $json
    $report = $reader.Invoke($null,$inputs)
    $windowType = $asm.GetType('Vaw.Setup.ArtifactReportWindow')
    $window = [Activator]::CreateInstance($windowType,@($report))
    $groups = $window.FindName('Groups')
    $items = $window.FindName('Artifacts')
    $views = $window.FindName('Views')
    $details = $window.FindName('Details')
    if ($groups.Items.Count -ne 2 -or $groups.SelectedItem.Key -ne $project -or
        $groups.SelectedItem.BudgetText -notlike '*New output blocked*' -or
        $window.FindName('Notice').Text -notlike '*suspended*' -or
        $window.FindName('Alerts').Text -ne '1 budget alert' -or
        $window.FindName('Totals').Text -notlike '*3 GiB logical*') { throw 'Project budget or total is incorrect.' }
    if ($items.SelectedItem.Name -ne 'package' -or $details.Items.Value -notcontains 'sample-build' -or
        $details.Items.Value -notcontains 'Blocked' -or $details.Items.Value -notcontains 'declared_use' -or
        $details.Items.Key -notcontains 'Review' -or !($details.Items.Value -like '*consumer*')) {
        throw 'Retention details lost the guarded result, usage, date or dependency.'
    }

    $surface = [Windows.Controls.Border]::new()
    $surface.Background = $window.Background
    $surface.SetValue([Windows.Documents.TextElement]::ForegroundProperty,$window.Foreground)
    $surface.SetValue([Windows.Documents.TextElement]::FontSizeProperty,$window.FontSize)
    $content = $window.Content
    $window.Content = $null
    $surface.Child = $content
    if ($RenderDirectory) {
        if (Test-Path -LiteralPath $RenderDirectory) { throw 'Choose a fresh folder for renders.' }
        $null = [IO.Directory]::CreateDirectory($RenderDirectory)
    }
    foreach ($size in @(@(960,670),@(584,408))) {
        $width,$height = $size
        $surface.Measure([Windows.Size]::new($width,$height))
        $surface.Arrange([Windows.Rect]::new(0,0,$width,$height))
        $surface.Dispatcher.Invoke([Action]{},[Windows.Threading.DispatcherPriority]::ContextIdle)
        $surface.UpdateLayout()
        foreach ($list in $groups,$items) {
            $row = $list.ItemContainerGenerator.ContainerFromIndex(0)
            if (!$row -or $row.ActualWidth -gt $list.ActualWidth -or $row.ActualHeight -gt $list.ActualHeight) {
                throw "First row is clipped at $width."
            }
        }
        if ($window.IsLoaded -or $surface.DesiredSize.Width -gt $width -or $details.ActualHeight -le 0) {
            throw "Report did not fit offscreen at $width."
        }
        if ($RenderDirectory) {
            $bitmap = [Windows.Media.Imaging.RenderTargetBitmap]::new($width,$height,96,96,[Windows.Media.PixelFormats]::Pbgra32)
            $bitmap.Render($surface)
            $encoder = [Windows.Media.Imaging.PngBitmapEncoder]::new()
            $encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
            $stream = [IO.File]::OpenWrite((Join-Path $RenderDirectory "report-$width.png"))
            try { $encoder.Save($stream) } finally { $stream.Dispose() }
        }
    }
    $items.SelectedIndex = 1
    if ($details.Items.Key -notcontains 'Eligible from' -or $details.Items.Key -contains 'Consumer') {
        throw 'Selection did not refresh dates and consumers.'
    }
    $groups.SelectedIndex = 1
    if ($items.HasItems -or $details.HasItems) { throw 'An empty project retained stale details.' }
    $views.SelectedIndex = 1
    if ($groups.Items.Count -ne 2 -or $groups.SelectedItem.Title -ne 'publish') { throw 'Task groups are incorrect.' }
    $views.SelectedIndex = 2
    if ($groups.Items.Title -notcontains 'qualification' -or $groups.Items.Title -notcontains 'Unassigned') {
        throw 'Campaign groups are incorrect.'
    }
    $views.SelectedIndex = 3
    if ($groups.Items.Count -ne 1 -or $groups.SelectedItem.Logical -ne 3GB -or $items.Items.Count -ne 2) {
        throw 'Agent totals are incorrect.'
    }
    $views.SelectedIndex = 4
    $raw = $window.FindName('Raw')
    if (!$raw.IsReadOnly -or $raw.Visibility -ne 'Visible' -or
        ![Text.Json.Nodes.JsonNode]::DeepEquals($json,[Text.Json.Nodes.JsonNode]::Parse($raw.Text))) {
        throw 'JSON view changed the original plan.'
    }
    $inputs[0] = [Text.Json.Nodes.JsonNode]::Parse('{"contractId":"void.workspace-cleanup/1","items":[]}')
    if ($null -ne $reader.Invoke($null,$inputs)) { throw 'A legacy report requires the raw fallback.' }
    $data.budgets = @(@{project=$project;level='unknown';partial=$true;logicalBytes=1GB;limitBytes=2GB})
    $data.artifactContract = 'void.build-artifacts/1'
    $data.sweepAvailable = $false
    $data.items = @()
    $inputs[0] = [Text.Json.Nodes.JsonNode]::Parse(($data | ConvertTo-Json -Depth 10))
    $partial = $reader.Invoke($null,$inputs)
    $current = [Activator]::CreateInstance($windowType,@($partial))
    if ($current.FindName('Notice').Text -notlike '*No global sweep*') {
        throw 'The live artifact report must distinguish retirement from a suspended sweep.'
    }
    if ($partial.Alerts -ne 1 -or $partial.Views[0][0].BudgetText -notlike '*Partial scan*') {
        throw 'Incomplete budget coverage appeared healthy.'
    }
    'PASS Read-only artifact report, compact layout, grouping, retention, budget alerts and JSON fallback'
} finally {
    $app.Shutdown()
}
