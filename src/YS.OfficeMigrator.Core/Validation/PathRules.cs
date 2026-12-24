using System.Text.RegularExpressions;

namespace YS.OfficeMigrator.Core.Validation;

public static partial class PathRules
{
    // The percent sign is refused because Group Policy Preferences expands %variables% in the task arguments.
    // Double quotes and line breaks could escape from the command line of the task.
    [GeneratedRegex("""^\\\\(?<server>[^\\/:*?"<>|%\x00-\x1f\s]+)\\(?<share>[^\\/:*?"<>|%\x00-\x1f]+)(?<rest>(\\[^\\/:*?"<>|%\x00-\x1f]+)*)$""")]
    private static partial Regex UncPattern();

    [GeneratedRegex(@"^(?=.{4,253}$)([a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.)+[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])$")]
    private static partial Regex FqdnPattern();

    [GeneratedRegex(@"^\d{1,3}(\.\d{1,3}){3}$")]
    private static partial Regex Ipv4Pattern();

    public static string Normalize(string? path) => (path ?? "").Trim().TrimEnd('\\');

    public static bool IsUnc(string? path)
    {
        var match = UncPattern().Match(Normalize(path));
        return match.Success && !Normalize(path).Split('\\').Any(p => p is "." or ".." || p.EndsWith(' ') || p.EndsWith('.') && p.Length > 0);
    }

    public static string? Server(string? path)
    {
        var match = UncPattern().Match(Normalize(path));
        return match.Success ? match.Groups["server"].Value : null;
    }

    public static string? ShareName(string? path)
    {
        var match = UncPattern().Match(Normalize(path));
        return match.Success ? match.Groups["share"].Value : null;
    }

    public static bool IsIpAddress(string server) => Ipv4Pattern().IsMatch(server) || server.Contains(".ipv6-literal", StringComparison.OrdinalIgnoreCase);

    public static bool IsSameOrInside(string? path, string? parent)
    {
        var child = Normalize(path) + '\\';
        var root = Normalize(parent) + '\\';
        return root.Length > 1 && child.StartsWith(root, StringComparison.OrdinalIgnoreCase);
    }

    public static bool IsFqdn(string? domain) => FqdnPattern().IsMatch((domain ?? "").Trim());
}
