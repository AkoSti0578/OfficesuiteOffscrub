using System.Text.Json.Nodes;
using System.Xml.Linq;
using YS.OfficeMigrator.Core.Generators;
using YS.OfficeMigrator.Core.Models;
using YS.OfficeMigrator.Core.Packaging;

namespace YS.OfficeMigrator.Core.Tests;

public sealed class PackageTests : IDisposable
{
    private readonly string _root = Directory.CreateTempSubdirectory("yspakket ").FullName;
    private readonly FakeTools _tools;
    private readonly PayloadLibrary _payload;

    public PackageTests()
    {
        var payload = Path.Combine(_root, "payload");
        foreach (var file in new[] { "Share/bootstrap.ps1", "Share/client/Start-YSMigration.ps1", "Share/client/catalog.json", "Gpo/Deploy-YSOfficeGpo.ps1", "Gpo/TaskStub.ps1", "Setup/New-YSOfficeShare.ps1" }
            .Concat(PayloadLibrary.OffScrubScripts.Select(s => "Share/OffScrub/" + s)))
        {
            Write(Path.Combine(payload, file), "inhoud van " + file);
        }

        _payload = new PayloadLibrary(payload);
        _tools = new FakeTools(Path.Combine(_root, "tools"));
    }

    public void Dispose() => Directory.Delete(_root, recursive: true);

    [Fact]
    public void Settings_match_reference()
    {
        var facts = new PackageFacts(Guid.Parse("44444444-4444-4444-4444-444444444444"), new DateTime(2026, 12, 14, 9, 0, 0, DateTimeKind.Utc),
            new DateTime(2027, 3, 1, 0, 0, 0, DateTimeKind.Utc), SourceVersion: "16.0.19426.20218", GetHelpSelectsVersion: true);
        var p = Sample.Valid(x =>
        {
            x.Install.Visio = OptionalProductMode.WhereInstalled;
            x.User.SupportText = "Bel de servicedesk: 012-3456789";
        });
        Sample.AssertGolden("settings.golden.json", SettingsGenerator.Build(p, facts));
    }

    [Fact]
    public async Task Manifest_matches_reference()
    {
        var share = Path.Combine(_root, "share");
        Write(Path.Combine(share, "bootstrap.ps1"), "bootstrap");
        Write(Path.Combine(share, "settings.json"), "{}");
        Write(Path.Combine(share, "client", "catalog.json"), "{ \"é\": 1 }");
        Write(Path.Combine(share, "ODT", "setup.exe"), "odt");
        Write(Path.Combine(share, "ODT", "Office", "Data", "v64.cab"), "bron");
        Write(Path.Combine(share, "OffScrub", "OffScrub10.vbs"), "vbs");
        Write(Path.Combine(share, "STOP"), "");
        var manifest = await PackageManifest.CreateAsync(share, Guid.Parse("44444444-4444-4444-4444-444444444444"), new DateTime(2026, 12, 14, 9, 0, 0, DateTimeKind.Utc));
        Sample.AssertGolden("manifest.golden.json", manifest.ToJson());
        Assert.Equal(manifest.ToJson(), PackageManifest.Parse(manifest.ToJson()).ToJson());
    }

    [Fact]
    public async Task Complete_package()
    {
        var result = await Build(Sample.Valid(), includeSource: true);
        var layout = new PackageLayout(result.Folder);

        Assert.Equal("Jansen-Zoön-B-V_OfficeMigratie_2026-12-14", Path.GetFileName(result.Folder));
        foreach (var file in new[] { layout.Bootstrap, layout.Manifest, layout.Settings, layout.OdtSetup, layout.OdtConfig, layout.GpoTasks, layout.GpoSettings, layout.ShareSettings, layout.Readme, layout.Profile })
        {
            Assert.True(File.Exists(file), file);
        }

        Assert.False(File.Exists(Path.Combine(layout.Gpo, "TaskStub.ps1")));
        Assert.Equal("16.0.1.2", result.OfficeVersion);
        await AssertTrustChain(layout);
    }

