using System.Collections.ObjectModel;
using System.ComponentModel;
using System.IO;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using YS.OfficeMigrator.App.Services;
using YS.OfficeMigrator.Core;
using YS.OfficeMigrator.Core.Generators;
using YS.OfficeMigrator.Core.Models;
using YS.OfficeMigrator.Core.Packaging;
using YS.OfficeMigrator.Core.Validation;

namespace YS.OfficeMigrator.App.ViewModels;

/// <summary>Everything outside the view models, so tests can replace it.</summary>
public sealed class AppServices
{
    public required IDesktop Desktop { get; init; }
    public required IShareInspector ShareInspector { get; init; }
    public required PayloadLibrary Payload { get; init; }
    public required AppMemory Memory { get; init; }

    /// <summary>Folder for OffScrub scripts the engineer added, when they are not part of the app.</summary>
    public required string OffScrubFolder { get; init; }

    public bool HasOffScrub => Payload.HasOffScrub || PayloadLibrary.MissingOffScrubScripts(OffScrubFolder).Count == 0;

    public required Func<PackageBuilder> CreateBuilder { get; init; }
    public Func<IReadOnlyList<SigningCertificate>> FindCertificates { get; init; } = () => [];
    public Func<DateTime> Now { get; init; } = () => DateTime.Now;
}

/// <summary>A step in the sidebar.</summary>
public sealed partial class StepItem(WizardStep step, string title, string heading, string intro) : ObservableObject
{
    public WizardStep Step { get; } = step;
    public int Number => (int)Step;
    public string Title { get; } = title;
    public string Heading { get; } = heading;
    public string Intro { get; } = intro;

    [ObservableProperty] public partial bool IsActive { get; set; }
    [ObservableProperty] public partial bool IsVisited { get; set; }
    [ObservableProperty] public partial int Errors { get; set; }

    /// <summary>active, error, done or open.</summary>
    [ObservableProperty] public partial string Look { get; set; } = "open";
}

public sealed partial class MainViewModel : ObservableObject
{
    private readonly Dictionary<WizardStep, StepViewModel> _pages = [];
    private int _paused;
    private string _savedText = "";

    public MainViewModel(AppServices services)
    {
        Services = services;
        Dashboard = new DashboardViewModel(services) { Customer = () => (Profile!.Project.CustomerName.Trim(), Profile.Project.CustomerLogoPath) };
        Packages = new PackagesViewModel(this);
        Packages.Reload();
        Profile = new MigrationProfile();
        Load(Profile, null);
    }

    public AppServices Services { get; }
    public DashboardViewModel Dashboard { get; }
    public PackagesViewModel Packages { get; }
    public MigrationProfile Profile { get; private set; }

    public IReadOnlyList<StepItem> Steps { get; } =
    [
        new(WizardStep.Project, "Project", "Voor wie en waar?", "De klant, het domein en de plek op het netwerk. Kies ook wat het pakket mag doen."),
        new(WizardStep.Removal, "Oude Office verwijderen", "Wat moet er weg?", "Vink aan welke versies verwijderd worden. Alles wat niet is aangevinkt, blijft staan. Is iets niet te combineren met Microsoft 365, dan ziet u dat meteen."),
        new(WizardStep.Install, "Microsoft 365 installeren", "Wat komt ervoor terug?", "Rechts ziet u de configuratie die hieruit volgt. Elke machine maakt daar een eigen versie van, passend bij wat er stond."),
        new(WizardStep.User, "Gedrag bij de gebruiker", "Wat merkt de gebruiker?", "Office kan pas vervangen worden als de programma's dicht zijn. Hier bepaalt u hoe netjes en hoe dwingend dat gaat."),
        new(WizardStep.Deployment, "Share en GPO", "Wie krijgt het en hoe?", "De GPO wordt nergens automatisch gekoppeld. Dat gebeurt alleen als u in het script een OU opgeeft en bevestigt."),
        new(WizardStep.Generate, "Controleren en genereren", "Klopt alles?", "Loop de keuzes na. Fouten moeten eerst opgelost zijn, waarschuwingen bevestigt u."),
    ];

    [ObservableProperty] public partial string? ProfilePath { get; private set; }
    [ObservableProperty] public partial bool IsDirty { get; private set; }
    [ObservableProperty] public partial string WindowTitle { get; private set; } = Branding.ProductName;

