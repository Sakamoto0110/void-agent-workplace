namespace Vaw.Data;

public sealed partial class LabBrowser
{
    private static partial LabView Documents(string root, string scope, string filter, CancellationToken token) =>
        WithSnapshot<LabView>(root, scope, token, (db, tx, file, schema, observed) =>
        {
            string[] columns = ["Heading","Path","Location","Text","Type","Revision","State","Authority","Scope",
                "Identity","Lines","Related"];
            const string retention = "Rebuildable index · Snapshot of declared sources";
            string[] sensitive = ["database path","filter","Text","Path","Related","Identity"];
            if (scope != "global")
                return new(scope, "Documents", filter, file, schema, observed, retention, columns, [], sensitive,
                    "No sources approved here. The VAW pilot belongs to the global store.");
            string folder = RecoveryFiles.Folder(Path.Combine(root, "sources", "vaw"));
            string revision = SearchScope.Text(folder, "revision.txt").Trim();
            var source = SearchScope.Load(folder, revision, "clean");
            if (source.Id != "vaw" || source.Repository != "VAW")
                throw new InvalidDataException("Expected the isolated VAW documentation scope.");
            bool browse = string.IsNullOrWhiteSpace(filter);
            var result = DocumentIndex.Find(db, tx, [source], new(filter, Limit: browse ? 50 : 12), token);
            string[][] rows = result.Hits.Select(h => new[] {
                h.Heading, h.Path, h.Anchor, h.Kind == "pointer" ? "Reference only. Content was not collected." : h.Text,
                h.Kind, h.Revision, h.State + " · " + h.Lifecycle, h.Authority, h.Scope, h.Identity,
                h.StartLine == 0 ? "" : $"{h.StartLine}–{h.EndLine}",
                string.Join("\n", h.Links.Concat(h.AlsoAt.Select(d => d.Identity + " " + d.Path + "#" + d.Anchor)))
            }).ToArray();
            string detail = result.Notices.Length > 0 ? string.Join(" · ", result.Notices.Take(3))
                : browse ? "Showing up to 50 sources. Search to find a section." : "Up to 12 results.";
            return new(scope, "Documents", filter, file, schema, observed, retention, columns, rows, sensitive,
                $"VAW · Generation {result.Generation} · {detail}");
        });
}
