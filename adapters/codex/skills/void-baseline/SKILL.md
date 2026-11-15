---
name: void-baseline
description: Resolve the approved baseline before governed work, admit each development or test workspace, and verify the SDKs actually consumed by operations and their results.
---

# Keep baseline selection and consumption aligned

Read the discovered `void.baseline/1` contract and the project's declared baseline
policy. Use `../project-binding/scripts/baseline.ps1` from this installed package;
do not substitute another checkout's runtime. The policy selects trusted project
inspectors and operations. Product-specific SDK formats remain with those
integrations.

At task entry, after a handoff/resume, and before a governed build, test, launch,
export or promotion, resolve the current generation and inspect actual consumer
state. A remembered path, version label, successful binding or prior report does
not establish that the workspace uses the approved artifacts. Report expected and
observed identities when they differ; do not rewrite a pin or select another SDK
to silence the mismatch.

Admit each checkout, worktree, clone, CI directory or validation attempt separately.
Record its source identity, purpose, selected artifact set and owned mutable
outputs. Normal source development remains possible against pinned dependencies.
A producer change needs a captured candidate SDK and a consumer test of that
candidate; a pass against the old installed SDK cannot qualify the change.
Historical and incompatibility tests must declare their separate context.

Inspect effective configuration and loaded artifacts through the selected
integration. Check cache/toolchain/profile/configuration identity before reusing a
build slot. Preserve conflicting or dirty files. Share immutable verified inputs
when suitable, while keeping mutable concurrent outputs under exclusive ownership.
Requested SDK arguments alone are insufficient evidence. Installed-SDK isolation
acceptance also needs a consumer that cannot fall back to producer/sibling source.

Keep proposed, approved, active, adopted and actually in-use states distinct. A
notification is not adoption, and a zero process exit is not complete acceptance.
Run through the governed operation interface and retain the input/output receipt.
If the active generation changes during a run, attribute that result to its
pinned generation and resolve again before claiming current acceptance.

Approval/promotion requires the owner's authority or a previously authorized
policy naming the exact candidate and evidence. Do not self-approve a successful
build. Applying an already approved declared mechanical transition does not
require repeated approval. Rollback uses a new generation and preserves history.
An old SDK still loaded by an application requires its supported restart/reload;
do not replace live native files or terminate the application to force adoption.

Baseline commands govern their integrated operation boundary. They do not contain
arbitrary shell actions, authorize deletion, grant publication authority, resume a
frozen campaign or migrate project data. Report unintegrated entrypoints and
pending consumer adoption explicitly.
