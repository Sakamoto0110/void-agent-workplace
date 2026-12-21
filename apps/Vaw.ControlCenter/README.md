# VAW Control Center

This is the default Windows interface. [Build the tools](../../tools/README.md)
and open `tools/Vaw.Setup.exe`. The executable name, local preferences and
runtime selection are shared with earlier releases. The application acts on
real installations when opened normally.

## Navigation and layout

The [desktop project](../Vaw.Setup/Vaw.Setup.csproj) compiles this shell with
the WPF theme, handlers, dialogs and backend scripts. NekoLib discovers the
four page types in `Navigation.cs` by assembly scan. Page reuse attributes
keep filters, selections and setup drafts across navigation. The separate
data laboratory remains an opt-in build.

Narrow windows switch to an icon rail and let users switch between panes.
Short windows hide group labels first. Below 430 device-independent pixels
of client height, **More** contains **Administration** and **Runtime settings**.
The Bridge entry follows the active pairing rules at every size.

## Verify offline

Run the following from the checkout root on Windows with the .NET 10 SDK
and PowerShell 7. The script builds the same desktop project locally and
tests its pages in a fresh STA process without opening the application.

```powershell
pwsh -NoProfile -File ./apps/Vaw.ControlCenter/Build.ps1 -Render
```

Omit `-Render` to skip synthetic screenshots in `bin/renders`. Navigation,
draft retention, workspace selection, command availability and layout
transitions are tested in both modes. See the [desktop tests](../Vaw.Setup.Tests/README.md)
for the individual workflows.
