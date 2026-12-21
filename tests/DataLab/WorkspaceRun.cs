using System.Diagnostics;
using System.Security.Cryptography;
using System.Text.Json;

namespace Vaw.Data;

// The caller resolves the workspace registration and supplies reviewed manifests.
// Only their temporary copies are edited. No links, clients or live stores.
internal static class WorkspaceRun
{
    private const string Marker = "VawWorkspaceEdit";
    private sealed record Member(string Folder, string Revision, string State = "clean", string? Id = null);
    private sealed record Request(string Installation, Member[] Scopes, string Identity, string Query, string Anchor,
        string SectionSha256, string Literal);
    private sealed record Evidence(string Heading, string Path, string Anchor, string Revision, string State,
        string Sha256, string SectionSha256, string Payload);

    internal static void Run(string temp, string sandbox)
    {
        var request = JsonSerializer.Deserialize<Request>(Console.In.ReadToEnd(), SearchScope.Options)!;
        var all = CopyReviewedScopes(temp, sandbox, request.Scopes);
        var member = all.Single(s => s.Sources.Any(d => s.Id + "::" + d.Id == request.Identity));
        var source = member.Sources.Single(d => member.Id + "::" + d.Id == request.Identity);
        if (source.Lifecycle != "current" || source.Kind is not ("doc" or "adr" or "policy" or "contract"))
            throw new InvalidDataException("Select a current Markdown decision.");
        var others = all.Where(s => s != member).ToArray();
        var allowed = all;
        var original = SearchScope.Text(member.Root, source.Path);
        var file = Path.Combine(member.Root, source.Path);
        var section = Passages.Extract(source.Kind, original).Single(p => p.Anchor == request.Anchor);
        if (SearchScope.Hash(section.Text) != request.SectionSha256 || string.IsNullOrWhiteSpace(request.Literal))
            throw new InvalidDataException("The approved section does not match the snapshot.");
        var lines = original.Split('\n');
        int line = Enumerable.Range(section.StartLine - 1, section.EndLine - section.StartLine + 1)
            .Single(i => lines[i].Contains(request.Literal, StringComparison.Ordinal));
        lines[line] += " " + Marker;
        var editedText = string.Join('\n', lines);
        string editedHash = SearchScope.Hash(Passages.Extract(source.Kind, editedText).Single(p => p.Anchor == request.Anchor).Text);

        // Bind the reviewed copies once. Changing the authorized subset must
        // never enlarge or rewrite the set of registered namespaces.
        var definition = new InstanceDefinition("workspace", request.Installation,
            all.Select(s => new ScopeBinding(s.Id, s.Repository, s.Root)).ToArray());
        string directory = Path.Combine(temp, "incremental");
        string instanceId;
        using (var created = DataStore.CreateManaged(directory, definition)) instanceId = created.StoreId;
        using var store = DataStore.OpenManaged(directory, definition);
        if (store.StoreId != instanceId || store.Owner != request.Installation ||
            store.Db.Value("SELECT slots FROM ring_config") != "3")
            throw new InvalidDataException("The managed workspace did not reopen with its original identity and queue.");
        var query = new DocumentQuery(request.Query, Limit: 5);
        var stages = new List<object>();
        Dictionary<string, string>? baseline = null;
        string? siblings = null, baselineResults = null;
        ContextReader? retained = null;

        DocumentHit[] Find(string term, SearchScope[] scopes) => DocumentIndex.Find(store, scopes, new(term)).Hits;
        void AssertHidden(string reason)
        {
            var denial = retained!.Read(["decision"]);
            if (denial.Status != reason || denial.Payload.Length != 0 ||
                Find(request.Identity, allowed).Length != 0 || Find(Marker, allowed).Length != 0 ||
                Find(request.Query, allowed).SelectMany(h => h.AlsoAt.Prepend(h)).Any(h => h.Identity == request.Identity))
                throw new InvalidDataException("A stale or unauthorized decision remained visible.");
        }

        Evidence? Check(string name, string? expectedSection)
        {
            var timer = Stopwatch.StartNew();
            var update = DocumentIndex.Refresh(store, allowed);
            long incrementalMs = timer.ElapsedMilliseconds;
            using var fresh = DataStore.CreateManaged(Path.Combine(temp, "build-" + name), definition);
            timer.Restart();
            var rebuilt = DocumentIndex.Refresh(fresh, allowed, full: true);
            long rebuildMs = timer.ElapsedMilliseconds;
            var projection = Projection(store);
            if (update.Notices.Length != 0 || rebuilt.Notices.Length != 0 ||
                update.Documents != allowed.Sum(s => s.Sources.Length) ||
                !projection.SequenceEqual(Projection(fresh)) ||
                store.Db.Value("SELECT count(*) FROM document_scopes") != all.Length.ToString() ||
                store.Db.Value("PRAGMA integrity_check") != "ok" || store.Db.Value("PRAGMA foreign_key_check") != null)
                throw new InvalidDataException("Workspace projection mismatch at " + name);
            baseline ??= projection;
            foreach (var other in others)
                if (baseline[other.Id] != projection[other.Id])
                    throw new InvalidDataException("Unrelated scope changed at " + name);

            timer.Restart();
            var hits = DocumentIndex.Find(store, allowed, query).Hits;
            long searchMs = timer.ElapsedMilliseconds;
            string ranked = JsonSerializer.Serialize(hits);
            if (ranked != JsonSerializer.Serialize(DocumentIndex.Find(fresh, allowed, query).Hits) ||
                hits.SelectMany(h => h.AlsoAt.Prepend(h)).Any(h => h.Lifecycle != "current" || !allowed.Any(s => s.Id == h.Scope)))
                throw new InvalidDataException("Rank or access mismatch at " + name);
            baselineResults ??= ranked;
            if (name == "rollback" && (!baseline.SequenceEqual(projection) || ranked != baselineResults))
                throw new InvalidDataException("Rollback differs from the original index.");

            int index = Array.FindIndex(hits, h => h.Identity == request.Identity && h.Anchor == request.Anchor);
            Evidence? evidence = null;
            long? retrievalMs = null;
            if (expectedSection != null)
            {
                if (index < 0) throw new InvalidDataException("Missing reviewed section in the first five at " + name);
                // A working-state change may update other pins in this member. All other source digests must match.
                var unchanged = store.Db.Value("""
                    SELECT json_group_array(json_array(identity,digest) ORDER BY identity)
                    FROM doc_inventory WHERE scope=$p0 AND identity<>$p1
                    """, null, member.Id, request.Identity)!;
                siblings ??= unchanged;
                if (siblings != unchanged) throw new InvalidDataException("Sibling content changed at " + name);
                var hit = hits[index];
                retained = new ContextReader(store, () => allowed, hit,
                    [new("decision", request.Anchor, expectedSection, request.Literal)], 4096);
                timer.Restart();
                var result = retained.Read(["decision"]);
                retrievalMs = timer.ElapsedMilliseconds;
                if (!result.Available || !result.Payload.Contains(request.Literal, StringComparison.Ordinal) ||
                    result.Payload.Contains(Marker) != (expectedSection == editedHash))
                    throw new InvalidDataException("Unsupported retrieved evidence at " + name + ": " + result.Status);
                evidence = new(hit.Heading, hit.Path, hit.Anchor, hit.Revision, hit.State,
                    SearchScope.Hash(SearchScope.Text(member.Root, source.Path)), expectedSection, result.Payload);
            }
            else if (index >= 0 || projection.ContainsKey(member.Id))
                throw new InvalidDataException("Revoked member still indexed.");

            stages.Add(new {
                name, update.Documents, update.Passages, update.Parsed, update.Removed, update.Repinned, update.SourceReads,
                fullParsed = rebuilt.Parsed, incrementalMs, rebuildMs, searchMs, retrievalMs, rank = index < 0 ? (int?)null : index + 1
            });
            return evidence;
        }

        var initial = Check("initial", request.SectionSha256)!;
        // A caller cannot transplant the selected scope to a different root,
        // relabel its repository, or add a namespace by naming the owner.
        static void MustReject(Action action)
        {
            try { action(); }
            catch (InvalidDataException) { return; }
            throw new InvalidOperationException("A forbidden document operation succeeded.");
        }
        string? beforeDenials = store.Db.Value("SELECT total_changes()");
        string foreign = all.Any(s => s.Id == request.Installation) ? "unregistered" : request.Installation;
        foreach (var unbound in new[] {
            member with { Id = foreign }, member with { Repository = others[0].Repository },
            member with { Root = others[0].Root }
        })
        {
            allowed = [.. others, unbound];
            MustReject(() => DocumentIndex.Refresh(store, allowed));
            MustReject(() => DocumentIndex.Find(store, allowed, query));
            if (retained!.Read(["decision"]) is not { Status: "unavailable", Payload.Length: 0 })
                throw new InvalidDataException("A retained reader accepted an unbound scope.");
        }
        allowed = all;
        if (beforeDenials != store.Db.Value("SELECT total_changes()") || !retained!.Read(["decision"]).Available)
            throw new InvalidDataException("A denied operation changed the workspace or lost the original binding.");
        using (var router = DataStore.CreateManaged(Path.Combine(temp, "global"), new("global", "global", [])))
        {
            foreach (var selection in new[] { all, Array.Empty<SearchScope>() })
            {
                MustReject(() => DocumentIndex.Refresh(router, selection));
                MustReject(() => DocumentIndex.Find(router, selection, new("")));
            }
            var selectionHit = DocumentIndex.Find(store, all, query).Hits
                .First(h => h.Identity == request.Identity && h.Anchor == request.Anchor);
            var globalReader = new ContextReader(router, () => all, selectionHit,
                [new("decision", request.Anchor, request.SectionSha256, request.Literal)], 4096);
            if (globalReader.Read(["decision"]) is not { Status: "unavailable", Payload.Length: 0 } ||
                router.Db.Value("SELECT 1 FROM sqlite_schema WHERE name GLOB 'doc_*'") != null)
                throw new InvalidDataException("Documentation reached the global router.");
        }
        string? Sample(string scope, string lifecycle) => store.Db.Value("""
            SELECT i.identity FROM doc_inventory i JOIN doc_passage p USING(identity)
            WHERE i.scope=$p0 AND i.lifecycle=$p1 AND p.body <> '' ORDER BY i.identity LIMIT 1
            """, null, scope, lifecycle);
        var visibility = all.Select(s => {
            string? current = Sample(s.Id, "current"), past = Sample(s.Id, "historical");
            if (current != null && (Find(current, [s]) is not [var visible] || visible.Identity != current))
                throw new InvalidDataException("A current document was not visible by default.");
            if (past != null && (Find(past, [s]).Length != 0 ||
                DocumentIndex.Find(store, [s], new(past, Historical: true)).Hits is not [var archived] ||
                archived.Identity != past || archived.Lifecycle != "historical"))
                throw new InvalidDataException("Historical lookup did not respect explicit opt-in.");
            return new { s.Id, current, past };
        }).ToArray();
        string history = visibility.Select(v => v.past).FirstOrDefault(id => id != null)
            ?? throw new InvalidDataException("Select one historical text for the opt-in check.");
        if (Find(history, allowed).Length != 0 ||
            DocumentIndex.Find(store, allowed.Where(s => !history.StartsWith(s.Id + "::", StringComparison.Ordinal)).ToArray(),
                new(history, Historical: true)).Hits.Length != 0)
            throw new InvalidDataException("Historical lookup crossed the workspace selection.");
        var unchanged = DocumentIndex.Refresh(store, allowed);
        if (unchanged is not { Parsed: 0, Removed: 0, Repinned: 0 } || Find(Marker, allowed).Length != 0 ||
            Find(request.Identity, allowed) is not [var exact] || exact.Identity != request.Identity)
            throw new InvalidDataException("Unexpected initial content or repeat refresh.");
        File.WriteAllText(file, editedText);
        AssertHidden("stale");

        // A declaration with no matching heading fails after passage insertion.
        // Check that the attempted writes changed neither rows nor generation.
        var invalid = member with { Sources = member.Sources.Select(d => d == source
            ? d with { Symbol = Marker, Heading = null } : d).ToArray() };
        string? writes = store.Db.Value("SELECT total_changes()");
        var clock = Stopwatch.StartNew();
        try
        {
            DocumentIndex.Refresh(store, [.. others, invalid]);
            throw new InvalidOperationException("An impossible declaration was committed.");
        }
        catch (InvalidDataException ex) when (ex.Message.Contains(Marker)) { }
        long failedRefreshMs = clock.ElapsedMilliseconds;
        if (writes == store.Db.Value("SELECT total_changes()") || !baseline!.SequenceEqual(Projection(store)) ||
            DocumentIndex.Find(store, allowed, query).Generation != unchanged.Generation)
            throw new InvalidDataException("Failed refresh was not rolled back.");
        AssertHidden("stale");
        allowed = all.Select(s => s == member ? s with { State = "modified" } : s).ToArray();
        var edited = Check("edited", editedHash)!;
        if (Find(Marker, allowed) is not [var match] || match.Identity != request.Identity || match.Anchor != request.Anchor ||
            match.AlsoAt.Length != 0 || Find(Marker, others).Length != 0)
            throw new InvalidDataException("The fixture edit escaped the authorized decision.");

        var beforeRevocation = allowed;
        allowed = others;
        AssertHidden("unavailable");
        Check("revoked", null);
        AssertHidden("unavailable");
        allowed = beforeRevocation;
        var restored = Check("restored", editedHash)!;
        if (restored != edited) throw new InvalidDataException("Authorization restored stale evidence.");
        File.WriteAllText(file, original);
        AssertHidden("stale");
        allowed = all;
        var rollback = Check("rollback", request.SectionSha256)!;
        if (rollback != initial || Find(Marker, allowed).Length > 0)
            throw new InvalidDataException("Rollback did not restore the original answer.");

        Console.WriteLine(JsonSerializer.Serialize(new {
            request.Identity, request.Query, history, visibility, initial, edited, restored, rollback, failedRefreshMs, stages,
            owner = store.Owner, bindings = definition.Scopes.Length, globalRejected = true, foreignBindingsRejected = true,
            scopes = all.Select(s => new { s.Id, s.Repository, s.Revision, s.State, documents = s.Sources.Length })
        }, SearchScope.Options));
    }

