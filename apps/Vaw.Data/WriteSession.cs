using Microsoft.Data.Sqlite;
using NekoLib.Data;
using NekoLib.Data.Connection;
using NekoLib.Data.Gateway;
using NekoLib.Data.Query;

namespace Vaw.Data;

// Own one configured SQLite connection per store or segment. The test assembly
// supplies a direct ADO.NET implementation for the paired comparison only.
internal interface IWriteSession : IDisposable
{
    SqliteConnection Db { get; }
    void InTransaction(Action<SqliteTransaction> action);
    int Insert(string sql, Dictionary<string, object?> parameters);
    int Update(string sql, Dictionary<string, object?> parameters);
    int Delete(string sql, Dictionary<string, object?> parameters);
}

internal sealed class NekoSession : IWriteSession
{
    private readonly QueryExecutionContext context;
    private readonly DatabaseGateway gateway;
    private readonly DbSession session;
    public SqliteConnection Db => (SqliteConnection)session.Connection;

    internal NekoSession(SqliteConnection db)
    {
        context = new QueryExecutionContext(new DbConnectionAbstractFactory<SqliteConnection>(db.ConnectionString),
            new SqliteQueryTranslator());
        gateway = new DatabaseGateway(context);
        session = new DbSession(db);
    }

    public void InTransaction(Action<SqliteTransaction> action)
    {
        session.BeginTransaction();
        try
        {
            action((SqliteTransaction)session.Transaction!);
            session.Commit();
        }
        catch
        {
            session.Rollback();
            throw;
        }
    }

    // The ring holds a thread-affine mutex. Complete SQLite calls on this
    // synchronous worker before returning control to the queue.
    public int Insert(string sql, Dictionary<string, object?> parameters) =>
        gateway.Insert(sql, parameters, session).GetAwaiter().GetResult();
    public int Update(string sql, Dictionary<string, object?> parameters) =>
        gateway.Update(sql, parameters, session).GetAwaiter().GetResult();
    public int Delete(string sql, Dictionary<string, object?> parameters) =>
        gateway.Delete(sql, parameters, session).GetAwaiter().GetResult();

    public void Dispose()
    {
        try { session.Dispose(); }
        finally { context.Dispose(); }
    }
}