    [Fact]
    public async Task Hash_of_every_file_is_checked_by_the_task_in_the_gpo()
    {
        var layout = new PackageLayout((await Build(Sample.Valid(), includeSource: true)).Folder);
        var manifest = PackageManifest.Parse(await File.ReadAllTextAsync(layout.Manifest));
        var listed = manifest.Files.Select(f => f.Path).ToHashSet(StringComparer.OrdinalIgnoreCase);
        var onDisk = Directory.EnumerateFiles(layout.Share, "*", SearchOption.AllDirectories).Select(f => Path.GetRelativePath(layout.Share, f).Replace('/', '\\'));
        Assert.Equal(["bootstrap.ps1", "manifest.json"], onDisk.Where(f => !listed.Contains(f)).Order());
        Assert.Contains(manifest.Files, f => f is { Group: "source", Path: @"ODT\Office\Data\v64.cab" });
    }

    [Fact]
    public async Task Inventory_package_contains_no_removal_or_install_tools()
    {
        var layout = new PackageLayout((await Build(Sample.Valid(p => p.Project.Mode = MigrationMode.Inventory))).Folder);
        Assert.False(Directory.Exists(layout.OffScrub));
        Assert.False(Directory.Exists(layout.GetHelp));
        Assert.False(Directory.Exists(layout.Odt));
        var settings = JsonNode.Parse(await File.ReadAllTextAsync(layout.Settings))!;
        Assert.False((bool)settings["removal"]!["enabled"]!);
        Assert.False((bool)settings["install"]!["enabled"]!);
    }

    [Fact]
    public async Task Share_only_without_office_files_is_refused()
    {
        var error = await Assert.ThrowsAsync<PackageException>(() => Build(Sample.Valid(p => p.Install.Source = OfficeSource.Share)));
        Assert.Contains("Office-bestanden", error.Message);
        Assert.Empty(Directory.EnumerateDirectories(Path.Combine(_root, "uit")));
    }

    [Fact]
    public async Task Errors_in_the_profile_block_generating() =>
        await Assert.ThrowsAsync<PackageException>(() => Build(Sample.Valid(p => p.Install.Channel = "SemiAnnual")));

    [Fact]
    public async Task Missing_offscrub_scripts_block_only_the_engine_that_needs_them()
    {
        File.Delete(Path.Combine(_payload.OffScrub, "OffScrub10.vbs"));
        await Assert.ThrowsAsync<PackageException>(() => Build(Sample.Valid(p => p.Removal.Engine = RemovalEngine.OffScrub)));

        // Otherwise the uninstall program of Office itself does the work, and the package says so.
        var layout = new PackageLayout((await Build(Sample.Valid())).Folder);
        Assert.False(Directory.Exists(layout.OffScrub));
        Assert.False((bool)JsonNode.Parse(await File.ReadAllTextAsync(layout.Settings))!["engines"]!["offScrub"]!);
        Assert.Contains("Het verwijderprogramma van Office zelf, dan Get Help", await File.ReadAllTextAsync(layout.Readme));
        await AssertTrustChain(layout);
    }

    [Fact]
    public async Task Get_help_without_an_end_date_is_recorded_as_such()
    {
        _tools.GetHelpExpires = false;
        var result = await Build(Sample.Valid());
        var layout = new PackageLayout(result.Folder);
        var engines = JsonNode.Parse(await File.ReadAllTextAsync(layout.Settings))!["engines"]!;
        Assert.True((bool)engines["getHelp"]!);
        Assert.False((bool)engines["getHelpSelectsVersion"]!);
        Assert.Null(engines["getHelpExpiresUtc"]);
        Assert.Contains(result.Notes, n => n.Contains("16 november 2026") && n.Contains("alle Office-producten"));
        var html = await File.ReadAllTextAsync(layout.Readme);
        Assert.Contains("geen vervaldatum", html);
        Assert.DoesNotContain("Ververs dit pakket", html);
    }

