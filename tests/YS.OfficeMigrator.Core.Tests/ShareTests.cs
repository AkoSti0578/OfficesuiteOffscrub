using YS.OfficeMigrator.Core.Packaging;
using YS.OfficeMigrator.Core.Validation;

namespace YS.OfficeMigrator.Core.Tests;

public sealed class ShareTests : IDisposable
{
    private const string Computers = "S-1-5-21-1-2-3-515";
    private const string Admins = "S-1-5-21-1-2-3-512";
    private const int FullControl = 0x1F01FF;
    private const int ReadAndExecute = 0x1200A9;
    private readonly string _root = Directory.CreateTempSubdirectory("ysshare ").FullName;

    public void Dispose() => Directory.Delete(_root, recursive: true);

    [Fact]
    public void Good_package_folder_has_no_problems() =>
        Assert.All(ShareRights.JudgePackageFolder([new(Admins, "Beheerders", FullControl, true), new(Computers, "Domeincomputers", ReadAndExecute, true)]),
            r => Assert.Equal(CheckLevel.Good, r.Level));

    [Theory]
    [InlineData("S-1-1-0")]
    [InlineData("S-1-5-11")]
    [InlineData("S-1-5-32-545")]
    [InlineData("S-1-5-21-1-2-3-513")]
    [InlineData(Computers)]
    public void Broad_group_that_can_write_is_an_error(string sid)
    {
        var results = ShareRights.JudgePackageFolder([new(sid, "Groep", FullControl, true)]);
        Assert.Contains(results, r => r.Level == CheckLevel.Error && r.Detail.Contains("Groep", StringComparison.Ordinal));
    }

    [Theory]
    [InlineData(0x2)] // create files
    [InlineData(0x4)] // append
    [InlineData(0x40)] // delete children
    [InlineData(0x10000)] // delete
    [InlineData(0x40000)] // change permissions
    [InlineData(0x80000)] // take ownership
    [InlineData(0x40000000)] // generic write
    public void Every_kind_of_writing_counts(int right) =>
        Assert.Contains(ShareRights.JudgePackageFolder([new("S-1-5-11", "Iedereen", right, true)]), r => r.Level == CheckLevel.Error && r.Title.Contains("schrijven", StringComparison.Ordinal));

    [Fact]
    public void Denied_rights_are_not_granted_rights() =>
        Assert.DoesNotContain(ShareRights.JudgePackageFolder([new("S-1-5-11", "Iedereen", FullControl, false), new(Computers, "C", ReadAndExecute, true)]), r => r.Level == CheckLevel.Error);

    [Fact]
    public void Computers_must_be_able_to_read() =>
        Assert.Contains(ShareRights.JudgePackageFolder([new(Admins, "Beheerders", FullControl, true)]), r => r.Level == CheckLevel.Error && r.Title.Contains("lezen", StringComparison.Ordinal));

    [Fact]
    public void Log_folder_accepts_new_files_and_hides_the_others()
    {
        AccessEntry create = new(Computers, "Domeincomputers", 0x100000 | 0x2 | 0x80 | 0x20, true);
        AccessEntry owner = new("S-1-3-0", "Maker", 0x1301BF, true, InheritOnly: true);
        Assert.All(ShareRights.JudgeLogFolder([create, owner]), r => Assert.Equal(CheckLevel.Good, r.Level));
        Assert.Contains(ShareRights.JudgeLogFolder([create with { Rights = 0x1301BF }]), r => r.Level == CheckLevel.Warning);
        Assert.Contains(ShareRights.JudgeLogFolder([owner]), r => r.Level == CheckLevel.Error);
    }

    [Fact]
    public async Task Publishing_copies_repairs_and_names_left_overs()
    {
        var (package, share) = await CreatePackageAsync();
        Write(Path.Combine(share, "client", "app.ps1"), "oud");
        Write(Path.Combine(share, "vorig.txt"), "van een eerder pakket");
        Write(Path.Combine(share, "STOP"), "");
        var left = await PackagePublisher.PublishAsync(package, share, new Progress<BuildProgress>(), CancellationToken.None);
        Assert.Equal(["vorig.txt"], left);
        foreach (var file in new[] { "manifest.json", "bootstrap.ps1", "client/app.ps1", "GetHelp/GetHelpCmd.exe" })
        {
            Assert.Equal(File.ReadAllBytes(Path.Combine(package, "1_Share", file)), File.ReadAllBytes(Path.Combine(share, file)));
        }

        Assert.Equal(new DateTime(2026, 11, 1, 8, 0, 0, DateTimeKind.Utc), File.GetLastWriteTimeUtc(Path.Combine(share, "GetHelp", "GetHelpCmd.exe")));
        Assert.Empty(Directory.EnumerateFiles(share, "*.nieuw", SearchOption.AllDirectories));
    }

    [Fact]
    public async Task Publishing_a_damaged_package_never_replaces_the_manifest()
    {
        var (package, share) = await CreatePackageAsync();
        Write(Path.Combine(share, "manifest.json"), "vorige");
        Write(Path.Combine(package, "1_Share", "client", "app.ps1"), "na het genereren gewijzigd");
        await Assert.ThrowsAsync<PackageException>(() => PackagePublisher.PublishAsync(package, share, new Progress<BuildProgress>(), CancellationToken.None));
        Assert.Equal("vorige", File.ReadAllText(Path.Combine(share, "manifest.json")));
    }

    [Fact]
    public async Task Publishing_needs_a_reachable_share()
    {
        var (package, _) = await CreatePackageAsync();
        var error = await Assert.ThrowsAsync<PackageException>(() => PackagePublisher.PublishAsync(package, Path.Combine(_root, "weg"), new Progress<BuildProgress>(), CancellationToken.None));
        Assert.Contains("New-YSOfficeShare", error.Solution, StringComparison.Ordinal);
    }

    private async Task<(string Package, string Share)> CreatePackageAsync()
    {
        var package = Path.Combine(_root, "pakket");
        var source = Path.Combine(package, "1_Share");
        Write(Path.Combine(source, "bootstrap.ps1"), "bootstrap");
        Write(Path.Combine(source, "client", "app.ps1"), "nieuw");
        Write(Path.Combine(source, "GetHelp", "GetHelpCmd.exe"), "exe");
        File.SetLastWriteTimeUtc(Path.Combine(source, "GetHelp", "GetHelpCmd.exe"), new DateTime(2026, 11, 1, 8, 0, 0, DateTimeKind.Utc));
        var manifest = await PackageManifest.CreateAsync(source, Guid.NewGuid(), DateTime.UtcNow);
        Write(Path.Combine(source, "manifest.json"), manifest.ToJson());
        var share = Path.Combine(_root, "share");
        Directory.CreateDirectory(share);
        return (package, share);
    }

    private static void Write(string path, string text)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        File.WriteAllText(path, text);
    }
}
