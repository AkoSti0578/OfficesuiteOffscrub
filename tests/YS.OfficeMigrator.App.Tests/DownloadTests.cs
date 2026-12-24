using System.Net;
using System.Net.Http;
using System.Security.AccessControl;
using YS.OfficeMigrator.App.Services;
using YS.OfficeMigrator.Core.Generators;
using YS.OfficeMigrator.Core.Packaging;

namespace YS.OfficeMigrator.App.Tests;

/// <summary>
/// The explicit tests download from Microsoft with the code of the app and check the signatures; no program of
/// Office is started. The workflow microsoft-downloads.yml runs them, so a change at Microsoft is noticed before an
/// engineer runs into it. When the facts about Get Help change: update docs/BRONNEN.md and docs/KEUZES.md as well.
/// </summary>
public sealed class DownloadTests : IDisposable
{
    private readonly string _folder = Directory.CreateTempSubdirectory("ys-download").FullName;

    public void Dispose() => Directory.Delete(_folder, recursive: true);

    [Fact(Explicit = true)]
    public async Task Office_deployment_tool_is_signed_by_Microsoft()
    {
        var odt = await Downloads(new HttpClientHandler()).GetOdtAsync(new Progress<BuildProgress>(), TestContext.Current.CancellationToken);
        TestContext.Current.SendDiagnosticMessage($"ODT {odt.Version}, {Authenticode.Verify(odt.SetupPath)}");
        Assert.StartsWith("16.0.", odt.Version);
    }

    [Fact(Explicit = true)]
    public async Task Office_deployment_tool_can_also_come_from_the_download_page()
    {
        var odt = await Downloads(new Without(MicrosoftDownloads.OdtUrl)).GetOdtAsync(new Progress<BuildProgress>(), TestContext.Current.CancellationToken);
        TestContext.Current.SendDiagnosticMessage($"ODT {odt.Version}, {Authenticode.Verify(odt.SetupPath)}");
        Assert.StartsWith("16.0.", odt.Version);
    }

    [Fact(Explicit = true)]
    public async Task Get_help_is_signed_by_Microsoft_and_still_removes_everything_or_nothing()
    {
        var getHelp = await Downloads(new HttpClientHandler()).GetGetHelpAsync(forceDownload: true, new Progress<BuildProgress>(), TestContext.Current.CancellationToken);
        TestContext.Current.SendDiagnosticMessage($"{getHelp}, {Authenticode.Verify(Path.Combine(getHelp.Folder, "GetHelpCmd.exe"))}");
        Assert.InRange(getHelp.BuiltUtc, DateTime.UtcNow.AddYears(-2), DateTime.UtcNow);
        Assert.False(getHelp.SelectsVersion);
        Assert.Null(getHelp.ExpiresUtc);
    }

    [Fact]
    public async Task Blocked_network_gives_a_message_with_a_solution()
    {
        var error = await Assert.ThrowsAsync<PackageException>(() =>
            Downloads(new Without("https://")).GetGetHelpAsync(forceDownload: true, new Progress<BuildProgress>(), TestContext.Current.CancellationToken));
        Assert.Contains("aka.ms", error.Solution);
    }

    [Fact]
    public void Permissions_in_the_gpo_backup_are_valid_and_contain_no_domain_groups()
    {
        var descriptor = new RawSecurityDescriptor(GpoGenerator.SecurityDescriptor.Split(' ').Select(b => Convert.ToByte(b, 16)).ToArray(), 0);
        // Authenticated users (apply), domain controllers, authenticated users (read), SYSTEM and the creator.
        Assert.Equal(["S-1-5-11", "S-1-5-9", "S-1-5-11", "S-1-5-18", "S-1-3-0"],
            descriptor.DiscretionaryAcl!.Cast<QualifiedAce>().Select(ace => ace.SecurityIdentifier.Value));
    }

    private MicrosoftDownloads Downloads(HttpMessageHandler handler) => new(new HttpClient(handler), _folder);

    /// <summary>A network on which one address does not work.</summary>
    private sealed class Without(string address) : DelegatingHandler(new HttpClientHandler())
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken) =>
            request.RequestUri!.AbsoluteUri.StartsWith(address, StringComparison.Ordinal)
                ? Task.FromResult(new HttpResponseMessage(HttpStatusCode.Forbidden))
                : base.SendAsync(request, cancellationToken);
    }
}