    [Fact]
    public async Task Package_does_not_depend_on_get_help_unless_it_is_the_only_engine()
    {
        _tools.GetHelpFails = true;
        var result = await Build(Sample.Valid());
        var layout = new PackageLayout(result.Folder);
        Assert.False(Directory.Exists(layout.GetHelp));
        Assert.False((bool)JsonNode.Parse(await File.ReadAllTextAsync(layout.Settings))!["engines"]!["getHelp"]!);
        Assert.Contains(result.Notes, n => n.Contains("laatste redmiddel"));
        await Assert.ThrowsAsync<PackageException>(() => Build(Sample.Valid(p => { p.Removal.Engine = RemovalEngine.GetHelp; p.Removal.Releases.Set("msi-2003", false); })));
    }

    [Fact]
    public async Task Refresh_keeps_the_old_get_help_when_there_is_no_new_one()
    {
        var built = await Build(Sample.Valid());
        _tools.GetHelpFails = true;
        var refreshed = await Builder().RefreshAsync(built.Folder, new Progress<BuildProgress>(), CancellationToken.None);
        var layout = new PackageLayout(built.Folder);
        var engines = JsonNode.Parse(await File.ReadAllTextAsync(layout.Settings))!["engines"]!;
        Assert.True((bool)engines["getHelp"]!);
        Assert.True((bool)engines["getHelpSelectsVersion"]!);
        Assert.Equal("2027-02-14T08:00:00Z", (string)engines["getHelpExpiresUtc"]!);
        Assert.Contains(refreshed.Notes, n => n.Contains("Get Help kon niet"));
        await AssertTrustChain(layout);
    }

    [Theory]
    [InlineData("GetHelpCmd.exe", "-officeversion", 0, true)]
    [InlineData("GetHelpCmd.dll", "-OfficeVersion", 1, true)]
    [InlineData("GetHelpCmd.exe", "officeVersion", 0, false)]
    public void The_program_decides_whether_it_can_choose_a_version(string file, string text, int offset, bool expected)
    {
        var folder = Directory.CreateDirectory(Path.Combine(_root, "gh")).FullName;
        File.WriteAllBytes(Path.Combine(folder, file), [.. new byte[offset], .. System.Text.Encoding.Unicode.GetBytes("xx" + text + "xx")]);
        Assert.Equal(expected, GetHelpExpiry.SelectsVersion(folder));
    }

    [Fact]
    public async Task Failed_download_leaves_nothing_behind()
    {
        _tools.Fail = true;
        await Assert.ThrowsAsync<PackageException>(() => Build(Sample.Valid()));
        Assert.Empty(Directory.EnumerateDirectories(Path.Combine(_root, "uit")));
    }

    [Fact]
    public async Task Second_package_on_the_same_day_gets_its_own_folder()
    {
        var first = await Build(Sample.Valid());
        var second = await Build(Sample.Valid());
        Assert.NotEqual(first.Folder, second.Folder);
        Assert.EndsWith("_2", second.Folder);
    }

    [Fact]
    public async Task Get_help_keeps_its_dates_and_the_expiry_reaches_the_client()
    {
        var layout = new PackageLayout((await Build(Sample.Valid())).Folder);
        var file = PackageManifest.Parse(await File.ReadAllTextAsync(layout.Manifest)).Files.Single(f => f.Path.EndsWith("GetHelpCmd.exe", StringComparison.Ordinal));
        Assert.Equal(FakeTools.Built, file.ModifiedUtc);
        var settings = JsonNode.Parse(await File.ReadAllTextAsync(layout.Settings))!;
        Assert.Equal("2027-02-14T08:00:00Z", (string)settings["engines"]!["getHelpExpiresUtc"]!);
        Assert.Contains("14 februari 2027", await File.ReadAllTextAsync(layout.Readme));
    }

