using System.Text.Json;
using Vaw.Bridge;

if (args.Length < 2)
    throw new ArgumentException("Supply the fixture runtime and action.");

var store = new BridgeStore(args[0]);
if (args.Length >= 4 && args[1] is "enable" or "invite" or "workspace-invite" or "member" or "list" or "desktop-probe")
    store = store.ForScope(args[2], args[3]);
object output = args switch
{
    [_, "invite", var scope, var root, var project, var keep] => await InviteAsync(scope, root, project, bool.Parse(keep)),
    [_, "workspace-invite", var scope, var root, .. var projects] => await WorkspaceInviteAsync(scope, root, projects),
    [_, "linked-projects"] => store.LinkedProjects().Select(link => link.Project).ToArray(),
    [_, "enable", var scope, var root, var enabled] => SetEnabled(scope, root, bool.Parse(enabled)),
    [_, "member", var scope, var root, var project, var enabled] => SetEnabled(scope, root, bool.Parse(enabled), project),
    [_, "list", var scope, var root] => store.List(scope, root),
    [_, "close", var scope, var pair] => Close(scope, pair),
    [_, "history", var scope, var pair] => store.History(scope, pair),
    [_, "desktop-probe", var scope, var root, var pair, var session, var chat] =>
        store.QueueDesktopProbe(scope, root, pair, new DesktopLink(session, Guid.Parse(chat))),
    [_, "desktop-probe", var scope, var root, var pair] => store.QueueDesktopProbe(scope, root, pair),
    [_, "desktop-collect", var scope, var pair] => Collect(scope, pair),
    [_, "snapshot"] => store.Snapshot(),
    _ => throw new ArgumentException("Unknown fixture action.")
};
Console.WriteLine(JsonSerializer.Serialize(output));

async Task<object> WorkspaceInviteAsync(string scope, string root, string[] projects)
{
    try { return await store.CreateWorkspacePairAsync(scope, root, projects, false, 30); }
    catch (Exception e) when (e is InvalidOperationException or ArgumentException)
    {
        return new { Denied = e.Message };
    }
}

async Task<Invitation> InviteAsync(string scope, string root, string project, bool keep)
{
    store.SetEnabled(scope, root, true);
    return await store.CreatePairAsync(scope, root, project, keep, 30);
}

bool SetEnabled(string scope, string root, bool enabled, string? project = null)
{
    store.SetEnabled(scope, root, enabled, project);
    return store.IsEnabled(scope, root, project);
}

object Collect(string scope, string pair)
{
    store.CollectDesktopReplies(scope, pair);
    return store.History(scope, pair);
}

bool Close(string scope, string pair)
{
    store.Revoke(scope, pair);
    return true;
}
