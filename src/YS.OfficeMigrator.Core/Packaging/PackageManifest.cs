using System.Security.Cryptography;
using System.Text.Json;
using YS.OfficeMigrator.Core.Models;

namespace YS.OfficeMigrator.Core.Packaging;

/// <param name="Path">Relative to the share, with backslashes.</param>
/// <param name="Group">core, offscrub, gethelp, odt or source; the client copies the source only when it needs it.</param>
/// <param name="CreatedUtc">Only for Get Help, which stops 90 days after its creation date; copying must not reset it.</param>
public sealed record ManifestFile(string Path, long Size, string Sha256, string Group, DateTime? CreatedUtc = null, DateTime? ModifiedUtc = null);

public sealed record PackageManifest(int SchemaVersion, Guid PackageId, DateTime CreatedUtc, IReadOnlyList<ManifestFile> Files)
{
    public const string FileName = "manifest.json";

    public string ToJson() => JsonSerializer.Serialize(this, Options);

    public static PackageManifest Parse(string json) =>
        JsonSerializer.Deserialize<PackageManifest>(json, Options)
        ?? throw new InvalidDataException("The manifest is empty.");

    private static readonly JsonSerializerOptions Options = new(ProfileStore.JsonOptions)
    {
        DefaultIgnoreCondition = System.Text.Json.Serialization.JsonIgnoreCondition.WhenWritingNull,
    };

    public static string GroupOf(string relativePath) => relativePath.Replace('/', '\\') switch
    {
        var p when p.StartsWith(@"ODT\Office\", StringComparison.OrdinalIgnoreCase) => "source",
        var p when p.StartsWith(@"ODT\", StringComparison.OrdinalIgnoreCase) => "odt",
        var p when p.StartsWith(@"OffScrub\", StringComparison.OrdinalIgnoreCase) => "offscrub",
        var p when p.StartsWith(@"GetHelp\", StringComparison.OrdinalIgnoreCase) => "gethelp",
        _ => "core",
    };

    /// <summary>Hashes every file below the share folder. The bootstrap is left out: the GPO holds its hash.</summary>
    public static async Task<PackageManifest> CreateAsync(string shareRoot, Guid packageId, DateTime createdUtc,
        Func<string, string?>? knownHash = null, IProgress<double>? progress = null, CancellationToken cancel = default)
    {
        var files = Directory.EnumerateFiles(shareRoot, "*", SearchOption.AllDirectories)
            .Select(f => (Full: f, Relative: System.IO.Path.GetRelativePath(shareRoot, f).Replace('/', '\\')))
            .Where(f => !IsExcluded(f.Relative))
            .OrderBy(f => f.Relative, StringComparer.OrdinalIgnoreCase)
            .ToList();
        var total = Math.Max(1, files.Sum(f => new FileInfo(f.Full).Length));
        long done = 0;
        var result = new List<ManifestFile>(files.Count);
        foreach (var (full, relative) in files)
        {
            var info = new FileInfo(full);
            var group = GroupOf(relative);
            var hash = knownHash?.Invoke(relative) ?? await HashAsync(full, cancel).ConfigureAwait(false);
            var dates = group == "gethelp";
            result.Add(new ManifestFile(relative, info.Length, hash, group,
                dates ? info.CreationTimeUtc : null, dates ? info.LastWriteTimeUtc : null));
            done += info.Length;
            progress?.Report((double)done / total);
        }

        return new PackageManifest(1, packageId, createdUtc, result);
    }

    public static bool IsExcluded(string relative) =>
        relative.Equals(FileName, StringComparison.OrdinalIgnoreCase) ||
        relative.Equals("bootstrap.ps1", StringComparison.OrdinalIgnoreCase) ||
        relative.Equals("STOP", StringComparison.OrdinalIgnoreCase);

    public static async Task<string> HashAsync(string path, CancellationToken cancel = default)
    {
        await using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read, 1 << 20, FileOptions.Asynchronous | FileOptions.SequentialScan);
        return Convert.ToHexString(await SHA256.HashDataAsync(stream, cancel).ConfigureAwait(false));
    }
}
