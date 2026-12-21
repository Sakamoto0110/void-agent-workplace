using System.Security.Cryptography;
using System.Text.Json;
using Microsoft.Data.Sqlite;

namespace Vaw.Data;

public static class CatalogCases
{
    private sealed class FixedClock : TimeProvider
    {
        public override DateTimeOffset GetUtcNow() => DateTimeOffset.FromUnixTimeMilliseconds(1_800_000_000_000);
    }

    public static void Run(string tempDir)
    {
        string root = Directory.CreateDirectory(Path.Combine(tempDir, "catalog-fixture")).FullName;
        string runtime = Path.Combine(root, "runtime");
        string suite = Path.Combine(root, "suite");
        string project = Path.Combine(root, "standalone");
        string state = Path.Combine(project, ".governance", "state");
        string workspace = Path.Combine(suite, ".governance", "state");
        string edition = "team-0.17.0.0-r2-0123456789ab";
        string member = Path.Combine(runtime, "installations", "deployments", edition, "packages", "editor", "codex");
        string separate = Path.Combine(state, "packages", "claude");
        const string teamId = "123456789abcdef0123456789abcdef0";
        const string projectId = "abcdef0123456789abcdef0123456789";
        const string version = "0.17.0.0";
        string revision = new('c', 40);

        static void Check(bool valid, [System.Runtime.CompilerServices.CallerArgumentExpression(nameof(valid))] string? label = null)
        {
            if (!valid) throw new InvalidOperationException("Catalog check failed: " + label);
        }
        static string Write(string path, object data)
        {
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            File.WriteAllText(path, data is string text ? text : JsonSerializer.Serialize(data));
            return path;
        }
        string Activation(string package) => Write(Path.Combine(workspace, "activation.json"), new {
            schemaVersion = 1, type = "workspace", id = "suite", workplacePath = suite, infrastructureRoot = runtime,
            platformVersion = version, artifactEdition = edition, packages = new[] { package }
        });
        var suiteActivation = Activation(member);
        var projectActivation = Write(Path.Combine(state, "activation.json"), new {
            schemaVersion = 1, type = "project", id = "sample", kind = "locator",
            projectPath = project, infrastructureRoot = runtime
        });
        string Register(bool paused) => Write(Path.Combine(runtime, "registry", "activations.json"), new {
            schemaVersion = 1, activations = new {
                suite = new { type = "workspace", governanceId = teamId, activationPath = suiteActivation, paused },
                sample = new { type = "project", governanceId = projectId, activationPath = projectActivation },
                removed = new { type = "project", deleted = true }
            }
        });
        Register(false);
        string Origin(string identity) => Write(Path.Combine(workspace, "governance-origin.json"),
            new { id = "suite", governanceId = identity });
        Origin(teamId);
        Write(Path.Combine(state, "governance-origin.json"), new { id = "sample", governanceId = projectId });
        Write(Path.Combine(state, "project-setup.json"), new {
            status = "completed", profileId = "sample", profileRevision = "2", remoteIdentity = "PRIVATE",
            adapters = new { claude = new { destinationRoot = separate, status = "validated" } }
        });
        var capability = new { id = "documentation-tracking", version = "1" };
        string contract = Write(Path.Combine(runtime, "contracts", "tracking.md"), "Tracking");
        string registry = Write(Path.Combine(runtime, "capabilities", "registry.json"), new {
            schemaVersion = 1, capabilities = new[] { new {
                capability.id, capability.version, contractPaths = new[] { "contracts/tracking.md" },
                schemaPaths = Array.Empty<string>(), contractIds = new[] { "void.tracking/1" }
            } }
        });
        string Skill(string agent, string path = "skills/void-documentation") =>
            Write(Path.Combine(runtime, "adapters", agent, "manifest.json"), new {
                schemaVersion = 1, agentId = agent, skills = new[] { new {
                    id = "void-documentation", declaredName = "void-documentation", path,
                    capabilities = new[] { capability }, readContracts = new[] { "void.tracking/1" },
                    writeContracts = Array.Empty<string>()
                } }
            });
        foreach (string agent in new[] { "codex", "claude" })
        {
            Skill(agent);
            Write(Path.Combine(runtime, "adapters", agent, "skills", "void-documentation", "SKILL.md"), "PRIVATE");
        }
        string Package(string path, string profile, string agent, string profileRevision = "2") =>
            Write(Path.Combine(path, "void-package.json"), new {
                schemaVersion = 1, platformVersion = version, agentId = agent, profileId = profile, profileRevision,
                capabilities = new[] { capability }, skills = new[] { "void-documentation" },
                contracts = new[] { "void.tracking/1" }
            });
        string selected = Package(member, "editor", "codex");
        string standalone = Package(separate, "sample", "claude");
        Package(Path.Combine(state, "packages-before-upgrade", "claude"), "sample", "claude");
        string authorization = Write(Path.Combine(suite, ".governance", "AUTHORIZATIONS.md"), "PRIVATE approval");

        string report = Directory.CreateDirectory(Path.Combine(root, "review-fixture")).FullName;
        File.WriteAllText(Path.Combine(report, "metrics.js"), """
            document.currentScript.snapshot = {"version":1,"run":"synthetic","observed":"2025-01-01T00:00:00Z",
              "tokenizer":"","original":{"source":"Unavailable"},"prepared":{"source":"Unavailable"},
              "output":{"source":"Unavailable"},"turns":[{"id":"t1","client":"Offline","model":"",
              "revision":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","observed":1735689600000,
              "usage":null,"requests":[]}],"steps":[]};
            """);
        BlockThree.Run(Path.Combine(root, "rehearsal"), runtime, report, revision);

        using var local = new DataStore(Path.Combine(root, "local"), projectId);
        try
        {
            Catalogs.Rebuild(local, runtime, revision);
            throw new InvalidOperationException("A local store accepted the runtime catalog.");
        }
        catch (InvalidDataException) { Check(local.Count() == 0); }

        using var store = new DataStore(Path.Combine(root, "global"), time: new FixedClock());
        DomainCases.Run(item => store.Write([item]), store.Db);
        long initial = store.Count();
        CatalogReport Scan() => Catalogs.Rebuild(store, runtime, revision);
        void Reject()
        {
            long count = store.Count();
            try { Scan(); }
            catch (Exception e) when (e is InvalidDataException or SqliteException)
            {
                Check(store.Count() == count);
                return;
            }
            throw new InvalidOperationException("Unsafe or incomplete catalog update succeeded.");
        }

        Check(Scan() == new CatalogReport(2, 1, 2, 2, 7, 0, 0));
        Check(Scan().Written == 0 && store.Count() == initial + 7);
        Check(store.Db.Value("SELECT installation FROM catalog_current WHERE name='editor.codex'") == teamId);
        Check(store.Db.Value("SELECT installation FROM catalog_current WHERE name='sample.claude'") == projectId);
        Check(store.Db.Value("SELECT hash FROM catalog_current WHERE name='sample.claude'") ==
            Convert.ToHexStringLower(SHA256.HashData(File.ReadAllBytes(standalone))));

        Register(true);
        Package(member, "editor", "codex", "3");
        Write(contract, "Tracking revision");
        File.Delete(Path.Combine(runtime, "adapters", "codex", "skills", "void-documentation", "SKILL.md"));
        store.Db.Exec("""
            CREATE TRIGGER fail_package BEFORE INSERT ON catalog_observations
            WHEN NEW.type='package' BEGIN SELECT RAISE(ABORT,'Injected failure'); END;
            """);
        Reject();
        store.Db.Exec("DROP TRIGGER fail_package");
        Check(Scan() == new CatalogReport(2, 1, 1, 2, 4, 3, 1));
        Check(Scan().Written == 0);
        Check(store.Db.Value("""
            SELECT count(*) FROM catalog_current WHERE event_id GLOB 'catalog-source-*'
                AND source_state='changed' AND type IN ('installation','package','capability')
            """) == "3");
        File.Delete(selected);
        File.Delete(standalone);
        Check(Scan() == new CatalogReport(2, 1, 1, 0, 2, 0, 3));
        Check(Scan().Written == 0);
        Package(member, "editor", "codex");
        Package(separate, "sample", "claude");
        Check(Scan() == new CatalogReport(2, 1, 1, 2, 2, 0, 1));
        File.AppendAllText(standalone, Environment.NewLine);
        Check(Scan() == new CatalogReport(2, 1, 1, 2, 1, 1, 1));
        File.WriteAllText(selected, File.ReadAllText(selected).Replace(version, "0.16.0.0"));
        Reject();
        Package(member, "editor", "codex");

        Origin(projectId);
        Reject();
        Origin(teamId);
        Activation(separate);
        Reject();
        Activation(member);
        Skill("claude", "skills/../../outside");
        Reject();
        Skill("claude");
        Check(Scan().Written == 0);
        File.Delete(projectActivation);
        File.Delete(registry);
        Check(Scan() == new CatalogReport(1, 0, 1, 1, 3, 0, 4, 1));
        Check(Scan().Written == 0);
        Check(File.ReadAllText(authorization) == "PRIVATE approval");
        Check(store.Db.Value("""
            SELECT count(*) FROM catalog_current WHERE source LIKE '%PRIVATE%' OR name LIKE '%PRIVATE%'
                OR source LIKE '%:%' OR source LIKE '%packages-before-upgrade%'
            """) == "0");
        Check(store.Db.Value("SELECT count(*) FROM catalog_current WHERE name='sample' AND installation='team'") == "4");
        Check(store.Db.Value("""
            SELECT count(DISTINCT outcome) FROM validation_history
                WHERE plan='plan-1' AND seed=42 AND fault_schedule='lock-before-commit'
            """) == "2");
        Check(store.Db.Value("PRAGMA integrity_check") == "ok");
    }
}
