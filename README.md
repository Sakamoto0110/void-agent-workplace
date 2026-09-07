# Void Agent Workplace

Void Agent Workplace binds local agent tooling to project-specific profiles
without storing agent configuration in the target project.

The project uses an explicitly configured Git remote as the project identity.
Bindings stay outside the target repository, profile revisions are pinned, and
resolution does not contact the remote host.

## Current scope

The binding and read-only profile foundation provides:

- normalized Git remote identities across HTTPS and SSH forms;
- an explicit machine-local binding registry;
- a versioned project-profile contract;
- compatibility checks for project-owned authority paths;
- read-only boundary routing through project-owned manifests and references;
- deterministic binding registration and resolution scripts;
- a generic `project-binding` skill;
- installable Codex and Claude profile adapters; and
- the first profile, `nekolib`, as an extraction and validation case.

It does not install into personal Codex or Claude directories by default,
modify NekoLib, create a remote repository, or publish anything.

## Binding model

```text
Git repository
    -> configured remote
    -> local binding registry
    -> pinned external profile
    -> tool-specific adapter
```

The default local registry is:

- Windows: `%LOCALAPPDATA%\VoidAgentWorkplace\bindings.json`
- other systems: `$XDG_CONFIG_HOME/void-agent-workplace/bindings.json`,
  falling back to `~/.config/void-agent-workplace/bindings.json`

Register and resolve a project:

```powershell
.\scripts\register-project-binding.ps1 `
    -RepositoryPath C:\path\to\NekoLib `
    -RemoteName origin `
    -ProfileId nekolib `
    -ProfileRevision 4

.\scripts\resolve-project-binding.ps1 -RepositoryPath C:\path\to\NekoLib
```

Registration never creates or changes a Git remote. If the repository has no
remote, the caller must ask the user to configure one first.

Install an adapter only into an explicit destination:

```powershell
.\scripts\install-profile-adapter.ps1 `
    -RepositoryPath C:\path\to\NekoLib `
    -Adapter codex `
    -DestinationRoot C:\path\to\isolated-skills
```

The installer includes `project-binding`, preflights every destination, refuses
to overwrite existing skills, and stages files before exposing them.

## Repository layout

```text
docs/                    Architecture and extraction decisions
adapters/                Shared adapter packaging inputs
profiles/                Versioned project-specific data
schemas/                 Binding and profile formats
scripts/                 User-facing commands
skills/project-binding/  Generic agent workflow
src/VoidAgent.Binding/   Deterministic binding implementation
src/VoidAgent.Adapters/  Adapter validation and installation
tests/                   Network-free executable checks
```

Run the current validation with:

```powershell
.\tests\Binding.Tests.ps1
.\tests\Adapter.Tests.ps1 -RepositoryPath C:\path\to\NekoLib
.\tests\NekoLibDecoupling.Tests.ps1 -RepositoryPath C:\path\to\NekoLib
```
