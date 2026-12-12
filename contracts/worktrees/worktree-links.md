# Project-local worktree links

`void.worktree-links/1` gives each project a `worktrees/codex/` directory and
a `worktrees/claude/` directory. A linked entry opens the files of the original
Git checkout, including uncommitted edits. Windows uses directory junctions.
Other systems use directory symlinks.

| Git-registered location | Entry in the primary project |
| --- | --- |
| `$CODEX_HOME/worktrees/<slot>/<checkout>` | `worktrees/codex/<slot>` |
| `.claude/worktrees/<name>` under the project | `worktrees/claude/<name>` |
| `worktrees/<agent>/<name>` under the project | The existing checkout itself |

The default Codex home is `~/.codex`. The Git worktree inventory determines
repository membership. Both named branches and detached checkouts are supported.
Use the registered path for operations such as VAW handoff and worktree release.

## Enable a repository

Run these commands with PowerShell 7 from the VAW installation. An installed
adapter can also run the commands when its profile selects `worktree-links/1`.

```powershell
./vaw.ps1 worktree-links status -RepositoryPath $project
./vaw.ps1 worktree-links enable -RepositoryPath $project
```

`enable` adds `/worktrees/` to the repository's local Git excludes, links
eligible existing checkouts and installs a repository-local `post-checkout`
hook. A normal `git worktree add` that checks out files triggers the hook.
Both adapters use the same hook at the installation root across package updates.
For a client that skips Git hooks, add the sync command to its worktree setup
script. Codex Desktop runs a local environment's setup script at worktree
creation. The command accepts either the primary checkout or a linked checkout.

```powershell
& '<VAW installation>/vaw.ps1' worktree-links sync -RepositoryPath (Get-Location).Path
```

`sync` also works as a one-time operation. Repeating it reuses matching links.
A conflicting destination is reported for inspection. A custom hook or hooks
directory stays under its existing owner's control. Integrate the sync command
into that setup when needed.

`disable` removes this installation's matching hook and preserves the project
directories and links. A link whose checkout has since closed can be dangling.
The operator can remove the link itself after checking its target. Worktree
release and branch retirement follow their own contracts.

[Git post-checkout hook](https://git-scm.com/docs/githooks#_post_checkout) ·
[Codex local environments](https://developers.openai.com/codex/app/local-environments/)
