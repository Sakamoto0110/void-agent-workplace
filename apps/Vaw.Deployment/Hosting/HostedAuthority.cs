using System.Text;

namespace Vaw.Deployment;

// This is an installation-side decision. It is never a field in a recipe, policy or request.
public sealed record HostedDeploymentApproval(string RuntimeRoot, string Scope,
    string RequestSha256, string BindingSha256);

public interface IHostedDeploymentInstallation : IDeploymentInstallation
{
    // Return null on revocation. Guard must also authorize the specific action.
    HostedDeploymentApproval? DeploymentApproval { get; }
}

internal sealed class HostedAuthority
{
    const string Header = "VAW deployment/1\nreleased\n54dd185229fc3960d0c48ff65e359c1e662421c5\n";
    static readonly UTF8Encoding Utf8 = new(false, true);
    static readonly StringComparison Paths = OperatingSystem.IsWindows()
        ? StringComparison.OrdinalIgnoreCase : StringComparison.Ordinal;

    readonly Store files;
    readonly Policy policy;
    readonly Request request;
    readonly IHostedDeploymentInstallation host;
    readonly HostedDeploymentApproval expected;
    readonly string bindingPath;
    string? action;

    internal HostedAuthority(Store files, Policy policy, Request request, IHostedDeploymentInstallation host,
        string approvedBindingSha256, string? cliGovernance = null)
    {
        this.files = files;
        this.policy = policy;
        this.request = request;
        this.host = host;
        bindingPath = cliGovernance == null ? GitHubBinding.RecipePath : DeploymentWorker.CliBindingPath(cliGovernance);
        expected = new(host.DeploymentApproval?.RuntimeRoot ?? "", policy.Scope, Wire.Hash(request),
            approvedBindingSha256);
    }

    // Validate every component on every check. An absent freeze alone grants nothing.
    internal static bool Released(string root)
    {
        try
        {
            if (string.IsNullOrWhiteSpace(root) || !Path.IsPathFullyQualified(root) ||
                root.StartsWith(@"\\", StringComparison.Ordinal) || root.StartsWith("//", StringComparison.Ordinal) ||
                Path.EndsInDirectorySeparator(root) || !root.Equals(Path.GetFullPath(root), Paths) ||
                root.Any(char.IsControl) || OperatingSystem.IsWindows() &&
                (root.Contains('/') || new DriveInfo(root[..3]).DriveType == DriveType.Network)) return false;

            static bool DirectoryOnly(string path) =>
                (File.GetAttributes(path) & (FileAttributes.Directory | FileAttributes.ReparsePoint)) ==
                FileAttributes.Directory;
            var ancestors = new Stack<DirectoryInfo>();
            for (var dir = new DirectoryInfo(root); dir != null; dir = dir.Parent)
                ancestors.Push(dir);
            foreach (var dir in ancestors)
                if (dir.Name.Equals(".local", StringComparison.OrdinalIgnoreCase) ||
                    !DirectoryOnly(dir.FullName)) return false;

            var policies = Path.Combine(root, "policies");
            var frozen = Path.Combine(policies, "frozen-capabilities");
            var release = Path.Combine(policies, "deployment");
            if (!DirectoryOnly(policies) || !DirectoryOnly(frozen) || !DirectoryOnly(release)) return false;
            var record = Path.Combine(release, "owner-release");
            if ((File.GetAttributes(record) &
                (FileAttributes.Directory | FileAttributes.ReparsePoint | FileAttributes.Device)) != 0 ||
                new FileInfo(record).Length is <= 0 or > 4096) return false;
            using var file = File.OpenRead(record);
            if (file.Length is <= 0 or > 4096) return false;
            var bytes = new byte[file.Length];
            file.ReadExactly(bytes);
            string text = Utf8.GetString(bytes);
            if (file.ReadByte() != -1 || !text.StartsWith(Header, StringComparison.Ordinal) ||
                !text.AsSpan(Header.Length).Equals(root + "\n", Paths)) return false;
            // A later freeze wins. Only a missing leaf establishes absence.
            try { File.GetAttributes(Path.Combine(frozen, "deployment")); return false; }
            catch (FileNotFoundException) { return true; }
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException
            or NotSupportedException or System.Security.SecurityException) { return false; }
    }

    internal void Guard(Policy currentPolicy, Request currentRequest, string operation)
    {
        action = null;
        if (Wire.Hash(currentPolicy) != request.PolicyHash || Wire.Hash(currentRequest) != expected.RequestSha256 ||
            string.IsNullOrWhiteSpace(operation))
            throw new UnauthorizedAccessException("Hosted operation changed.");
        Check(operation);
        action = operation;
    }

    internal void Recheck() => Check(action ?? throw new UnauthorizedAccessException("No admitted operation."));

    void Check(string operation)
    {
        if (host.DeploymentApproval != expected || !Released(expected.RuntimeRoot) ||
            Wire.Hash(request) != expected.RequestSha256 || Wire.Hash(policy) != request.PolicyHash ||
            !policy.Recipes.Any(r => r.Path == bindingPath && r.Sha256 == expected.BindingSha256))
            throw new UnauthorizedAccessException("Deployment requires a current owner release and installation approval.");
        host.Guard(policy, request, operation);
        if (host.DeploymentApproval != expected ||
            Wire.FileHash(files.Resolve(bindingPath)) != expected.BindingSha256 ||
            !Released(expected.RuntimeRoot))
            throw new UnauthorizedAccessException("Hosted deployment approval or binding changed.");
    }
}
