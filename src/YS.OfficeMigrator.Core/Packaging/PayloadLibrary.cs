using YS.OfficeMigrator.Core.Catalog;

namespace YS.OfficeMigrator.Core.Packaging;

/// <summary>The scripts that are installed with the app, in the same layout as the generated package.</summary>
public sealed class PayloadLibrary(string root)
{
    public string Root { get; } = root;

    public string Share => Path.Combine(Root, "Share");
    public string Gpo => Path.Combine(Root, "Gpo");
    public string Setup => Path.Combine(Root, "Setup");
    public string OffScrub => Path.Combine(Share, "OffScrub");

    public static IReadOnlyList<string> OffScrubScripts { get; } =
        [.. ProductCatalog.Default.Releases.Select(r => r.OffScrub).OfType<string>().Distinct()];

    public bool HasOffScrub => MissingOffScrubScripts().Count == 0;

    public IReadOnlyList<string> MissingOffScrubScripts() => MissingOffScrubScripts(OffScrub);

    public static IReadOnlyList<string> MissingOffScrubScripts(string folder) =>
        [.. OffScrubScripts.Where(s => !File.Exists(Path.Combine(folder, s)))];

    public void EnsureComplete()
    {
        string[] required = [Path.Combine(Share, "bootstrap.ps1"), Path.Combine(Share, "client", "Start-YSMigration.ps1"), Path.Combine(Gpo, "Deploy-YSOfficeGpo.ps1"), Path.Combine(Setup, "New-YSOfficeShare.ps1")];
        if (required.FirstOrDefault(f => !File.Exists(f)) is { } missing)
        {
            throw new PackageException($"De installatie van {Branding.ProductName} is niet compleet: {Path.GetFileName(missing)} ontbreekt.",
                "Installeer de MSI opnieuw.");
        }
    }
}
