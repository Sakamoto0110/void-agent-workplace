using System.Text.Json;
using Vaw.Bridge;

if (args.Length < 2)
    throw new ArgumentException("Supply the fixture runtime and action.");

var store = new BridgeStore(args[0]);
object output = args switch
{
    [_, "invite", var scope, var root, var project, var keep] => await InviteAsync(scope, root, project, bool.Parse(keep)),
    [_, "enable", var scope, var root, var enabled] => SetEnabled(scope, root, bool.Parse(enabled)),
    [_, "member", var scope, var root, var project, var enabled] => SetEnabled(scope, root, bool.Parse(enabled), project),
    [_, "list", var scope, var root] => store.List(scope, root),
    [_, "history", var scope, var pair] => store.History(scope, pair),
    [_, "snapshot"] => store.Snapshot(),
    _ => throw new ArgumentException("Unknown fixture action.")
};
Console.WriteLine(JsonSerializer.Serialize(output));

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
