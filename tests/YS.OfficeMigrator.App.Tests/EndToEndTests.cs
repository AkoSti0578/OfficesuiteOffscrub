using System.Diagnostics;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
using YS.OfficeMigrator.Core.Models;
using YS.OfficeMigrator.Core.Packaging;

namespace YS.OfficeMigrator.App.Tests;

/// <summary>
/// The package of the app and the client scripts come together here: a generated package runs on this computer with
/// -DryRun, in the Windows PowerShell the clients have. That changes nothing.
/// </summary>
public sealed class EndToEndTests : IDisposable
{
    private static readonly string PowerShell = Path.Combine(Environment.SystemDirectory, "WindowsPowerShell", "v1.0", "powershell.exe");
    private readonly string _folder = Directory.CreateTempSubdirectory("ys e2e é").FullName;

    public void Dispose() => Directory.Delete(_folder, recursive: true);

    [Fact]
    public async Task Admin_scripts_find_every_setting_they_use()
    {
        var layout = await BuildAsync();
        foreach (var (script, file) in new[]
                 {
                     (Path.Combine(layout.Gpo, "Deploy-YSOfficeGpo.ps1"), layout.GpoSettings),
                     (Path.Combine(layout.Gpo, "Remove-YSOfficeGpo.ps1"), layout.GpoSettings),
                     (Path.Combine(layout.Setup, "New-YSOfficeShare.ps1"), layout.ShareSettings),
                 })
        {
            var used = Regex.Matches(await File.ReadAllTextAsync(script, TestContext.Current.CancellationToken), @"\$settings\.(\w+)").Select(m => m.Groups[1].Value).ToHashSet();
            var written = JsonNode.Parse(await File.ReadAllTextAsync(file, TestContext.Current.CancellationToken))!.AsObject().Select(p => p.Key).ToHashSet();
            Assert.NotEmpty(used);
            Assert.Empty(used.Except(written));
        }
    }

    [Fact]
    public async Task Generated_package_runs_through_all_phases()
    {
        var layout = await BuildAsync();

        // Wine has a small stand-in that does nothing.
        Assert.SkipUnless(File.Exists(PowerShell) && new FileInfo(PowerShell).Length > 200_000, "No Windows PowerShell on this computer");
        var client = Path.Combine(layout.Share, "client", "Start-YSMigration.ps1");
        var start = new ProcessStartInfo(PowerShell) { RedirectStandardOutput = true, RedirectStandardError = true, UseShellExecute = false, CreateNoWindow = true };
        foreach (var argument in new[] { "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", client, "-DryRun" })
        {
            start.ArgumentList.Add(argument);
        }

        using var process = Process.Start(start)!;
        var errors = process.StandardError.ReadToEndAsync(TestContext.Current.CancellationToken);
        var output = await process.StandardOutput.ReadToEndAsync(TestContext.Current.CancellationToken);
        await process.WaitForExitAsync(TestContext.Current.CancellationToken);
        TestContext.Current.SendDiagnosticMessage(output);

        Assert.True(process.ExitCode == 0 && (await errors).Length == 0, $"{output}\n{await errors}");
        foreach (var phase in new[] { "1. Voorcontrole", "2. Inventarisatie", "3. Klaarzetten", "4. Gebruiker", "5. Verwijderen", "6. Herstart", "7. Installeren", "8. Controleren", "9. Rapporteren" })
        {
            Assert.Contains(phase, output);
        }

        Assert.Contains("O365ProPlusRetail", output);
    }

    private async Task<PackageLayout> BuildAsync()
    {
        var tools = new LocalTools(_folder);
        var builder = new PackageBuilder(new PayloadLibrary(Path.Combine(AppContext.BaseDirectory, "Payload")), tools, tools);
        var profile = new MigrationProfile();
        profile.Project.CustomerName = "Jansen & Zoön B.V.";
        profile.Project.DomainFqdn = "ad.jansen-zoon.nl";
        // This server answers at once that the share does not exist; an unknown server would take a while.
        profile.Project.SharePath = $@"\\{Environment.MachineName}\YSBestaatNiet$";
        profile.Project.LogPath = $@"\\{Environment.MachineName}\YSBestaatNietLog$";
        profile.Project.Mode = MigrationMode.Production;
        profile.User.Deadline = DateTime.Now.AddDays(14);
        // The build server is a Windows Server.
        profile.Deployment.AllowServers = true;
        var result = await builder.BuildAsync(profile, new BuildOptions(_folder, IncludeOfficeSource: true), new Progress<BuildProgress>(), TestContext.Current.CancellationToken);
        return new PackageLayout(result.Folder);
    }

    /// <summary>Small files in place of the downloads. The dry run starts none of them.</summary>
    private sealed class LocalTools(string folder) : IToolProvider, IOfficeSourceDownloader
    {
        public Task<OdtFile> GetOdtAsync(IProgress<BuildProgress> progress, CancellationToken cancel) =>
            Task.FromResult(new OdtFile(Write(Path.Combine(folder, "odt", "setup.exe")), "16.0.1.1"));

        public Task<GetHelpFiles> GetGetHelpAsync(bool forceDownload, IProgress<BuildProgress> progress, CancellationToken cancel) =>
            Task.FromResult(new GetHelpFiles(Path.GetDirectoryName(Write(Path.Combine(folder, "gethelp", "GetHelpCmd.exe")))!, "1.0.0.0", DateTime.UtcNow.AddDays(-30), null, false));

        public Task<string> DownloadAsync(string setupPath, string configurationXml, string sourcePath, IReadOnlyList<string> languages,
            int architecture, IProgress<BuildProgress> progress, CancellationToken cancel)
        {
            var data = Path.Combine(sourcePath, "Office", "Data");
            string[] files = ["v64.cab", @"16.0.1.1\i640.cab", @"16.0.1.1\stream.x64.x-none.dat", .. languages.Select(l => $@"16.0.1.1\stream.x64.{l}.dat")];
            foreach (var file in files)
            {
                Write(Path.Combine(data, file));
            }

            return Task.FromResult("16.0.1.1");
        }

        private static string Write(string path)
        {
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            File.WriteAllText(path, "test");
            return path;
        }
    }
}
