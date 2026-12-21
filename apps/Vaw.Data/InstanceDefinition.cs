namespace Vaw.Data;

public sealed record ScopeBinding(string Id, string Repository, string Root);
public sealed record InstallationRoute(string Id, string Kind, string? ParentId, string GovernanceId);

public sealed record InstanceDefinition(string Kind, string Id, ScopeBinding[] Scopes)
{
    // Routes are a machine-local projection. Only the local store knows repository paths.
    public InstallationRoute[] Routes { get; init; } = [];
    public string? BridgeId { get; init; }
    public int Slots => Kind == "global" ? 5 : 3;
    internal string? Owner => Kind == "global" ? null : Id;

    internal InstanceDefinition Checked()
    {
        DataStore.CheckId(Id);
        if (Kind is not ("global" or "workspace" or "project") ||
            (Kind == "global") != Id.Equals("global", StringComparison.OrdinalIgnoreCase) ||
            (Kind == "global" && (Id != "global" || Scopes.Length != 0)) ||
            (BridgeId != null && (Kind == "global" || !Guid.TryParseExact(BridgeId, "D", out var bridge) ||
                bridge == Guid.Empty)) ||
            (Kind != "global" && Routes.Length != 0) ||
            (Kind == "project" && Scopes.Length > 1))
            throw new InvalidDataException("Invalid instance kind or ownership.");
        var keys = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var roots = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var bindings = new List<ScopeBinding>();
        foreach (var scope in Scopes)
        {
            DataStore.CheckId(scope.Id);
            DataStore.CheckId(scope.Repository);
            string root = RecoveryFiles.Folder(scope.Root);
            if (!keys.Add(scope.Id) || !roots.Add(root))
                throw new InvalidDataException("Ambiguous document binding.");
            bindings.Add(scope with { Root = root });
        }
        var ids = new HashSet<string>(StringComparer.OrdinalIgnoreCase) { "global" };
        var identities = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var workspaces = Routes.Where(r => r.Kind == "workspace").Select(r => r.Id).ToHashSet(StringComparer.Ordinal);
        foreach (var route in Routes)
        {
            DataStore.CheckId(route.Id);
            DataStore.CheckId(route.GovernanceId);
            if (!ids.Add(route.Id) || !identities.Add(route.GovernanceId) || route.Kind is not ("project" or "workspace") ||
                route.ParentId != null && (route.Kind != "project" || !workspaces.Contains(route.ParentId)))
                throw new InvalidDataException("Invalid or duplicate installation route.");
        }
        return this with { Scopes = [.. bindings.OrderBy(s => s.Id, StringComparer.Ordinal)],
            Routes = [.. Routes.OrderBy(r => r.Id, StringComparer.Ordinal)] };
    }
}
