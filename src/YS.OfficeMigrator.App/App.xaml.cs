using System.IO;
using System.Net.Http;
using System.Windows;
using System.Windows.Markup;
using System.Windows.Threading;
using YS.OfficeMigrator.App.Services;
using YS.OfficeMigrator.App.ViewModels;
using YS.OfficeMigrator.Core;
using YS.OfficeMigrator.Core.Packaging;
using YS.OfficeMigrator.Core.Validation;

namespace YS.OfficeMigrator.App;

/// <summary>
/// Start: YS.OfficeMigrator.exe [profile] [--stap 1..6] [--voortgang [log folder]] [--pakketten]
/// </summary>
public partial class App : Application
{
    /// <summary>The tests need the resources of the application, but not its window.</summary>
    internal bool OpensWindow { get; init; } = true;

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);
        if (!OpensWindow)
        {
            return;
        }

        DispatcherUnhandledException += OnUnhandledException;
        UseDutch();
        var main = new MainViewModel(CreateServices());
        var window = new MainWindow { DataContext = main };
        MainWindow = window;
        window.Show();
        Handle(main, e.Args);
    }

    /// <summary>Dates and numbers in Dutch, whatever the regional settings of this computer are.</summary>
    internal static void UseDutch()
    {
        var dutch = System.Globalization.CultureInfo.GetCultureInfo("nl-NL");
        System.Globalization.CultureInfo.DefaultThreadCurrentCulture = System.Globalization.CultureInfo.CurrentCulture = dutch;
        FrameworkElement.LanguageProperty.OverrideMetadata(typeof(FrameworkElement), new FrameworkPropertyMetadata(XmlLanguage.GetLanguage(dutch.IetfLanguageTag)));
    }

    private static AppServices CreateServices()
    {
        var data = AppMemory.Folder;
        var payload = new PayloadLibrary(Path.Combine(AppContext.BaseDirectory, "Payload"));
        var offScrub = Path.Combine(data, "OffScrub");
        var http = new HttpClient(new HttpClientHandler { UseDefaultCredentials = true }) { Timeout = TimeSpan.FromMinutes(30) };
        http.DefaultRequestHeaders.UserAgent.ParseAdd($"YSOfficeMigrator/{Branding.Version}");
        var downloads = new MicrosoftDownloads(http, Path.Combine(data, "Cache"));
        return new AppServices
        {
            Desktop = new Desktop(),
            ShareInspector = new ShareInspector(),
            Payload = payload,
            Memory = AppMemory.Load(Path.Combine(data, "app.json")),
            OffScrubFolder = offScrub,
            CreateBuilder = () => new PackageBuilder(payload, downloads, new OfficeFiles(), new ScriptSigner(Path.Combine(AppContext.BaseDirectory, "Tools"))) { OffScrubFolder = offScrub },
            FindCertificates = ScriptSigner.FindCertificates,
        };
    }

    private static void Handle(MainViewModel main, string[] arguments)
    {
        for (var i = 0; i < arguments.Length; i++)
        {
            var next = i + 1 < arguments.Length && !arguments[i + 1].StartsWith("--", StringComparison.Ordinal) ? arguments[i + 1] : null;
            switch (arguments[i])
            {
                case "--stap" when int.TryParse(next, out var step) && Enum.IsDefined((WizardStep)step):
                    main.GoTo((WizardStep)step);
                    i++;
                    break;
                case "--voortgang":
                    main.Dashboard.LogFolder = next ?? main.Dashboard.LogFolder;
                    main.ShowDashboardCommand.Execute(null);
                    i += next is null ? 0 : 1;
                    break;
                case "--pakketten":
                    main.ShowPackagesCommand.Execute(null);
                    break;
                case var path when File.Exists(path):
                    main.OpenCommand.Execute(Path.GetFullPath(path));
                    break;
            }
        }
    }

    private void OnUnhandledException(object sender, DispatcherUnhandledExceptionEventArgs e)
    {
        // The profile is still in memory, so keep running and let the engineer save.
        e.Handled = true;
        var log = Path.Combine(AppMemory.Folder, "fouten.log");
        try
        {
            Directory.CreateDirectory(AppMemory.Folder);
            File.AppendAllText(log, $"{DateTime.Now:s} {Branding.Version}{Environment.NewLine}{e.Exception}{Environment.NewLine}{Environment.NewLine}");
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            log = "(niet op te slaan)";
        }

        Views.QuestionWindow.Show("Er ging iets mis", $"{e.Exception.Message}\n\nUw profiel is nog open. Sla het op en probeer het opnieuw. De details staan in:\n{log}", "Sluiten");
    }
}
