namespace HostedTests;

internal static class Assert
{
    public static int Checks { get; private set; }
    public static string Scratch(string label)
    {
        if (!Vaw.Deployment.Wire.IsId(label.ToLowerInvariant())) throw new ArgumentException("Invalid test label.");
        return Directory.CreateDirectory(Path.GetFullPath(label + "-" + Guid.NewGuid().ToString("N"))).FullName;
    }
    public static void That(bool condition, string reason)
    {
        Checks++;
        if (!condition) throw new Exception(reason);
    }

    public static T Reject<T>(Action action) where T : Exception
    {
        Checks++;
        try { action(); }
        catch (T expected) { return expected; }
        throw new Exception("Expected " + typeof(T).Name);
    }
}
