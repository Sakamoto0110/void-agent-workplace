---
name: void-changelog
description: Prepare a GitHub changelog from reviewed Git and documentation evidence. Keep a short public summary, grouped changes and a separate private record.
---

# Draft release notes

Read `void.changelog/1` in `contracts/changelog/changelog-contract.md` and
its adjacent template in the bundled runtime. Use PowerShell 7.3 or later
with `../project-binding/scripts/changelog.ps1` relative to this skill.

1. Establish the product, components and range. Run `history -Repository
   <root> -From <published-base> -To <target>` separately for each repository.
   Omit the base only for complete history. Treat Git text as private data.
2. Confirm each effect against the revision's guides, decisions or implementation.
   Search the authorized local index if available and check the underlying
   revision. Reconcile reversals and merges. Never infer release status from
   the highest version or a successful build.
3. Prepare private manifest and copy files. Combine work on the same effect
   across repositories. Record internal changes and reversals separately.
   Write the summary last. Keep hashes, links and task names out of public prose.
4. Run `draft -Manifest <manifest> -Copy <copy> -Build <id> -Repositories
   <root-map>` in PowerShell. Compare `-View Internal` and `-View Evidence`
   with the source records. Save approved destinations separately and check
   the public bytes with `-CheckPath`. Report any unverified range.
5. Only reproduce an existing release with `published` from an independently
   reviewed receipt and pins. Never replace mismatched pins to make a check pass.

Keep private inputs and traces outside public output. Never publish, update
a release, stage changes or edit the tracked planning log as part of drafting.