    /// <summary>The page on screen: a step, the dashboard or the packages.</summary>
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(IsWizard), nameof(IsDashboard), nameof(IsPackages))]
    public partial object Page { get; private set; } = null!;

    [ObservableProperty] public partial StepItem Current { get; private set; } = null!;
    [ObservableProperty] public partial IReadOnlyList<IssueItem> Issues { get; private set; } = [];
    [ObservableProperty] public partial IReadOnlyList<SummaryGroup> Summary { get; private set; } = [];
    [ObservableProperty] public partial string Xml { get; private set; } = "";
    [ObservableProperty] public partial bool ShowXml { get; set; }
    [ObservableProperty] public partial string? Notice { get; set; }

    public bool IsWizard => Page is StepViewModel;
    public bool IsDashboard => Page is DashboardViewModel;
    public bool IsPackages => Page is PackagesViewModel;
    public bool CanGoNext => Current.Step < WizardStep.Generate;
    public bool CanGoBack => Current.Step > WizardStep.Project;
    public string NextText => CanGoNext ? $"Volgende: {Steps[Current.Number].Title}" : "";
    public string ProfileName => ProfilePath is null ? "Nieuw profiel" : Path.GetFileName(ProfilePath).Replace(ProfileStore.Extension, "", StringComparison.OrdinalIgnoreCase);
    public int ErrorCount => Issues.Count(i => i.IsError);
    public int WarningCount => Issues.Count(i => i.Severity == IssueSeverity.Warning);
    public string IssueText => (ErrorCount, WarningCount) switch
    {
        (0, 0) => "Alles is in orde",
        (0, 1) => "1 waarschuwing",
        (0, var w) => $"{w} waarschuwingen",
        (1, 0) => "Nog 1 punt op te lossen",
        (var e, 0) => $"Nog {e} punten op te lossen",
        var (e, w) => $"{e} op te lossen, {w} {(w == 1 ? "waarschuwing" : "waarschuwingen")}",
    };

    /// <summary>Only on an untouched new profile; after that it would be in the way.</summary>
    public bool OffersRecent => ProfilePath is null && !IsDirty && RecentProfiles.Count > 0;

    public IReadOnlyList<Choice> RecentProfiles => [.. Services.Memory.Profiles.Where(File.Exists).Take(6).Select(p => new Choice(p, Path.GetFileName(p).Replace(ProfileStore.Extension, "", StringComparison.OrdinalIgnoreCase), p))];

    #region Navigation

    [RelayCommand]
    public void GoTo(WizardStep step)
    {
        if (Current is not null)
        {
            Current.IsVisited = true;
            Current.IsActive = false;
        }

        Current = Steps[(int)step - 1];
        Current.IsActive = true;
        if (step == WizardStep.Generate)
        {
            foreach (var item in Steps)
            {
                item.IsVisited = true;
            }
        }

        // The last step shows all choices itself, so the pane next to it adds the XML instead of repeating them.
        ShowXml = step is WizardStep.Install or WizardStep.Generate && Profile.Install.Enabled && ProfileValidator.ChangesMachines(Profile);
        Page = GetPage(step);
        Validate();
        OnPropertyChanged(nameof(CanGoNext));
        OnPropertyChanged(nameof(CanGoBack));
        OnPropertyChanged(nameof(NextText));
    }

    [RelayCommand]
    private void Next()
    {
        if (CanGoNext)
        {
            GoTo(Current.Step + 1);
        }
    }

    [RelayCommand]
    private void Back()
    {
        if (CanGoBack)
        {
            GoTo(Current.Step - 1);
        }
    }

    [RelayCommand]
    private void ShowDashboard()
    {
        LeaveWizard();
        if (Dashboard.LogFolder.Length == 0 && PathRules.IsUnc(Profile.Project.LogPath))
        {
            Dashboard.LogFolder = PathRules.Normalize(Profile.Project.LogPath);
        }

        Page = Dashboard;
        if (Dashboard.LogFolder.Length > 0)
        {
            Dashboard.RefreshCommand.Execute(null);
        }
    }

    [RelayCommand]
    private void ShowPackages()
    {
        LeaveWizard();
        Packages.Reload();
        Page = Packages;
    }

    private void LeaveWizard()
    {
        Current.IsActive = false;
        Current.IsVisited = true;
        UpdateSteps();
    }

    private StepViewModel GetPage(WizardStep step)
    {
        if (!_pages.TryGetValue(step, out var page))
        {
            page = step switch
            {
                WizardStep.Project => new ProjectStep(this),
                WizardStep.Removal => new RemovalStep(this),
                WizardStep.Install => new InstallStep(this),
                WizardStep.User => new UserStep(this),
                WizardStep.Deployment => new DeploymentStep(this),
                _ => new GenerateStep(this),
            };
            _pages[step] = page;
        }

        return page;
    }

    #endregion

    #region Validation and summary

    /// <summary>For changes in bulk, such as "select all" or an import: validate once, at the end.</summary>
    public IDisposable PauseValidation()
    {
        _paused++;
        return new Resume(this);
    }

    public void Validate()
    {
        if (_paused > 0)
        {
            return;
        }

        var visited = Steps.ToDictionary(s => s.Step, s => s.IsVisited);
        Issues = [.. ProfileValidator.Validate(Profile, Services.Now(), Services.HasOffScrub)
            .OrderByDescending(i => i.Severity).ThenBy(i => i.Step)
            .Select(i => new IssueItem(i, Current.Step, visited[i.Step], ApplyFix, GoTo))];
        Summary =
        [
            new("Project", WizardStep.Project, ProfileSummary.Project(Profile)),
            new("Verwijderen", WizardStep.Removal, ProfileSummary.Removal(Profile)),
            new("Installeren", WizardStep.Install, ProfileSummary.Install(Profile)),
            new("Gebruiker", WizardStep.User, ProfileSummary.User(Profile)),
            new("Share en GPO", WizardStep.Deployment, ProfileSummary.Deployment(Profile)),
        ];
        Xml = Profile.Install.Enabled ? OdtConfigGenerator.ToText(OdtConfigGenerator.BuildInstall(Profile)) : "";
        ((GenerateStep)GetPage(WizardStep.Generate)).Update(Issues, Summary);
        UpdateSteps();
        OnPropertyChanged(nameof(ErrorCount));
        OnPropertyChanged(nameof(WarningCount));
        OnPropertyChanged(nameof(IssueText));
        IsDirty = ProfileStore.Serialize(Profile) != _savedText;
        OnPropertyChanged(nameof(OffersRecent));
        WindowTitle = $"{(IsDirty ? "● " : "")}{ProfileName} - {Branding.ProductName}";
    }

    private void UpdateSteps()
    {
        foreach (var item in Steps)
        {
            item.Errors = Issues.Count(i => i.IsError && i.Step == item.Step);
            item.Look = item.IsActive ? "active" : !item.IsVisited ? "open" : item.Errors > 0 ? "error" : item.Step == WizardStep.Generate ? "open" : "done";
        }
    }

    private void ApplyFix(QuickFix fix)
    {
        using (PauseValidation())
        {
            fix.Apply(Profile);
        }
    }

    private sealed class Resume(MainViewModel main) : IDisposable
    {
        public void Dispose()
        {
            main._paused--;
            main.Validate();
        }
    }

    #endregion

    #region Profiles

    [RelayCommand]
    private void New()
    {
        if (ConfirmLosingChanges())
        {
            Load(new MigrationProfile(), null);
        }
    }

    [RelayCommand]
    private void Open(string? path)
    {
        if (!ConfirmLosingChanges())
        {
            return;
        }

        path ??= Services.Desktop.OpenFile("Profiel openen", $"Klantprofiel|*{ProfileStore.Extension}|Alle bestanden|*.*", Path.GetDirectoryName(ProfilePath ?? Services.Memory.Profiles.FirstOrDefault()));
        if (path is not null && Read(path) is { } profile)
        {
            Load(profile, path);
            Remember(path);
        }
    }

    /// <summary>Opens the profile inside a package as a new, unsaved profile, so the package itself never changes by accident.</summary>
    public void OpenProfileCopy(string path)
    {
        if (ConfirmLosingChanges() && Read(path) is { } profile)
        {
            Load(profile, null);
            Notice = "Dit is een kopie van het profiel uit het pakket. Sla het op of genereer een nieuw pakket.";
        }
    }

    [RelayCommand]
    private void Save() => TrySave();

    [RelayCommand]
    private void SaveAs() => TrySaveAs();

    /// <summary>False when the engineer cancelled or the file could not be written.</summary>
    public bool TrySave() => ProfilePath is null ? TrySaveAs() : Write(ProfilePath);

    private bool TrySaveAs()
    {
        var name = Profile.Project.CustomerName.Trim() is { Length: > 0 } customer ? PackageLayout.SafeName(customer) : "Klant";
        var path = Services.Desktop.SaveFile("Profiel opslaan", $"Klantprofiel|*{ProfileStore.Extension}", name + ProfileStore.Extension, Path.GetDirectoryName(ProfilePath ?? Services.Memory.Profiles.FirstOrDefault()));
        if (path is null)
        {
            return false;
        }

        return Write(path.EndsWith(ProfileStore.Extension, StringComparison.OrdinalIgnoreCase) ? path : Path.ChangeExtension(path, null) + ProfileStore.Extension);
    }

    /// <summary>Starts a new customer from this one: everything stays, except what belongs to one customer only.</summary>
    [RelayCommand]
    private void Duplicate()
    {
        if (!ConfirmLosingChanges())
        {
            return;
        }

        var copy = ProfileStore.Clone(Profile);
        copy.Project.CustomerName = "";
        copy.Project.DomainFqdn = "";
        copy.Project.SharePath = "";
        copy.Project.LogPath = "";
        copy.Project.CustomerLogoPath = null;
        copy.Project.Mode = MigrationMode.Inventory;
        copy.Deployment.TargetOu = null;
        copy.Deployment.PilotGroup = null;
        copy.Deployment.SecurityFilterGroup = null;
        copy.Install.TenantAssociationKey = null;
        copy.User.Deadline = null;
        copy.User.SupportText = null;
        Load(copy, null);
        Notice = "Kopie gemaakt. De keuzes zijn overgenomen; vul de gegevens van de nieuwe klant in. De modus staat weer op Inventariseren.";
    }

    [RelayCommand]
    private void CopyXml()
    {
        Services.Desktop.Copy(Xml);
        Notice = "De XML staat op het klembord.";
    }

    [RelayCommand]
    private void DismissNotice() => Notice = null;

    /// <summary>False when the engineer wants to stay.</summary>
    public bool ConfirmLosingChanges() => !IsDirty || Services.Desktop.Ask("Wijzigingen opslaan?",
        $"{ProfileName} is gewijzigd en nog niet opgeslagen.", "Opslaan", "Niet opslaan", "Annuleren") switch
        {
            0 => TrySave(),
            1 => true,
            _ => false,
        };

    private MigrationProfile? Read(string path)
    {
        try
        {
            return ProfileStore.Load(path);
        }
        catch (Exception ex) when (ex is ProfileFormatException or IOException or UnauthorizedAccessException)
        {
            Services.Desktop.Ask("Het profiel kan niet geopend worden", $"{path}\n\n{ex.Message}", "Sluiten");
            return null;
        }
    }

    private bool Write(string path)
    {
        try
        {
            ProfileStore.Save(Profile, path);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            Services.Desktop.Ask("Opslaan is mislukt", $"{path}\n\n{ex.Message}\n\nKies een andere map met Opslaan als.", "Sluiten");
            return false;
        }

        _savedText = ProfileStore.Serialize(Profile);
        ProfilePath = path;
        Remember(path);
        Validate();
        return true;
    }

    private void Remember(string path)
    {
        Services.Memory.Remember(Services.Memory.Profiles, path);
        OnPropertyChanged(nameof(RecentProfiles));
    }

    private void Load(MigrationProfile profile, string? path)
    {
        Profile = profile;
        ProfilePath = path;
        Notice = null;
        // A new profile only counts as changed once the engineer types something.
        _savedText = ProfileStore.Serialize(profile);
        _pages.Clear();
        foreach (var section in profile.Sections)
        {
            section.PropertyChanged += OnProfileChanged;
        }

        foreach (var set in new[] { profile.Removal.Releases, profile.Removal.Families, profile.Install.Languages, profile.Install.SourceLanguages, profile.Install.ExcludedApps })
        {
            set.CollectionChanged += (_, _) => OnProfileChanged(null, new PropertyChangedEventArgs(null));
        }

        foreach (var item in Steps)
        {
            item.IsVisited = path is not null;
        }

        OnPropertyChanged(nameof(Profile));
        OnPropertyChanged(nameof(ProfileName));
        GoTo(WizardStep.Project);
    }

    private void OnProfileChanged(object? sender, PropertyChangedEventArgs e) => Validate();

    partial void OnProfilePathChanged(string? value) => OnPropertyChanged(nameof(ProfileName));

    #endregion
}
