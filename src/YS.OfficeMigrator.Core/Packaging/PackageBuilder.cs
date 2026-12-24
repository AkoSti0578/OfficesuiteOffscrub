using System.Globalization;
using System.Text;
using System.Text.Json.Nodes;
using YS.OfficeMigrator.Core.Generators;
using YS.OfficeMigrator.Core.Models;
using YS.OfficeMigrator.Core.Validation;

namespace YS.OfficeMigrator.Core.Packaging;

/// <param name="OutputFolder">Folder in which the package folder is created.</param>
/// <param name="IncludeOfficeSource">Download the Office files to the package, for use from the share.</param>
public sealed record BuildOptions(string OutputFolder, bool IncludeOfficeSource);

public sealed record PackageResult(string Folder, string ManifestHash, DateTime? GetHelpExpiresUtc, string? OfficeVersion, IReadOnlyList<string> Notes);

/// <summary>Turns a valid profile into a complete package folder.</summary>
public sealed class PackageBuilder(
    PayloadLibrary payload,
    IToolProvider tools,
    IOfficeSourceDownloader sourceDownloader,
    IScriptSigner? signer = null,
    TimeProvider? time = null)
{
    private static readonly UTF8Encoding Utf8Bom = new(encoderShouldEmitUTF8Identifier: true);
    private static readonly CultureInfo Dutch = CultureInfo.GetCultureInfo("nl-NL");
    private readonly TimeProvider _time = time ?? TimeProvider.System;

    /// <summary>Folder with OffScrub scripts the engineer supplied, when they are not part of the installation.</summary>
    public string? OffScrubFolder { get; init; }

    public async Task<PackageResult> BuildAsync(MigrationProfile profile, BuildOptions options, IProgress<BuildProgress> progress, CancellationToken cancel)
    {
        payload.EnsureComplete();
        profile = ProfileStore.Clone(profile);
        var now = _time.GetUtcNow().UtcDateTime;
        var local = _time.GetLocalNow().DateTime;
        if (ProfileValidator.Validate(profile, local).FirstOrDefault(i => i.Severity == IssueSeverity.Error) is { } error)
        {
            throw new PackageException(error.Title, error.Detail);
        }

        var target = PackageLayout.FreeFolder(options.OutputFolder, PackageLayout.FolderName(profile.Project.CustomerName, local));
        var temporary = new PackageLayout(target + ".bezig");
        if (Directory.Exists(temporary.Root))
        {
            Directory.Delete(temporary.Root, recursive: true);
        }

        try
        {
            Directory.CreateDirectory(temporary.Root);
            progress.Report(new BuildProgress("Scripts klaarzetten"));
            CopyFolder(payload.Share, temporary.Share, skipFolder: "OffScrub");
            CopyFolder(payload.Gpo, temporary.Gpo, skipFile: "TaskStub.ps1");
            CopyFolder(payload.Setup, temporary.Setup);

            var facts = await CollectAsync(profile, options, temporary, now, progress, cancel).ConfigureAwait(false);
            var notes = facts.Notes;
            await WriteGeneratedFilesAsync(profile, temporary, facts.Facts, resign: true, knownHash: null, progress, cancel).ConfigureAwait(false);

            cancel.ThrowIfCancellationRequested();
            // Only a finished package gets its final name, so a half one can never end up on a share by accident.
            Directory.Move(temporary.Root, target);
            var layout = new PackageLayout(target);
            return new PackageResult(target, await PackageManifest.HashAsync(layout.Manifest, cancel).ConfigureAwait(false),
                facts.Facts.GetHelpExpiresUtc, facts.Facts.SourceVersion, notes);
        }
        catch
        {
            TryDelete(temporary.Root);
            throw;
        }
    }

    /// <summary>
    /// Renews Get Help and the ODT in an existing package. The hashes change, so the GPO is regenerated as well and must
    /// be imported again.
    /// </summary>
    public async Task<PackageResult> RefreshAsync(string folder, IProgress<BuildProgress> progress, CancellationToken cancel)
    {
        if (!PackageLayout.IsPackage(folder))
        {
            throw new PackageException("Deze map is geen pakket van deze app.", "Kies de map waarin LEESMIJ.html en 1_Share staan.");
        }

        payload.EnsureComplete();
        var layout = new PackageLayout(folder);
        var profile = ProfileStore.Load(layout.Profile);
        var previous = PackageManifest.Parse(await File.ReadAllTextAsync(layout.Manifest, cancel).ConfigureAwait(false));
        var settings = JsonNode.Parse(await File.ReadAllTextAsync(layout.Settings, cancel).ConfigureAwait(false))!;
        var now = _time.GetUtcNow().UtcDateTime;

        // Everything that can fail on the network happens before the first file of the package is touched.
        List<string> notes = [];
        var getHelp = NeedsGetHelp(profile) ? await TryGetHelpAsync(profile, forceDownload: true, notes, progress, cancel).ConfigureAwait(false) : null;
        var odt = NeedsOdt(profile) ? await tools.GetOdtAsync(progress, cancel).ConfigureAwait(false) : null;

        progress.Report(new BuildProgress("Pakket bijwerken"));
        CopyFolder(payload.Share, layout.Share, skipFolder: "OffScrub");
        CopyFolder(payload.Gpo, layout.Gpo, skipFile: "TaskStub.ps1");
        CopyFolder(payload.Setup, layout.Setup);
        if (getHelp is not null)
        {
            TryDelete(layout.GetHelp);
            CopyFolder(getHelp.Folder, layout.GetHelp, keepDates: true);
        }

        if (odt is not null)
        {
            Directory.CreateDirectory(layout.Odt);
            File.Copy(odt.SetupPath, layout.OdtSetup, overwrite: true);
        }

        // A copy that could not be renewed stays, with what was already known about it.
        var known = settings["engines"];
        var facts = new PackageFacts(previous.PackageId, now,
            getHelp is null ? (string?)known?["getHelpExpiresUtc"] is { Length: > 0 } text ? DateTime.Parse(text, CultureInfo.InvariantCulture, DateTimeStyles.AdjustToUniversal) : null : getHelp.ExpiresUtc,
            HasOffScrub: Directory.Exists(layout.OffScrub),
            HasGetHelp: Directory.Exists(layout.GetHelp),
            GetHelpSelectsVersion: getHelp?.SelectsVersion ?? (bool?)known?["getHelpSelectsVersion"] ?? false,
            SourceVersion: (string?)settings["install"]?["sourceVersion"],
            HasCustomerLogo: File.Exists(Path.Combine(layout.Share, "client", "customer-logo.png")));

        // The Office files are gigabytes and did not change; their recorded hash is reused when the size still matches.
        var sources = previous.Files.Where(f => f.Group == "source").ToDictionary(f => f.Path, StringComparer.OrdinalIgnoreCase);
        string? KnownHash(string path) =>
            sources.TryGetValue(path, out var file) && new FileInfo(Path.Combine(layout.Share, path.Replace('\\', Path.DirectorySeparatorChar))).Length == file.Size
                ? file.Sha256 : null;

        await WriteGeneratedFilesAsync(profile, layout, facts, resign: true, KnownHash, progress, cancel).ConfigureAwait(false);
        return new PackageResult(folder, await PackageManifest.HashAsync(layout.Manifest, cancel).ConfigureAwait(false), facts.GetHelpExpiresUtc, facts.SourceVersion,
            ["De hashes zijn veranderd. Zet 1_Share opnieuw op de share en importeer daarna meteen de GPO opnieuw. Tot die tijd starten machines niet: de oude GPO weigert het nieuwe pakket.", .. notes]);
    }

    public static bool NeedsGetHelp(MigrationProfile p) =>
        ProfileValidator.ChangesMachines(p) && p.Removal is { Enabled: true, Engine: not RemovalEngine.OffScrub };

    public static bool NeedsOffScrub(MigrationProfile p) =>
        ProfileValidator.ChangesMachines(p) && p.Removal is { Enabled: true, Engine: not RemovalEngine.GetHelp };

    /// <summary>The ODT also removes a single Click-to-Run product when the others have to stay.</summary>
    public static bool NeedsOdt(MigrationProfile p) =>
        ProfileValidator.ChangesMachines(p) && (p.Install.Enabled || p.Removal.Enabled);

    /// <summary>In "Automatisch" Get Help is only the last resort, so a package without it is better than no package.</summary>
    private async Task<GetHelpFiles?> TryGetHelpAsync(MigrationProfile profile, bool forceDownload, List<string> notes,
        IProgress<BuildProgress> progress, CancellationToken cancel)
    {
        try
        {
            var getHelp = await tools.GetGetHelpAsync(forceDownload, progress, cancel).ConfigureAwait(false);
            notes.Add(getHelp.ExpiresUtc is not { } expiry
                ? $"Get Help (gemaakt op {getHelp.BuiltUtc.ToLocalTime().ToString("d MMMM yyyy", Dutch)}) heeft geen vervaldatum. Deze versie kan geen Office-versie kiezen; de client gebruikt hem alleen waar alle Office-producten weg mogen."
                : expiry <= _time.GetUtcNow().UtcDateTime
                    ? $"Get Help is volgens de documentatie van Microsoft al verlopen op {expiry.ToLocalTime().ToString("d MMMM yyyy", Dutch)}. Er is geen nieuwere versie. De client gebruikt hem daarom niet."
                    : $"Get Help {getHelp.Version} werkt tot en met {expiry.ToLocalTime().ToString("d MMMM yyyy", Dutch)}. Ververs het pakket vóór die datum.");
            return getHelp;
        }
        catch (PackageException ex) when (profile.Removal.Engine == RemovalEngine.Auto)
        {
            notes.Add($"Get Help kon niet worden opgehaald. {ex.Message} Het is alleen een laatste redmiddel, dus het pakket werkt ook zonder.");
            return null;
        }
    }

    private async Task<(PackageFacts Facts, List<string> Notes)> CollectAsync(MigrationProfile profile, BuildOptions options,
        PackageLayout layout, DateTime now, IProgress<BuildProgress> progress, CancellationToken cancel)
    {
        List<string> notes = [];
        var facts = new PackageFacts(Guid.NewGuid(), now, HasOffScrub: false, HasGetHelp: false);

        if (!string.IsNullOrWhiteSpace(profile.Project.CustomerLogoPath))
        {
            CopyLogo(profile.Project.CustomerLogoPath, Path.Combine(layout.Share, "client", "customer-logo.png"));
            facts = facts with { HasCustomerLogo = true };
        }

        if (NeedsOffScrub(profile))
        {
            var folder = payload.HasOffScrub ? payload.OffScrub : OffScrubFolder;
            if (folder is not null && PayloadLibrary.MissingOffScrubScripts(folder).Count == 0)
            {
                CopyFolder(folder, layout.OffScrub);
                facts = facts with { HasOffScrub = true };
            }
            else if (profile.Removal.Engine == RemovalEngine.OffScrub)
            {
                throw new PackageException("De OffScrub-scripts ontbreken.",
                    "Voeg ze toe onder Verwijderen > OffScrub-scripts, of zet de engine op Automatisch.");
            }
        }

        if (NeedsGetHelp(profile) && await TryGetHelpAsync(profile, forceDownload: false, notes, progress, cancel).ConfigureAwait(false) is { } getHelp)
        {
            CopyFolder(getHelp.Folder, layout.GetHelp, keepDates: true);
            facts = facts with { HasGetHelp = true, GetHelpExpiresUtc = getHelp.ExpiresUtc, GetHelpSelectsVersion = getHelp.SelectsVersion };
        }

        if (NeedsOdt(profile))
        {
            var odt = await tools.GetOdtAsync(progress, cancel).ConfigureAwait(false);
            Directory.CreateDirectory(layout.Odt);
            File.Copy(odt.SetupPath, layout.OdtSetup, overwrite: true);
        }

        if (profile.Install.Enabled && ProfileValidator.ChangesMachines(profile) && profile.Install.Source != OfficeSource.Cdn)
        {
            if (options.IncludeOfficeSource)
            {
                var config = OdtConfigGenerator.ToText(OdtConfigGenerator.BuildDownload(profile, layout.Odt));
                var version = await sourceDownloader.DownloadAsync(layout.OdtSetup, config, layout.Odt,
                    OdtConfigGenerator.SourceLanguages(profile.Install), profile.Install.Architecture, progress, cancel).ConfigureAwait(false);
                facts = facts with { SourceVersion = version };
                notes.Add($"Office {version} staat in het pakket.");
            }
            else if (profile.Install.Source == OfficeSource.Share)
            {
                throw new PackageException("De Office-bestanden ontbreken in het pakket.",
                    "Zet \"Office-bestanden nu downloaden\" aan, of kies het Office CDN als bron of terugval.");
            }
            else
            {
                notes.Add("De Office-bestanden zitten niet in het pakket. Machines downloaden ze zelf van het Office CDN.");
            }
        }

        return (facts, notes);
    }

    private async Task WriteGeneratedFilesAsync(MigrationProfile profile, PackageLayout layout, PackageFacts facts, bool resign,
        Func<string, string?>? knownHash, IProgress<BuildProgress> progress, CancellationToken cancel)
    {
        await File.WriteAllTextAsync(layout.Settings, SettingsGenerator.Build(profile, facts), Utf8Bom, cancel).ConfigureAwait(false);
        if (NeedsOdt(profile) && profile.Install.Enabled)
        {
            Directory.CreateDirectory(layout.Odt);
            await File.WriteAllTextAsync(layout.OdtConfig, OdtConfigGenerator.ToText(OdtConfigGenerator.BuildInstall(profile)), Utf8Bom, cancel).ConfigureAwait(false);
        }

        if (resign && !string.IsNullOrWhiteSpace(profile.Deployment.SigningThumbprint))
        {
            if (signer is null)
            {
                throw new PackageException("Scripts ondertekenen kan op deze computer niet.", "Laat het certificaat leeg of gebruik een Windows-computer met het certificaat.");
            }

            progress.Report(new BuildProgress("Scripts ondertekenen"));
            // The OffScrub scripts stay exactly as Microsoft published them.
            var scripts = Directory.EnumerateFiles(layout.Root, "*", SearchOption.AllDirectories)
                .Where(f => Path.GetExtension(f).ToLowerInvariant() is ".ps1" or ".psm1").ToList();
            await signer.SignAsync(scripts, profile.Deployment.SigningThumbprint.Trim(), cancel).ConfigureAwait(false);
        }

        progress.Report(new BuildProgress("Controlegetallen berekenen", 0));
        var hashing = new Progress<double>(f => progress.Report(new BuildProgress("Controlegetallen berekenen", f)));
        var manifest = await PackageManifest.CreateAsync(layout.Share, facts.PackageId, facts.CreatedUtc, knownHash, hashing, cancel).ConfigureAwait(false);
        await File.WriteAllTextAsync(layout.Manifest, manifest.ToJson(), Utf8Bom, cancel).ConfigureAwait(false);

        progress.Report(new BuildProgress("GPO en draaiboek maken"));
        var bootstrapHash = await PackageManifest.HashAsync(layout.Bootstrap, cancel).ConfigureAwait(false);
        var manifestHash = await PackageManifest.HashAsync(layout.Manifest, cancel).ConfigureAwait(false);
        var request = new GpoRequest(profile.Deployment.GpoName.Trim(), profile.Project.DomainFqdn.Trim(),
            PathRules.Normalize(profile.Project.SharePath), PathRules.Normalize(profile.Project.LogPath),
            bootstrapHash, manifestHash, Guid.NewGuid(), Guid.NewGuid(), Guid.NewGuid(), facts.CreatedUtc);
        TryDelete(layout.GpoBackup);
        File.Copy(GpoGenerator.WriteBackup(layout.GpoBackup, request), layout.GpoTasks, overwrite: true);

        await File.WriteAllTextAsync(layout.GpoSettings, DeploymentSettings.Gpo(profile, request), Utf8Bom, cancel).ConfigureAwait(false);
        await File.WriteAllTextAsync(layout.ShareSettings, DeploymentSettings.Share(profile, manifestHash), Utf8Bom, cancel).ConfigureAwait(false);
        await File.WriteAllTextAsync(layout.Readme, ReadmeGenerator.Build(profile, facts, request), Utf8Bom, cancel).ConfigureAwait(false);
        ProfileStore.Save(profile, layout.Profile);
    }

    private static void CopyLogo(string source, string target)
    {
        if (!File.Exists(source))
        {
            throw new PackageException("Het klantlogo is niet gevonden.", $"Controleer het pad {source} of laat het logo weg.");
        }

        Span<byte> header = stackalloc byte[8];
        using (var stream = File.OpenRead(source))
        {
            if (stream.Length > 2_000_000 || stream.ReadAtLeast(header, 8, throwOnEndOfStream: false) < 8 ||
                !header.SequenceEqual<byte>([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]))
            {
                throw new PackageException("Het klantlogo kan niet gebruikt worden.", "Gebruik een PNG-bestand van maximaal 2 MB.");
            }
        }

        File.Copy(source, target, overwrite: true);
    }

    private static void CopyFolder(string source, string target, string? skipFolder = null, string? skipFile = null, bool keepDates = false)
    {
        foreach (var file in Directory.EnumerateFiles(source, "*", SearchOption.AllDirectories))
        {
            var relative = Path.GetRelativePath(source, file);
            if (skipFolder is not null && relative.StartsWith(skipFolder + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase) ||
                skipFile is not null && relative.Equals(skipFile, StringComparison.OrdinalIgnoreCase))
            {
                continue;
            }

            var destination = Path.Combine(target, relative);
            Directory.CreateDirectory(Path.GetDirectoryName(destination)!);
            File.Copy(file, destination, overwrite: true);
            if (keepDates)
            {
                File.SetCreationTimeUtc(destination, File.GetCreationTimeUtc(file));
                File.SetLastWriteTimeUtc(destination, File.GetLastWriteTimeUtc(file));
            }
        }
    }

    private static void TryDelete(string folder)
    {
        if (Directory.Exists(folder))
        {
            Directory.Delete(folder, recursive: true);
        }
    }
}
