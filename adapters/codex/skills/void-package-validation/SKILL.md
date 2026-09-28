---
name: void-package-validation
description: Materialize and validate Void adapter packages from pinned capabilities, native skills, shared contracts, and a project profile.
---

# Package and validate adapters

Read the package-validation contract. Resolve the target profile and exact
capability versions, select Codex-native skills, validate all referenced
contracts and schemas, and preflight the complete destination before exposing
files.

Use an isolated destination unless the user explicitly requests installation
into a personal root. Refuse collisions and report contract, package, profile,
and integration evidence separately.

Before persisting or consuming validation/package handoffs, read the shared
multi-agent record contract and its complete schemas. Use the exact `validation`
payload for checks and `package` payload for manifest provenance; do not invent
summary aliases. Construct with `New-VoidAgentRecordEnvelope`, persist with
`Save-VoidAgentRecord`, and read other agents' records with `Read-VoidAgentRecord`
or `read-record.ps1`. These are packaged with the binding runtime. Schema
acceptance does not replace inspection of referenced evidence.
