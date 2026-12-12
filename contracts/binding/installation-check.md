# Installation check

Contract ID `void.installation-check/1`

Run the check on demand with PowerShell 7 from the VAW source checkout or
an adapter package built with this capability.

```powershell
./vaw.ps1 check -RepositoryPath C:/workspace/project
./vaw.ps1 check -WorkspacePath C:/workspace
```

The default target is the Git repository at the current location. A workspace
target is its root directory. The command reads the applicable activation for
the target and uses its registry and pinned resolver. `-ActivationPath` selects
an explicit receipt. For diagnosis of a separate source or package context, use
`-BindingsPath`. Source invocations may also supply `-ProfilesPath` and
`-WorkplacesPath`. Explicit registry and definition paths bypass activation
discovery. An installed package always uses its bundled definitions in its own
context.

The command emits one JSON report with `contractId`, `status`, `scope`,
`target`, `context`, `checks`, and `capabilities`. The checks report installation
selection, binding, package inventory, installed skill catalogs, and the recorded
baseline. Each includes a normalized `state` and the underlying `status`.
Activation context verifies the full selected package inventory before running
its resolver when that inventory is pinned. A standalone project locator uses
its project setup receipt to check the installed package manifests and catalogs.
Catalog checks cover the applicable project or workplace members.
The installed package context can read its own catalog without a selected
inventory. Its package state is `present`. Binding findings preserve the native
diagnostic codes and detail.

| Overall status | Exit | Meaning |
| --- | ---: | --- |
| `working` | 0 | The binding resolves and the checks performed found no issue. |
| `inactive` | 4 | The target is unbound or the inspected installation is retained. |
| `attention` | 10 | A warning or a missing inventory pin limits the selected inspection. |
| `broken` | 11 | A checked integration component is inconsistent or unusable. |
| `paused` | 13 | The selected installation reports a paused or failed maintenance window. |
| `tool_error` | 1 | Invalid usage or failure to construct a report. |

`capabilities` reflects the bound project's composition or the capabilities
shared by the workspace. `selection` describes whether the profile declares
each capability. `health` describes a check actually performed and is
`not_checked` when a declared capability has no inspection probe. Baseline
status reports recorded adoption. The inspection does not execute operations,
launch builds, test products, repair state, or register any background activity.
It is read-only and requires an explicit command invocation.
