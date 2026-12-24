using System.Reflection;

namespace YS.OfficeMigrator.Core;

/// <summary>Product identity. The values come from Directory.Build.props through assembly metadata.</summary>
public static class Branding
{
    private static readonly Assembly Self = typeof(Branding).Assembly;

    public static string ProductName { get; } = Metadata("YsProductName");

    public static string Company { get; } = Metadata("YsCompany");

    public static string Slogan { get; } = Metadata("YsSlogan");

    public static string Version { get; } =
        Self.GetCustomAttribute<AssemblyInformationalVersionAttribute>()?.InformationalVersion.Split('+')[0] ?? "0.0.0";

    private static string Metadata(string key) =>
        Self.GetCustomAttributes<AssemblyMetadataAttribute>().First(a => a.Key == key).Value
        ?? throw new InvalidOperationException($"Assembly metadata '{key}' is missing.");
}
