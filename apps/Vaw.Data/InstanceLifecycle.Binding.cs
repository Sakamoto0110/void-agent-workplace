using System.Security.Cryptography;
using System.Text.Json;
using Microsoft.Data.Sqlite;

namespace Vaw.Data;

public sealed partial class DataStore
{
    // An empty queue has no envelopes to identify the owner when main.sqlite
    // is damaged. Each segment carries its own immutable instance binding.
    // Global routing changes never change the identity of the router itself.
    private static string BufferBinding(InstanceDefinition spec, string storeId, int slot) =>
        Convert.ToHexString(SHA256.HashData(JsonSerializer.SerializeToUtf8Bytes(new {
            spec.Kind, spec.Id, storeId, slot,
            scopes = spec.Scopes.Select(s => new { s.Id, s.Repository, root = s.Root.ToUpperInvariant() })
        })));

    // Only fresh stores and private legacy upgrade copies receive a binding.
    // A repair must never replace identity data.
    private static void BindBuffers(string folder, InstanceDefinition spec, string storeId)
    {
        for (int i = 0; i < spec.Slots; i++)
        {
            using var slot = Sql.Open(Path.Combine(folder, "buffers", $"b{i + 1}.sqlite"), false);
            using var tx = slot.BeginTransaction();
            WriteRing.Inspect(slot, tx, storeId, i, spec.Slots, Items, Bytes, spec.Owner);
            slot.Exec("""
                CREATE TABLE instance_binding(singleton INTEGER PRIMARY KEY CHECK(singleton=1),
                    digest TEXT NOT NULL CHECK(length(digest)=64)) STRICT;
                INSERT INTO instance_binding VALUES(1,$p0);
                """, tx, BufferBinding(spec, storeId, i));
            tx.Commit();
        }
    }

    internal static void VerifyBufferBinding(SqliteConnection slot, InstanceDefinition spec, string storeId, int i)
    {
        if (slot.Value("PRAGMA user_version") != "1" ||
            slot.Value("SELECT digest FROM instance_binding WHERE singleton=1") != BufferBinding(spec, storeId, i))
            throw new InvalidDataException("Wrong buffer schema or installation identity.");
    }

    internal static WriteRing.Generation InspectManagedBuffer(SqliteConnection slot, InstanceDefinition spec,
        string storeId, int i)
    {
        VerifyBufferBinding(slot, spec, storeId, i);
        return WriteRing.Inspect(slot, null, storeId, i, spec.Slots, Items, Bytes, spec.Owner);
    }
}
