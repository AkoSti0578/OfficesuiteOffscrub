using YS.OfficeMigrator.App.Services;
using YS.OfficeMigrator.App.ViewModels;
using YS.OfficeMigrator.Core.Models;
using YS.OfficeMigrator.Core.Packaging;
using YS.OfficeMigrator.Core.Validation;

namespace YS.OfficeMigrator.App.Tests;

/// <summary>Answers questions with a preset button and remembers what was asked.</summary>
internal sealed class FakeDesktop : IDesktop
{
    public List<string> Questions { get; } = [];
    public List<string> Opened { get; } = [];
    public string? Copied { get; private set; }
    public int Answer { get; set; }
    public string? File { get; set; }
    public string? Folder { get; set; }

    public string? DomainName => "bakkerij.local";

    public string? OpenFile(string title, string filter, string? folder = null) => File;

    public string? SaveFile(string title, string filter, string name, string? folder = null) => File;

    public string? PickFolder(string title, string? folder = null) => Folder;

    public int Ask(string title, string text, params string[] buttons)
    {
        Questions.Add(title);
        return Answer;
    }

    public void Open(string path) => Opened.Add(path);

    public void Copy(string text) => Copied = text;
}

internal sealed class FakeInspector : IShareInspector
{
    public Task<IReadOnlyList<CheckResult>> InspectAsync(ProjectOptions project) => Task.FromResult<IReadOnlyList<CheckResult>>(
        [new(CheckLevel.Good, "De share is bereikbaar", ""), new(CheckLevel.Error, "Gewone gebruikers kunnen schrijven", "Haal dit recht weg.")]);
}

/// <summary>No download may happen in a test.</summary>
internal sealed class NoTools : IToolProvider, IOfficeSourceDownloader
{
    public Task<OdtFile> GetOdtAsync(IProgress<BuildProgress> progress, CancellationToken cancel) =>
        throw new PackageException("De Office Deployment Tool kan niet worden opgehaald.", "Controleer de internetverbinding.");

    public Task<GetHelpFiles> GetGetHelpAsync(bool forceDownload, IProgress<BuildProgress> progress, CancellationToken cancel) =>
        throw new PackageException("Get Help kan niet worden opgehaald.", "Controleer de internetverbinding.");

    public Task<string> DownloadAsync(string setupPath, string configurationXml, string sourcePath, IReadOnlyList<string> languages,
        int architecture, IProgress<BuildProgress> progress, CancellationToken cancel) => throw new NotSupportedException();
}

/// <summary>A main view model with fakes around it, and a folder that disappears afterwards.</summary>
internal sealed class TestApp : IDisposable
{
    public static readonly DateTime Now = new(2026, 12, 14, 10, 0, 0);

    public TestApp()
    {
        Root = Directory.CreateTempSubdirectory("ysapp").FullName;
        var payload = new PayloadLibrary(Path.Combine(AppContext.BaseDirectory, "Payload"));
        var tools = new NoTools();
        // The scripts need not be real: nothing here runs them.
        OffScrub = Directory.CreateDirectory(Path.Combine(Root, "offscrub")).FullName;
        foreach (var name in PayloadLibrary.OffScrubScripts)
        {
            File.WriteAllText(Path.Combine(OffScrub, name), "' test");
        }

        Main = new MainViewModel(new AppServices
        {
            Desktop = Desktop,
            ShareInspector = new FakeInspector(),
            Payload = payload,
            Memory = new AppMemory { FilePath = Path.Combine(Root, "app.json"), OutputFolder = Path.Combine(Root, "Uitvoer") },
            OffScrubFolder = OffScrub,
            CreateBuilder = () => new PackageBuilder(payload, tools, tools, null) { OffScrubFolder = OffScrub },
            Now = () => Now,
        });
    }

    public string Root { get; }
    public string OffScrub { get; }
    public FakeDesktop Desktop { get; } = new();
    public MainViewModel Main { get; }
    public GenerateStep Generate
    {
        get
        {
            Main.GoTo(WizardStep.Generate);
            return (GenerateStep)Main.Page;
        }
    }

    public void FillIn(MigrationMode mode = MigrationMode.Production)
    {
        var p = Main.Profile;
        p.Project.CustomerName = "Jansen & Zoön B.V.";
        p.Project.DomainFqdn = "ad.jansen-zoon.nl";
        p.Project.SharePath = @"\\fs01.ad.jansen-zoon.nl\Office$";
        p.Project.LogPath = @"\\fs01.ad.jansen-zoon.nl\OfficeLog$";
        p.Project.Mode = mode;
        p.User.Deadline = Now.AddDays(14);
        p.Deployment.PilotGroup = "GG_Pilot";
    }

    public void Dispose() => Directory.Delete(Root, recursive: true);
}