    private static SearchScope[] CopyReviewedScopes(string temp, string sandbox, Member[] members)
    {
        string source = RecoveryFiles.Folder(sandbox);
        string relative = Path.GetRelativePath(Path.GetTempPath(), source);
        if (!relative.StartsWith("vaw-workspace-", StringComparison.Ordinal) &&
            !new[] { ".local", "research/runs" }.Any(p => source.StartsWith(
                Path.GetFullPath(p) + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase)))
            throw new InvalidDataException("Expected a workspace laboratory snapshot.");
        if (members.Length < 2 || members.DistinctBy(m => m.Folder, StringComparer.OrdinalIgnoreCase).Count() != members.Length)
            throw new InvalidDataException("Expected distinct workspace members.");
        var scopes = members.Select(m => {
            RecoveryFiles.CheckName(m.Folder);
            var scope = SearchScope.LoadWorkspace(Path.Combine(source, m.Folder), m.Revision, m.State);
            if (m.Id != null && m.Id != scope.Id || scope.Sources.Length == 0)
                throw new InvalidDataException("Mismatched or empty workspace scope.");
            return scope;
        }).ToArray();
        if (scopes.DistinctBy(s => s.Id, StringComparer.OrdinalIgnoreCase).Count() != scopes.Length)
            throw new InvalidDataException("Duplicate workspace scope.");
        return scopes.Select((s, n) => {
            string root = Directory.CreateDirectory(Path.Combine(temp, "scope-" + n)).FullName;
            foreach (var entry in s.Sources.Where(e => e.Kind != "pointer"))
            {
                string file = Path.Combine(root, entry.Path);
                string text = SearchScope.Text(s.Root, entry.Path);
                Directory.CreateDirectory(Path.GetDirectoryName(file)!);
                File.WriteAllText(file, text);
            }
            return s with { Root = root };
        }).ToArray();
    }

    // One digest per member covering all inventory, passage and FTS fields.
    // Physical row IDs and refresh generation depend on insertion history.
    private static Dictionary<string, string> Projection(DataStore store)
    {
        using var cmd = store.Db.Cmd("""
            SELECT i.*,p.heading,p.anchor,p.first_line,p.last_line,p.body,p.links,p.symbol,f.heading,f.body,f.symbol
            FROM doc_inventory i LEFT JOIN doc_passage p USING(identity)
            LEFT JOIN doc_search f ON f.rowid=p.id ORDER BY i.scope,i.identity,p.id
            """);
        using var reader = cmd.ExecuteReader();
        using var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
        var digests = new Dictionary<string, string>();
        var row = new object[reader.FieldCount];
        string? previous = null;
        while (reader.Read())
        {
            string scope = reader.GetString(1);
            if (previous != null && previous != scope) digests.Add(previous, Convert.ToHexString(hash.GetHashAndReset()));
            previous = scope;
            reader.GetValues(row);
            hash.AppendData(JsonSerializer.SerializeToUtf8Bytes(row));
        }
        if (previous != null) digests.Add(previous, Convert.ToHexString(hash.GetHashAndReset()));
        return digests;
    }
}
