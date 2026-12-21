# Block 4 review of VAW documentation search

On 2026-12-20 the offline run `VAW-04B` used revision
`cc8553064a529e95d108c1ae76436e517558744b`. The owner approved the
[document boundary](research-pilot.md#owner-review). The review stops
before [context retrieval](TODO.md#retrieve-context-on-demand).

## Search results

The exact identifiers in the fixed set all ranked first in both languages.
The independent questions exposed a limitation. When a reader describes
an action in their own words, the section that answers it can be absent
from the first twelve results.

| Question set | Vocabulary | First result | First five |
| --- | --- | ---: | ---: |
| [Fixed](../tests/fixtures/search/questions.json) | Original | 15/18 | 15/18 |
| Fixed | With glossary | 17/18 | 18/18 |
| [Independent](../tests/fixtures/search/holdout.json) | Original | 4/10 | 6/10 |
| Independent | With glossary | 4/10 | 6/10 |

Each pair asks for the same path and heading in English and Portuguese.
The scorer records the first matching rank through twelve, along with the
first five locations. No duplicate heading and body or wrong scope appeared
in those five. The questions measure retrieval only. They do not establish
that a generated answer would be correct.

The first set was fixed at `0ffaf00`. In the initial snapshot at `adfb563`,
the Portuguese campaign question produced no results. The release rehearsal
and documentation design questions led to an unrelated revision and Pairings.
After adding the glossary at `d9f89bc`, the first two ranked first. The
design question ranked fourth because the ADR appeared before the roadmap
section required by the test.

A separate author prepared the independent set without seeing the first set
or glossary. The questions were committed at `b4af123` before scoring.
The glossary stayed fixed. The final replay reproduced all ranks and the
same first five locations on both expanded sets.

| Independent subject | English rank | Portuguese rank | First result with glossary |
| --- | ---: | ---: | --- |
| Remove a repository from a workspace | Outside 12 | Outside 12 | A relocation plan and an unrelated schema field |
| Edit a shared input for one test | 9 | Outside 12 | Design check and a schema field for tests |
| Git client skips hooks | 2 | 2 | Correct document, introductory section |
| Selective cleanup | 1 | 1 | Adopting legacy content |
| Move evidence | 1 | 1 | Relocating historical evidence and approvals |

The four literal questions all succeeded. Only two of six independent
paraphrases reached the first five. Preserve these misses. For a future
comparison, test ranking by source authority and section context on new
questions before relying on the first hit for an answer.

## Inventory and access

The [manifest](search-scope.json) admitted 27 guides, one current handoff,
30 contracts, 45 schemas, one decision and one public policy. Three additional
references identify a tool declaration, a legacy guide and a runtime
observation. The snapshot contains no bodies for those references.
Generation 1 contained 108 inventory entries and 1,999 passages. A second
refresh parsed zero entries. A separate read-only verification checked each
content digest and SQLite integrity.

The [index tests](../tests/DataLab/IndexCases.cs) compare full and incremental
locations after adding, moving, editing and deleting files. They cover an
empty document, mixed evidence, missing members, a stale handoff, revoked
access, revision and working-state changes and a failed update. Queries
recheck source digests against the authorized snapshot. A copy cannot
observe subsequent changes in the original checkout.

[Query tests](../tests/DataLab/QueryCases.cs) cover overloads, package and
target selection, unknown versions, multiple declarations, explicit history,
quoted phrases and duplicate citations. In the snapshot, `bridge_connect`
resolves to a source reference. `deployment/1` resolves to the contract and
`deployment/2` to its reserved use in the plan. Searching
`vaw::bridge-listening` returns the participant rule. Only a recent authorized
observation can establish current listening.

## Isolated application

The optional Setup build opens one laboratory window over three synthetic
stores. The documents view uses the pinned VAW sources. The usage view uses
nine synthetic measurements. The [browser tests](../tests/DataLab/BrowserCases.cs)
compare them with the T13 fixture and T05 export. The [offscreen WPF test](../tests/DataViews/Program.cs)
checked all 171 displayed values, late reads, cancellation, empty results,
export preview and filtered output. The default build excludes the laboratory.
No installed application, live project or client registration changed.

The usage screen was added ahead of the owner's request. The owner chose
to retain it. Connecting it to real installations remains a separate decision.
The actual run measurements are in the private HTML dashboard. The private
review directory holds the snapshot, scores, logs and offscreen captures.

## Reproduce the review

Use a clean checkout of the tested revision with .NET 10 and PowerShell 7
on Windows. Use a new directory for each run. The laboratory rejects an
existing snapshot or score file. To reproduce the original vocabulary, use
the same built runner with a separate clean source checkout at `adfb563`.

```powershell
$out = Join-Path $PWD ".local/search-$([guid]::NewGuid())"
$snapshot = Join-Path $out 'lab'
dotnet build tests/DataLab -c Release --artifacts-path $out
$lab = Join-Path $out 'bin/DataLab/release/DataLab.exe'
& $lab test
& $lab search $snapshot $PWD
foreach ($set in 'questions','holdout') {
    & $lab measure $snapshot "tests/fixtures/search/$set.json" "$out/$set.json"
}
$ui = Join-Path $out 'views'
dotnet build tests/DataViews -c Release -p:VawDataLab=true --artifacts-path $ui
& "$ui/bin/DataViews/release/DataViews.exe" $snapshot "$out/screens"
```

For manual inspection, run the separately built
`$ui/bin/Vaw.Setup/release/Vaw.Setup.exe` with `--data-lab $snapshot`.
The standard Setup remains independent of these test paths.

## Follow-up on search quality

On 2026-12-20 run `VAW-05A` compared the Block 4 runner and vocabulary
with `76e91b6` on the same 105 texts and three pointers. The revision
changes glossary coverage, phrase handling, section and title weighting,
and the weight of source authority together. The comparison cannot assign
the gain to one change.

| Queries | Original first | Revised first | Original first five | Revised first five |
| --- | ---: | ---: | ---: | ---: |
| Development, both previous sets | 21/28 | 28/28 | 24/28 | 28/28 |
| [New paraphrases](../tests/fixtures/search/unseen.json) | 6/12 | 6/12 | 7/12 | 9/12 |

The new questions were fixed at `bb0fee0` before evaluation. They cover
six topics in two languages. The skipped-hook topic also appeared earlier.
Both additional top-five matches came from Portuguese. The remaining
misses concern duplicate test files in Portuguese, same-name folders in
English and shared bug ownership in Portuguese. The English folder question
fell from eighth to tenth. Keep human or agent selection among candidates.
First-place reliability has yet to improve on independent queries.

The [contract replay](../tests/DataLab/ContextRun.cs) uses the previously
missed shared-file question. In both languages the rule ranked first.
The reader returned the private-copy rule, required evidence and rationale.
A separate read supplied the integrity caveat. The two reads used 1,475 of
1,600 UTF-8 bytes including citations. Reviewed paragraph selectors bind this
example to a specific source. General answer generation remains untested.
The [regression tests](../tests/DataLab/ContextCases.cs) withheld stale,
revoked and conflicting evidence, a number separated from its unit and
a recovery claim supported only by a scheduled fault. Run
`& $lab retrieve $snapshot tests/fixtures/search/holdout.json` with the
follow-up build. The private dashboard records local text measurements
separately from client usage.

## First migration index

Block 7 started from the [reviewed scope](policies/documentation-search.md#migrate-an-existing-vaw-document)
at `ea18d4f`. The inventory check identified four gaps in the earlier
selection. The two review documents entered as evidence, the planning
history as historical material and the handoff schema as validation.
No source moved. The 114 tracked files under the three roots comprised
111 admitted texts and three controls. That review also recorded three references
with empty bodies. The published inventory has 110 texts and three
references. The historical measurements below describe the earlier corpus.

On 2026-12-20 two clean builds produced identical inventory identities,
source digests, 2,071 passages, anchors, ranges, links and recorded search
results. Both SQLite integrity and foreign key checks passed. The unchanged
refresh parsed zero entries. It still verified the sources. The first
snapshot took 2,363 ms and the second took 2,026 ms, including setup and
the unchanged refresh. T13 run `VAW-07A` keeps the first measurement.

| Same questions | First result | First five |
| --- | ---: | ---: |
| Fixed and earlier independent sets | 28/28 | 28/28 |
| Block 5 paraphrases | 6/12 | 8/12 |

Compared with [Block 5](#follow-up-on-search-quality), the Portuguese
delayed-status question fell from fifth to ninth. Its first result was
the right guide but described the labels. The requested time limit is
in a different section. The other three misses persisted. The questions
and target sections were unchanged. Both independent contract answer
checks passed in English and Portuguese. This run used VAW only. It
establishes a pinned baseline, with no continuous updates to a live store.

## Document workflow rehearsal

On 2026-12-20 the [T17 test](../tests/DocumentWorkflow.Tests.ps1) used
`c8a1c4d` as its source. It copied the 111 admitted texts and the scope
manifest into a disposable Git repository, added the pilot configuration
and kept the three code references as pointers. Each content change had
its own commit. Revoking and partially restoring access left the files
and commit unchanged.

The Portuguese question `stale-chat-pt` asks how long an outdated status can
remain on screen. Adding `painel` and `ainda` to the glossary moved the
reviewed section from ninth to second. The first result was an exercise.
The reader required the selected identity, section and reviewed paragraph
before preparing either update. In revision 1 of
[Check the evidence](bridge-listening.md#check-the-evidence), lines 31–36
give the six-second bound plus refresh delay and the usual four-second
poll interval. The label table alone cannot support that answer.

The earlier 28 queries still ranked first. Of the 12 paraphrases, six
ranked first and nine reached the first five. The remaining misses were
`duplicate-test-files-pt`, `same-folder-name-en` and `shared-bug-pt`.
These are repeat measurements on known questions.

| State | Guide revision | Entries | Texts read | Entries parsed | Incremental ms | Rebuild ms | Profiles with updates |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Before creation | — | 112 | 109 | 112 | 884 | 343 | 0 |
| Create | 1 | 114 | 111 | 2 | 195 | 282 | 2 |
| Unrelated commit | 1 | 114 | 111 | 0 | 113 | 340 | 2 |
| Edit with stale handoff | 2 | 113 | 111 | 1 | 187 | 284 | 0 |
| Update handoff | 2 | 114 | 111 | 1 | 104 | 302 | 2 |
| Move guide and update references | 2 | 114 | 111 | 2 | 173 | 288 | 2 |
| Replace guidance | 3 | 114 | 111 | 2 | 186 | 245 | 2 |
| Revoke scope | — | 0 | 0 | 0 | 99 | 10 | 0 |
| Restore guide access only | 3 | 113 | 110 | 113 | 361 | 254 | 0 |
| Authorize a new handoff | 3 | 114 | 111 | 1 | 113 | 337 | 2 |
| Remove both sources | — | 112 | 109 | 0 | 100 | 325 | 0 |

Each row compares one incremental refresh with a fresh database, in that
order. Times include first-use costs and vary between runs. Reads count
successful source opens during refresh, including rejected handoffs.
Parsing counts entries submitted for passage generation, including empty
references. Search and retrieval perform separate verification reads.
The unrelated commit still required reading and hashing the texts. It
updated all 114 revision pins without rewriting any passages.

The [comparison](../tests/DataLab/WorkflowRun.cs) checked the inventory,
passages, FTS text, notices and ordered top five at every step. The first
successful question took 109 ms to search and 16 ms to retrieve. The
same paragraph reached the evidence field of both complete packets.
Codex and Claude each had a separate next action. The test simulated
explicit retention and reconstructed all eight fields from each smaller
update. No client was launched or contacted.

Revisions 2 and 3 changed the time interval only in the fixture. An
outdated task could not supply an update. A reader retained across access
loss returned no text. Restoring the guide left the previous task excluded
until a new task was authorized. Even the previous grant could not retrieve
deleted evidence. The pilot's trusted caller supplies the current grant
and reviewed hashes. Automatic discovery of access changes remains outside
this test.

To repeat, build the runner and prepare a clean snapshot as described
in [Reproduce the review](#reproduce-the-review). Run
`./tests/DocumentWorkflow.Tests.ps1 -DataLab $lab -Snapshot $snapshot`
from that checkout. The optional measurement callback counts local texts
in memory. Private T13 run `VAW-07C` separates the query, retrieved text
and both recipient updates from the client's partial turn counters.

## Workspace rehearsal

T18 checked whether one local database can serve a shared documentation
scope and individual project scopes without mixing their search results.
The original review used authorized copies. Its paths, registrations,
document fingerprints and source-specific checks remain local.

Before indexing, resolve each registered root and match its repository
and namespace. Compare candidate names with the reviewed catalog, then
verify the selected files. A path in a shared checker can be stale.
Report discrepancies instead of following unverified references. The
[reference checker](../tests/Documentation/Test-WorkspaceReferences.ps1)
reads only the prepared review and distinguishes a tracked destination
from content admitted to the index.

The [workspace runner](../tests/DataLab/WorkspaceRun.cs) compares the
incremental index with a fresh build after an edit, permission withdrawal,
restoration and rollback. It checks that the evidence comes from the
expected revision and that the other namespaces retain their contents.
An interrupted update must leave the previous result intact.

Run the [synthetic workspace test](../tests/Documentation/Workspace.Tests.ps1)
with `-DataLab` pointing to the built DataLab executable. It creates the
input locally. The test exercises the index and access rules independently
of any installed project. A real migration still requires the owner's
review of the source inventory and scope mapping.
