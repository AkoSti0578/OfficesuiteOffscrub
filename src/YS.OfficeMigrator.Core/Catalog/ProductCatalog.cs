using System.Text.Json;
using System.Text.Json.Serialization;

namespace YS.OfficeMigrator.Core.Catalog;

public enum OfficeTechnology
{
    Msi,
    C2R,
    Appx,
}

/// <summary>One row and technology of the removal matrix, for example "Office 2010, MSI".</summary>
public sealed record OfficeRelease(
    string Key,
    string Name,
    OfficeTechnology Technology,
    int Major,
    string? OffScrub,
    string? GetHelp,
    string? ProductIdPattern = null,
    string? AppxPattern = null,
    string? Note = null);

/// <summary>A product family that can be removed or kept independently of the suites.</summary>
public sealed record ProductFamily(string Key, string Name, bool KeepByDefault = false);

public sealed record SuiteProduct(string Id, string Name, string ReleaseKey);

public sealed record UpdateChannel(string Key, string Name, string Guid, bool Offered, string? Note = null);

public sealed record OfficeApp(string Id, string Name, string? Exe, bool Core = false);

/// <param name="VisioProject">Replacement for Visio and Project when they do not exist in this language.</param>
public sealed record OfficeLanguage(string Id, int Lcid, string Name, bool SuiteOnly = false, string? VisioProject = null);

/// <summary>How a vendored OffScrub script is called and how its exit code is read.</summary>
public sealed record OffScrubScript(string File, string? Sha256, bool Verified);

/// <summary>Product knowledge shared with the client scripts through one embedded JSON file.</summary>
public sealed class ProductCatalog
{
    private static readonly Lazy<ProductCatalog> Instance = new(Load);

    public static ProductCatalog Default => Instance.Value;

    public required IReadOnlyList<OfficeRelease> Releases { get; init; }
    public required IReadOnlyList<ProductFamily> Families { get; init; }
    public required IReadOnlyList<SuiteProduct> Suites { get; init; }
    public required IReadOnlyList<UpdateChannel> Channels { get; init; }
    public required IReadOnlyList<OfficeApp> Apps { get; init; }
    public required IReadOnlyList<OfficeLanguage> Languages { get; init; }

    public OfficeRelease? FindRelease(string key) => Releases.FirstOrDefault(r => r.Key == key);

    public SuiteProduct? FindSuite(string id) =>
        Suites.FirstOrDefault(s => s.Id.Equals(id, StringComparison.OrdinalIgnoreCase));

    public UpdateChannel? FindChannel(string key) =>
        Channels.FirstOrDefault(c => c.Key.Equals(key, StringComparison.OrdinalIgnoreCase));

    public OfficeLanguage? FindLanguage(string id) =>
        Languages.FirstOrDefault(l => l.Id.Equals(id, StringComparison.OrdinalIgnoreCase));

    public OfficeApp? FindApp(string id) =>
        Apps.FirstOrDefault(a => a.Id.Equals(id, StringComparison.OrdinalIgnoreCase));

    private static ProductCatalog Load()
    {
        using var stream = typeof(ProductCatalog).Assembly.GetManifestResourceStream("catalog.json")
            ?? throw new InvalidOperationException("catalog.json is not embedded.");
        var options = new JsonSerializerOptions(JsonSerializerDefaults.Web)
        {
            Converters = { new JsonStringEnumConverter() },
        };
        return JsonSerializer.Deserialize<ProductCatalog>(stream, options)
            ?? throw new InvalidOperationException("catalog.json is empty.");
    }
}
