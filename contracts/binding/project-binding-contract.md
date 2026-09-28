# Project binding contract

Contract ID: `void.project-binding/1`

A project binding maps one explicitly selected configured Git remote identity
and remote name to one project profile ID and exact revision. Resolution is
local, does not contact the remote host, and never creates or changes a remote.

The target profile must accept the normalized remote identity and all declared
project authority paths must exist within the repository root. A revision
mismatch fails closed until the binding is explicitly updated.

Binding establishes identity, compatibility, and routing only. It grants no
authority to edit source, commit, push, publish, deploy, change visibility, or
contact an external service.