    [Fact]
    public async Task Refresh_renews_get_help_and_the_gpo()
    {
        var built = await Build(Sample.Valid(), includeSource: true);
        var layout = new PackageLayout(built.Folder);
        var oldTask = await File.ReadAllTextAsync(layout.GpoTasks);
        _tools.Version = "nieuw";

        var refreshed = await Builder().RefreshAsync(built.Folder, new Progress<BuildProgress>(), CancellationToken.None);

        Assert.NotEqual(built.ManifestHash, refreshed.ManifestHash);
        Assert.NotEqual(oldTask, await File.ReadAllTextAsync(layout.GpoTasks));
        Assert.Contains("nieuw", await File.ReadAllTextAsync(Path.Combine(layout.GetHelp, "GetHelpCmd.exe")));
        Assert.Contains(refreshed.Notes, n => n.Contains("importeer"));
        Assert.Single(Directory.EnumerateDirectories(layout.GpoBackup));
        await AssertTrustChain(layout);
    }

    [Fact]
    public async Task Refresh_without_network_leaves_the_package_intact()
    {
        var built = await Build(Sample.Valid());
        _tools.Fail = true;
        await Assert.ThrowsAsync<PackageException>(() => Builder().RefreshAsync(built.Folder, new Progress<BuildProgress>(), CancellationToken.None));
        await AssertTrustChain(new PackageLayout(built.Folder));
    }

    [Fact]
    public async Task Readme_shows_the_values_of_the_customer_encoded()
    {
        var p = Sample.Valid(x => x.Deployment.TargetOu = "OU=Werk'plekken <1>,DC=ad,DC=jansen-zoon,DC=nl");
        var html = await File.ReadAllTextAsync(new PackageLayout((await Build(p)).Folder).Readme);
        Assert.Contains("Jansen &amp; Zo&#246;n B.V.", html);
        Assert.Contains("OU=Werk&#39;&#39;plekken &lt;1&gt;", html);
        Assert.Contains("ICT kan slimmer. Het kan.", html);
        Assert.DoesNotContain("<1>", html);
    }

    [Theory]
    [InlineData("Jansen & Zoön B.V.", "Jansen-Zoön-B-V")]
    [InlineData("../..", "Klant")]
    [InlineData("a/b\\c:d", "a-b-c-d")]
    [InlineData("   ", "Klant")]
    public void Folder_names_are_safe(string customer, string expected) => Assert.Equal(expected, PackageLayout.SafeName(customer));

    [Fact]
    public void Expiry_uses_the_earliest_plausible_date()
    {
        var now = new DateTime(2026, 12, 14, 0, 0, 0, DateTimeKind.Utc);
        var pe = new DateTime(2026, 11, 1, 0, 0, 0, DateTimeKind.Utc);
        Assert.Equal(pe, GetHelpExpiry.BuildDate(now, now.AddDays(-3), pe, null));
        // Hash instead of a time in the PE header of a reproducible build.
        Assert.Equal(now.AddDays(-3), GetHelpExpiry.BuildDate(now, now.AddDays(-3), new DateTime(2087, 1, 1), new DateTime(1980, 1, 1)));
        Assert.Equal(pe.AddDays(90), GetHelpExpiry.Expiry(pe));
        Assert.Null(GetHelpExpiry.ReadLinkTime(new MemoryStream(new byte[200])));
    }

