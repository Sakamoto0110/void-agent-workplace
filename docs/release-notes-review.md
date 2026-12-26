# From a release to a GitHub changelog

A field team can save maps offline. The client draws the selection and a
library saves the map. To the reader, that is one feature. The
[Harbor example](../examples/changelog/Harbor.md) describes it once.
The private record identifies both commits behind that row.

## Try the example

Harbor is fictional. The [manifest](../tests/fixtures/release-notes/synthetic.json)
contains the build and commit evidence. The [copy](../tests/fixtures/release-notes/copy.json)
contains the wording. Run these commands at the VAW root in PowerShell 7.3
or later. They return values in memory.

```powershell
$command = './scripts/changelog.ps1'
$inputFiles = @{
    Manifest = 'tests/fixtures/release-notes/synthetic.json'
    Copy = 'tests/fixtures/release-notes/copy.json'
}
$markdown = & $command published @inputFiles
$internal = & $command published @inputFiles -View Internal
$trace = & $command published @inputFiles -View Evidence | ConvertFrom-Json
$row = $trace.entries | Where-Object title -EQ 'Offline maps'
$markdown.Split([char]10)[$row.line - 1]
$row.commits
$trace.excluded
```

Build 42 and build 43 both use version `2.4.0.0`. Only build 42 matches
the publication receipt. The offline map and sync changes reached users.
Automatic cleanup was reverted. A filter exists only in the local build.
The private tables explain both exclusions. The release heading uses the
[public version](versioning.md#canonical-form).

## Draft a real change

Start with one local range per repository. Check the base against the last
confirmed delivery. For example, with a client and a library in the same
workspace, resolve each range separately. Use the actual working paths
and approved base revisions in place of the variables.

```powershell
$roots = @{ client = $clientRoot; library = $libraryRoot }
$client = & $command history -Repository $clientRoot -From $clientBase -To HEAD | ConvertFrom-Json
$library = & $command history -Repository $libraryRoot -From $libraryBase -To HEAD | ConvertFrom-Json
```

Use the returned `base` and `head` values for each repository in the
[private manifest](../contracts/changelog/changelog-contract.md#private-inputs).
A source draft needs no build or publication receipt. Put commits supporting
one effect together under the same change ID. A merge with no separate
effect belongs in an internal row. Verify the effect against its sources,
then write the copy. Include private evidence paths only in the manifest.

```powershell
$draft = @{
    Manifest = $privateManifest
    Copy = $privateCopy
    Build = 'snapshot'
    Repositories = $roots
}
$public = & $command draft @draft
$internal = & $command draft @draft -View Internal
$evidence = & $command draft @draft -View Evidence | ConvertFrom-Json
$evidence.rangeVerified
```

With approval to save a draft, choose a new public file outside the official
release path. Use a separate private directory for the manifest, copy and
evidence. The following example refuses to replace an existing public file.

```powershell
$stream = [IO.File]::Open($newDraftPath, [IO.FileMode]::CreateNew)
try { $stream.Write([Text.Encoding]::UTF8.GetBytes($public)) }
finally { $stream.Dispose() }
& $command draft @draft -CheckPath $newDraftPath
```

The renderer uses the [same layout](../contracts/changelog/changelog-template.md)
in both agent packages. An opted-in profile declares
`{"id":"changelog","version":"1"}` in its composition. Use the installed
`project-binding/scripts/changelog.ps1` for that selection. A catalog entry
alone does not change a profile or install a skill.

## Qualification and limits

The initial Block 6 rehearsal at `717c378` used a synthetic receipt.
The current [release tests](../tests/ReleaseNotes.Tests.ps1) check eight
effects from three repositories, two exclusions, changed text, swapped
IDs, mismatched artifacts, changes to private commit attribution and
required check failures. The [Git tests](../tests/ChangelogHistory.Tests.ps1)
create two local repositories, exercise real merges and reversals, and
reject missing or out-of-range commits. The [adapter tests](../tests/Adapter.Tests.ps1)
check both selected and unselected packages.

A reviewer still decides which changes belong together, checks the wording
and confirms any provider receipt. Git coverage alone cannot detect a
misleading summary. No network access, provider credentials, active project
registration or deployment is required to run these tests.
