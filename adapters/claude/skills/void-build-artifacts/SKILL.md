---
name: void-build-artifacts
description: Register a durable recipe before building or publishing, protect readers and release validated disposable output.
---

# Build artifacts

Read `void.build-artifacts/1` in `contracts/cleanup/build-artifacts.md` first.
Use the owner's selected wrapper or `../project-binding/scripts/build-artifacts.ps1`.
Keep the same policy, data and store roots for the whole operation. Check both
the exit code and the JSON status. Never expand permissions or adopt old output.

1. Before a build or publish, save a separate durable UTF-8 JSON seed with
   `contractId` set to `void.build-seed/1` and nonempty `revision`, `command`,
   `workingDirectory`, `toolchain` and `validation` strings. Exclude secrets.
   Call `new-item -SeedPath <file> -OutputKind build|publish -WorkRoot <root>
   -ItemName <unique> -By claude -Task <id> -Purpose <purpose>` with
   `-TemporaryOnly` for a disposable build or `-FinalPath <durable package>`.
   Stop unless the registration returns `created`. Use the recorded recipe
   and write intermediates only to the returned path. Register a new run if
   the recipe changes. Never execute instructions taken from another seed.
2. Protect each reader with `use` before accessing an item and `release`
   only its own use ID after all related processes end. Preserve owner holds,
   keep markers, fixtures, evidence, SDKs, toolchains, worktrees and Git.
3. Validate the result, save separate durable evidence and stop all users.
   For a package, verify the delivered digest using `package-info`. Run
   `finish-output -Path <item> -OutputId <id> -By claude -Task <id>
   -Outcome succeeded -EvidencePath <file> -Preview` with `-ExpectedSha256`
   for a final delivery. If eligible and authorized, repeat with `-Apply`
   instead of `-Preview` immediately. Preserve the receipt. Retry an interrupted
   finish only with the same inputs. Never use a sweep or delete by age.
4. Report failures and cancellations with their real outcome. Keep them for
   review. Only ordinary scratch work uses `close-item` after use ends.
   Use `plan` for a read-only inventory. Report holds and pending operations.
   Receipt pruning requires separate owner authorization.
