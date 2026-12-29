namespace Vaw.Data;

public sealed record ScopeBinding(string Id, string Repository, string Root);
public sealed record InstallationRoute(string Id, string Kind, string? ParentId, string GovernanceId);

public sealed record InstanceDefinition(string Kind, string Id, ScopeBinding[] Scopes)
{
    // Routes are a machine-local projection. Only the local store knows repository paths.
    public InstallationRoute[] Routes { get; init; } = [];
    public string? BridgeId { get; init; }
    // Candidate roots from the installation registry, never from a review.
    // They do not participate in the immutable owner or ring slot bindings.
    public ScopeBinding[] WorkspaceDocuments { get; init; } = [];
    public ScopeBinding[] ProjectDocuments { get; init; } = [];
    internal ScopeBinding[] ProjectionRoots => ProjectDocuments.Length > 0 ? ProjectDocuments : WorkspaceDocuments;
    [System.Text.Json.Serialization.JsonIgnore]
    public ScopeBinding[] DocumentRoots => ProjectionRoots.Length == 0 ? Scopes : ProjectionRoots;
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
        bool workspacePack = WorkspaceDocuments.Length != 0;
        bool projectPack = ProjectDocuments.Length != 0;
        if (workspacePack && (Scopes.Length != 0 || Kind != "workspace" || WorkspaceDocuments.Length < 2))
            throw new InvalidDataException("A root documentation pack requires an unbound workspace and its members.");
        if (projectPack && (Scopes.Length != 0 || Kind != "project" || ProjectDocuments.Length != 1))
            throw new InvalidDataException("A standalone pack requires one unbound project.");
        foreach (var scope in DocumentRoots)
        {
            DataStore.CheckId(scope.Id);
            DataStore.CheckId(scope.Repository);
            string root = RecoveryFiles.Folder(scope.Root);
            if (!keys.Add(scope.Id) || !roots.Add(root))
                throw new InvalidDataException("Ambiguous document binding.");
            bindings.Add(scope with { Root = root });
        }
        if (workspacePack || projectPack)
        {
            var owner = bindings[0].Root;
            if (bindings.Any(b => b.Repository != Path.GetFileName(b.Root)) ||
                bindings.Skip(1).Any(b => !StringComparer.OrdinalIgnoreCase.Equals(Path.GetDirectoryName(b.Root), owner)))
                throw new InvalidDataException("Expected registered repository names, root and direct members only.");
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
        return this with { Scopes = workspacePack || projectPack ? [] : [.. bindings.OrderBy(s => s.Id, StringComparer.Ordinal)],
            WorkspaceDocuments = workspacePack ? [.. bindings] : [],
            ProjectDocuments = projectPack ? [.. bindings] : [],
            Routes = [.. Routes.OrderBy(r => r.Id, StringComparer.Ordinal)] };
    }
}
