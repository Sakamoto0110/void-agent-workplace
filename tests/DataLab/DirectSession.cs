using Microsoft.Data.Sqlite;

namespace Vaw.Data;

// Test-only reference for the same statements and parameter sets used by the gateway.
internal sealed class DirectSession(SqliteConnection db) : IWriteSession
{
    public SqliteConnection Db { get; } = db;
    private SqliteTransaction? current;

    public void InTransaction(Action<SqliteTransaction> action)
    {
        using var transaction = Db.BeginTransaction();
        current = transaction;
        try
        {
            action(transaction);
            transaction.Commit();
        }
        finally
        {
            current = null;
        }
    }

    private int Execute(string sql, Dictionary<string, object?> parameters)
    {
        using var command = Db.CreateCommand();
        command.Transaction = current ?? throw new InvalidOperationException("Expected an active transaction.");
        command.CommandText = sql;
        foreach (var (name, value) in parameters)
            command.Parameters.AddWithValue(name, value ?? DBNull.Value);
        return command.ExecuteNonQuery();
    }

    public int Insert(string sql, Dictionary<string, object?> parameters) => Execute(sql, parameters);
    public int Update(string sql, Dictionary<string, object?> parameters) => Execute(sql, parameters);
    public int Delete(string sql, Dictionary<string, object?> parameters) => Execute(sql, parameters);
    public void Dispose() => Db.Dispose();
}
