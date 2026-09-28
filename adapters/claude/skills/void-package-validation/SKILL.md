---
name: void-package-validation
description: Verify and install Claude adapter packages with exact capability coverage, contract provenance, and destination integrity.
---

# Verify adapter materialization

Read the package-validation contract. Trace every selected capability to the
Claude-native skill that implements it and to the shared contracts it reads or
writes. Validate the profile-specific additions separately from the platform
package.

Require an explicit destination, reject existing targets, and preserve a package
manifest that another agent can audit. Installation success does not establish
project behavior or runtime evidence.

Read the shared multi-agent record contract before exchanging durable results.
Distinguish the exact `package` provenance payload from the exact `validation`
check payload. Validate incoming records with `Read-VoidAgentRecord` or the
packaged `read-record.ps1` before inspecting evidence, including Codex-produced
records. Write through `New-VoidAgentRecordEnvelope` and `Save-VoidAgentRecord`
in the binding runtime. Reject unknown fields/versions; do not translate aliases
or turn absent checks into passes.
