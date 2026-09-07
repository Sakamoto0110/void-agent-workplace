# Architecture

## Boundary

Void Agent Workplace owns agent procedures, profile loading, adapter
integration, and local project bindings. A target project owns its source,
technical documentation, product direction, promoted work, and validation
commands.

An external profile may route to those project-owned sources. It must not
become the sole authority for product facts.

## Project identity

A binding requires a Git repository and an explicitly selected configured
remote. Filesystem paths are not an identity fallback.

Remote identities:

- treat equivalent HTTPS and SSH addresses as the same repository;
- omit credentials, URI query strings, and fragments;
- preserve non-default ports;
- support hosted, self-hosted, and local bare repositories; and
- are resolved entirely from local Git configuration without network access.

If no remote exists, binding stops with `remote_required`. The integration
layer asks the user for a remote name and address. It must not assume GitHub or
run `git remote add` without explicit authorization.

## Local binding

The machine-local registry maps a remote identity and remote name to a profile
ID and exact profile revision. It does not store the checkout path or raw remote
URL. Consequently, ordinary clones and worktrees can resolve the same profile
without adding files to the target repository.

Profile changes are not adopted silently. The binding must be updated before a
different profile revision becomes active.

## Layers

1. `VoidAgent.Binding` performs deterministic Git and configuration work.
2. `project-binding` interprets resolver outcomes and preserves authorization
   boundaries.
3. Tool adapters expose the shared binding behavior to Codex, Claude, or other
   agents.
4. Project profiles contain project-specific routing and procedure data.

Tool adapters may differ in invocation syntax, but they consume the same local
binding and project profile.

## Trust boundary

A profile can influence agent decisions and may eventually reference scripts.
Bindings therefore pin a profile revision and validate the current remote
against the profile's accepted identities. Resolving a profile grants no new
authority to change source, configure remotes, commit, push, publish, or contact
external services.