    private static async Task AssertTrustChain(PackageLayout layout)
    {
        var task = XDocument.Load(layout.GpoTasks).Descendants("Arguments").Single().Value;
        Assert.Contains(await PackageManifest.HashAsync(layout.Bootstrap), task);
        Assert.Contains(await PackageManifest.HashAsync(layout.Manifest), task);
        foreach (var file in PackageManifest.Parse(await File.ReadAllTextAsync(layout.Manifest)).Files)
        {
            var path = Path.Combine(layout.Share, file.Path.Replace('\\', Path.DirectorySeparatorChar));
            Assert.Equal(file.Sha256, await PackageManifest.HashAsync(path));
            Assert.Equal(file.Size, new FileInfo(path).Length);
        }

        var inBackup = Directory.EnumerateFiles(layout.GpoBackup, "ScheduledTasks.xml", SearchOption.AllDirectories).Single();
        Assert.Equal(await PackageManifest.HashAsync(inBackup), await PackageManifest.HashAsync(layout.GpoTasks));
        var settings = JsonNode.Parse(await File.ReadAllTextAsync(layout.GpoSettings))!;
        Assert.Equal(await PackageManifest.HashAsync(layout.Manifest), (string)settings["manifestHash"]!);
        Assert.Contains((string)settings["backupId"]!, inBackup);
    }

    private Task<PackageResult> Build(MigrationProfile p, bool includeSource = false)
    {
        var output = Path.Combine(_root, "uit");
        Directory.CreateDirectory(output);
        return Builder().BuildAsync(p, new BuildOptions(output, includeSource), new Progress<BuildProgress>(), CancellationToken.None);
    }

    private PackageBuilder Builder() => new(_payload, _tools, _tools, time: new FixedTime());

    private static void Write(string path, string text)
    {
        path = path.Replace('/', Path.DirectorySeparatorChar);
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        File.WriteAllText(path, text);
    }

    private sealed class FixedTime : TimeProvider
    {
        public override DateTimeOffset GetUtcNow() => new(2026, 12, 14, 9, 0, 0, TimeSpan.Zero);

        public override TimeZoneInfo LocalTimeZone => TimeZoneInfo.Utc;
    }

    private sealed class FakeTools(string folder) : IToolProvider, IOfficeSourceDownloader
    {
        public static readonly DateTime Built = new(2026, 11, 16, 8, 0, 0, DateTimeKind.Utc);

        public bool Fail { get; set; }

        public bool GetHelpFails { get; set; }

        /// <summary>False for the builds that Microsoft offers at the end of 2026.</summary>
        public bool GetHelpExpires { get; set; } = true;

        public string Version { get; set; } = "1";

        public Task<OdtFile> GetOdtAsync(IProgress<BuildProgress> progress, CancellationToken cancel)
        {
            ThrowIfFailing();
            Write(Path.Combine(folder, "setup.exe"), "odt " + Version);
            return Task.FromResult(new OdtFile(Path.Combine(folder, "setup.exe"), Version));
        }

        public Task<GetHelpFiles> GetGetHelpAsync(bool forceDownload, IProgress<BuildProgress> progress, CancellationToken cancel)
        {
            if (GetHelpFails)
            {
                throw new PackageException("Get Help is weg.", "");
            }

            ThrowIfFailing();
            var file = Path.Combine(folder, "gethelp", "GetHelpCmd.exe");
            Write(file, "get help " + Version);
            File.SetLastWriteTimeUtc(file, Built);
            return Task.FromResult(new GetHelpFiles(Path.GetDirectoryName(file)!, Version, Built, GetHelpExpires ? GetHelpExpiry.Expiry(Built) : null, GetHelpExpires));
        }

        public Task<string> DownloadAsync(string setupPath, string configurationXml, string sourcePath, IReadOnlyList<string> languages,
            int architecture, IProgress<BuildProgress> progress, CancellationToken cancel)
        {
            Assert.Contains(sourcePath, XDocument.Parse(configurationXml).Descendants("Add").Single().Attribute("SourcePath")!.Value);
            Write(Path.Combine(sourcePath, "Office", "Data", "v64.cab"), "cab");
            return Task.FromResult("16.0.1.2");
        }

        private void ThrowIfFailing()
        {
            if (Fail)
            {
                throw new PackageException("Downloaden mislukt.", "Controleer de internetverbinding.");
            }
        }
    }
}
