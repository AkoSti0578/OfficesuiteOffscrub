using System.Collections.ObjectModel;
using System.ComponentModel;
using System.IO;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using YS.OfficeMigrator.App.Services;
using YS.OfficeMigrator.Core.Catalog;
using YS.OfficeMigrator.Core.Generators;
using YS.OfficeMigrator.Core.Models;
using YS.OfficeMigrator.Core.Packaging;
using YS.OfficeMigrator.Core.Validation;

namespace YS.OfficeMigrator.App.ViewModels;

/// <summary>Base of the six wizard steps. Views bind straight to the profile; a step only adds what the profile lacks.</summary>
public abstract class StepViewModel(MainViewModel main) : ObservableObject
{
    protected static readonly ProductCatalog Catalog = ProductCatalog.Default;

    public MainViewModel Main { get; } = main;
    public MigrationProfile Profile => Main.Profile;
    protected IDesktop Desktop => Main.Services.Desktop;
}

public sealed partial class ProjectStep(MainViewModel main) : StepViewModel(main)
{
    /// <summary>The domain this computer belongs to, offered when the field is still empty.</summary>
    public string? DetectedDomain { get; } = main.Services.Desktop.DomainName;

    [RelayCommand]
    private void UseDetectedDomain() => Profile.Project.DomainFqdn = DetectedDomain ?? "";

    [RelayCommand]
    private void SuggestLogPath() => ProfileValidator.SuggestLogPath(Profile);

    [RelayCommand]
    private void PickLogo()
    {
        if (Desktop.OpenFile("Klantlogo kiezen", "PNG-afbeelding|*.png") is { } path)
        {
            Profile.Project.CustomerLogoPath = path;
        }
    }

    [RelayCommand]
    private void ClearLogo() => Profile.Project.CustomerLogoPath = null;
}

/// <summary>One row of the matrix: a version with an MSI and a Click-to-Run variant.</summary>
public sealed record MatrixRow(string Name, SetItem? Msi, SetItem? ClickToRun, string? Note)
{
    public string MsiName => $"{Name}, MSI";
    public string ClickToRunName => $"{Name}, Click-to-Run";
}

public sealed partial class RemovalStep : StepViewModel
{
    private readonly List<MatrixRow> _rows;
    private readonly ObservableSet _releases;

    public RemovalStep(MainViewModel main) : base(main)
    {
        _releases = Profile.Removal.Releases;
        _rows = [.. Catalog.Releases.Where(r => r.Technology != OfficeTechnology.Appx).GroupBy(r => r.Name).Select(g => new MatrixRow(g.Key,
            Item(g.FirstOrDefault(r => r.Technology == OfficeTechnology.Msi)), Item(g.FirstOrDefault(r => r.Technology == OfficeTechnology.C2R)),
            g.Select(r => r.Note).FirstOrDefault(n => n is not null)))];
        var store = Catalog.Releases.First(r => r.Technology == OfficeTechnology.Appx);
        Store = new SetItem(_releases, store.Key, store.Name, store.Note);
        Families = [.. Catalog.Families.Select(f => new SetItem(Profile.Removal.Families, f.Key, f.Name,
            f.KeepByDefault ? "Andere software kan hiervan afhankelijk zijn" : null))];
        _releases.CollectionChanged += (_, _) =>
        {
            OnPropertyChanged(nameof(AllMsi));
            OnPropertyChanged(nameof(AllClickToRun));
        };
        OffScrub = new OffScrubLibrary(main.Services, main.Validate);
    }

    public SetItem Store { get; }
    public IReadOnlyList<SetItem> Families { get; }
    public OffScrubLibrary OffScrub { get; }

    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(Rows), nameof(ShowMsi), nameof(ShowClickToRun))]
    public partial string Filter { get; set; } = "Alles";

    public bool ShowMsi => Filter != "Click-to-Run";
    public bool ShowClickToRun => Filter != "MSI";

    public IReadOnlyList<MatrixRow> Rows => [.. _rows.Where(r => ShowMsi && r.Msi is not null || ShowClickToRun && r.ClickToRun is not null)];

    /// <summary>Null when only some versions are selected; the checkbox then shows a dash.</summary>
    public bool? AllMsi { get => State(OfficeTechnology.Msi); set => SetAll(value == true, OfficeTechnology.Msi); }

    public bool? AllClickToRun { get => State(OfficeTechnology.C2R); set => SetAll(value == true, OfficeTechnology.C2R); }

    [RelayCommand]
    private void SelectAll() => SetAll(true, Visible());

    [RelayCommand]
    private void SelectNone() => SetAll(false, Visible());

    private OfficeTechnology[] Visible() => Filter switch
    {
        "MSI" => [OfficeTechnology.Msi],
        "Click-to-Run" => [OfficeTechnology.C2R],
        _ => [OfficeTechnology.Msi, OfficeTechnology.C2R, OfficeTechnology.Appx],
    };

    private SetItem? Item(OfficeRelease? release) => release is null ? null : new SetItem(_releases, release.Key, release.Name, release.Note);

    private bool? State(OfficeTechnology technology)
    {
        var keys = Catalog.Releases.Where(r => r.Technology == technology).Select(r => r.Key).ToList();
        var selected = keys.Count(_releases.Contains);
        return selected == 0 ? false : selected == keys.Count ? true : null;
    }

    private void SetAll(bool selected, params OfficeTechnology[] technologies)
    {
        using (Main.PauseValidation())
        {
            foreach (var release in Catalog.Releases.Where(r => technologies.Contains(r.Technology)))
            {
                _releases.Set(release.Key, selected);
            }
        }
    }
}

/// <summary>The OffScrub scripts: shipped with the app, or supplied by the engineer.</summary>
public sealed partial class OffScrubLibrary : ObservableObject
{
    private readonly AppServices _services;
    private readonly Action _changed;

    public OffScrubLibrary(AppServices services, Action changed)
    {
        (_services, _changed) = (services, changed);
        Refresh();
    }

    [ObservableProperty] public partial bool IsReady { get; private set; }
    [ObservableProperty] public partial bool IsImported { get; private set; }
    [ObservableProperty] public partial string Text { get; private set; } = "";

    [RelayCommand]
    private void Import()
    {
        if (_services.Desktop.PickFolder("Map met de OffScrub-scripts") is not { } folder)
        {
            return;
        }

        var found = PayloadLibrary.OffScrubScripts.ToDictionary(name => name, name => Directory.EnumerateFiles(folder, name, SearchOption.AllDirectories).FirstOrDefault());
        if (found.Any(f => f.Value is null))
        {
            _services.Desktop.Ask("Niet alle scripts gevonden", $"In deze map ontbreken: {string.Join(", ", found.Where(f => f.Value is null).Select(f => f.Key))}.\n\nKies de map waarin alle zeven scripts staan. Submappen worden ook doorzocht.", "Sluiten");
            return;
        }

        Directory.CreateDirectory(_services.OffScrubFolder);
        foreach (var (name, path) in found)
        {
            File.Copy(path!, Path.Combine(_services.OffScrubFolder, name), overwrite: true);
        }

        Refresh();
        _changed();
    }

    private void Refresh()
    {
        var shipped = _services.Payload.HasOffScrub;
        IsImported = !shipped && PayloadLibrary.MissingOffScrubScripts(_services.OffScrubFolder).Count == 0;
        IsReady = shipped || IsImported;
        Text = shipped ? "De OffScrub-scripts van Microsoft zitten ongewijzigd in deze app."
            : IsImported ? "De app gebruikt de scripts die u zelf hebt toegevoegd. Deze app kan niet controleren of ze ongewijzigd zijn; vergelijk ze met een bron die u vertrouwt."
            : "De OffScrub-scripts zitten niet in deze app. Zonder scripts gebruikt de client het verwijderprogramma van Office zelf. Hebt u de scripts van Microsoft, voeg dan de map toe.";
    }
}

public sealed partial class InstallStep : StepViewModel
{
    public InstallStep(MainViewModel main) : base(main)
    {
        Apps = [.. Catalog.Apps.Select(a => new SetItem(Profile.Install.ExcludedApps, a.Id, a.Name, inverted: true))];
        Languages = new LanguageList(Profile.Install.Languages, "Eerste taal");
        SourceLanguages = new LanguageList(Profile.Install.SourceLanguages, null);
        Profile.Install.PropertyChanged += OnInstallChanged;
    }

    public IReadOnlyList<Choice> Products { get; } = [.. Catalog.Suites.Select(s => new Choice(s.Id, s.Name))];
    public IReadOnlyList<Choice> Channels { get; } = [.. Catalog.Channels.Where(c => c.Offered).Select(c => new Choice(c.Key, c.Name, c.Note))];
    public IReadOnlyList<Choice> OptionalModes { get; } =
    [
        new(OptionalProductMode.Never, "Niet installeren"),
        new(OptionalProductMode.WhereInstalled, "Alleen waar het al stond"),
        new(OptionalProductMode.Always, "Altijd"),
    ];
    public IReadOnlyList<Choice> LanguageModes { get; } =
    [
        new(LanguageMode.Fixed, "Vaste talen", "Elke machine krijgt dezelfde talen."),
        new(LanguageMode.MatchOs, "Taal van Windows", "Met de talen hieronder als Office die taal niet kent."),
        new(LanguageMode.MatchPrevious, "Zelfde talen als voorheen", "Vastgelegd vóór het verwijderen. Zonder oude Office gelden de talen hieronder."),
    ];
    public IReadOnlyList<Choice> Sources { get; } =
    [
        new(OfficeSource.ShareThenCdn, "Share, met internet als terugval", "Aanbevolen: snel en zuinig, en werkt ook als de share even weg is."),
        new(OfficeSource.Cdn, "Office CDN (internet)", "Elke machine downloadt zelf ongeveer 4 GB. Handig voor laptops buiten kantoor."),
        new(OfficeSource.Share, "Alleen de share", "Voor netwerken waar werkplekken niet op internet mogen."),
    ];

    public IReadOnlyList<SetItem> Apps { get; }
    public LanguageList Languages { get; }
    public LanguageList SourceLanguages { get; }

    public string? ChannelNote => Catalog.FindChannel(Profile.Install.Channel)?.Note;

    [ObservableProperty] public partial OdtImportResult? ImportResult { get; private set; }
    [ObservableProperty] public partial string? ImportError { get; private set; }

    [RelayCommand]
    private void ImportXml()
    {
        if (Desktop.OpenFile("Configuratie van config.office.com kiezen", "Office-configuratie|*.xml") is not { } path)
        {
            return;
        }

        ImportResult = null;
        ImportError = null;
        try
        {
            var text = File.ReadAllText(path);
            using (Main.PauseValidation())
            {
                ImportResult = OdtConfigImporter.Import(text, Profile.Install, Profile.Removal);
            }

            if (!Profile.Install.Enabled)
            {
                Profile.Install.Enabled = true;
            }
        }
        catch (Exception ex) when (ex is OdtImportException or IOException or UnauthorizedAccessException)
        {
            ImportError = ex.Message;
        }
    }

    [RelayCommand]
    private void ForgetPreserved()
    {
        Profile.Install.PreservedXml = null;
        ImportResult = null;
    }

    private void OnInstallChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName == nameof(InstallOptions.Channel))
        {
            OnPropertyChanged(nameof(ChannelNote));
        }
    }
}

/// <summary>A list of languages with one box to add more.</summary>
public sealed partial class LanguageList : ObservableObject
{
    private readonly ObservableSet _set;
    private readonly string? _firstLabel;

    public LanguageList(ObservableSet set, string? firstLabel)
    {
        (_set, _firstLabel) = (set, firstLabel);
        set.CollectionChanged += (_, _) => Refresh();
        Refresh();
    }

    public sealed record Entry(string Id, string Name, string? Badge, bool CanMoveUp);

    public ObservableCollection<Entry> Items { get; } = [];
    public ObservableCollection<Choice> Available { get; } = [];

    /// <summary>Choosing a language adds it right away, so there is no separate button to forget.</summary>
    public Choice? Added
    {
        get => null;
        set
        {
            if (value?.Value is string id)
            {
                _set.Set(id, true);
            }

            OnPropertyChanged();
        }
    }

    [RelayCommand]
    private void Remove(string id) => _set.Set(id, false);

    [RelayCommand]
    private void MakeFirst(string id) => _set.ReplaceWith([id, .. _set.Where(l => l != id)]);

    private void Refresh()
    {
        Items.Clear();
        foreach (var (id, index) in _set.Select((id, index) => (id, index)))
        {
            Items.Add(new Entry(id, ProductCatalog.Default.FindLanguage(id)?.Name ?? id, index == 0 ? _firstLabel : null, _firstLabel is not null && index > 0));
        }

        Available.Clear();
        foreach (var language in ProductCatalog.Default.Languages.Where(l => !_set.Contains(l.Id)).OrderBy(l => l.Name, StringComparer.CurrentCulture))
        {
            Available.Add(new Choice(language.Id, language.Name));
        }
    }
}

public sealed partial class UserStep : StepViewModel
{
    public UserStep(MainViewModel main) : base(main)
    {
        Days = [.. new[] { (WeekDays.Monday, "Ma"), (WeekDays.Tuesday, "Di"), (WeekDays.Wednesday, "Wo"), (WeekDays.Thursday, "Do"), (WeekDays.Friday, "Vr"), (WeekDays.Saturday, "Za"), (WeekDays.Sunday, "Zo") }
            .Select(d => new DayItem(Profile.User, d.Item1, d.Item2))];
        Profile.User.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName is nameof(UserOptions.Deadline))
            {
                OnPropertyChanged(nameof(DeadlineDate));
                OnPropertyChanged(nameof(DeadlineTime));
                OnPropertyChanged(nameof(DeadlineText));
            }
            else if (e.PropertyName is nameof(UserOptions.WindowStart) or nameof(UserOptions.WindowEnd))
            {
                OnPropertyChanged(e.PropertyName);
                OnPropertyChanged(nameof(WindowText));
            }
        };
    }

    public sealed class DayItem : ObservableObject
    {
        private readonly UserOptions _user;
        private readonly WeekDays _day;

        public DayItem(UserOptions user, WeekDays day, string name)
        {
            (_user, _day, Name) = (user, day, name);
            user.PropertyChanged += (_, e) =>
            {
                if (e.PropertyName == nameof(UserOptions.WindowDays))
                {
                    OnPropertyChanged(nameof(IsSelected));
                }
            };
        }

        public string Name { get; }

        public bool IsSelected
        {
            get => _user.WindowDays.HasFlag(_day);
            set => _user.WindowDays = value ? _user.WindowDays | _day : _user.WindowDays & ~_day;
        }
    }

    public IReadOnlyList<DayItem> Days { get; }

    public IReadOnlyList<TimeOnly> Times { get; } = [.. Enumerable.Range(0, 48).Select(i => new TimeOnly(i / 2, i % 2 * 30))];

    public DateTime? DeadlineDate
    {
        get => Profile.User.Deadline?.Date;
        set => Profile.User.Deadline = value is { } day ? day.Date + (Profile.User.Deadline?.TimeOfDay ?? new TimeSpan(17, 0, 0)) : null;
    }

    public TimeOnly DeadlineTime
    {
        get => Snap(TimeOnly.FromDateTime(Profile.User.Deadline ?? DateTime.Today.AddHours(17)));
        set
        {
            if (Profile.User.Deadline is { } deadline)
            {
                Profile.User.Deadline = deadline.Date + value.ToTimeSpan();
            }
        }
    }

    public string DeadlineText => Profile.User.Deadline is { } d ? d.ToString("dddd d MMMM 'om' HH:mm", System.Globalization.CultureInfo.GetCultureInfo("nl-NL")) : "";

    public TimeOnly WindowStart { get => Snap(Profile.User.WindowStart); set => Profile.User.WindowStart = value; }

    public TimeOnly WindowEnd { get => Snap(Profile.User.WindowEnd); set => Profile.User.WindowEnd = value; }

    public string WindowText
    {
        get
        {
            var length = ProfileValidator.WindowLength(Profile.User);
            return $"Dat is {length.TotalHours:0.#} uur per keer." + (Profile.User.WindowEnd <= Profile.User.WindowStart ? " Het venster loopt door na middernacht en hoort bij de dag waarop het begint." : "");
        }
    }

    [RelayCommand]
    private void SuggestDeadline() => Profile.User.Deadline = ProfileValidator.SuggestDeadline(Main.Services.Now());

    [RelayCommand]
    private void ClearDeadline() => Profile.User.Deadline = null;

    private static TimeOnly Snap(TimeOnly time) => new(time.Hour, time.Minute / 30 * 30);
}

public sealed partial class DeploymentStep : StepViewModel
{
    public DeploymentStep(MainViewModel main) : base(main) => LoadCertificates();

    public ObservableCollection<CheckResult> Checks { get; } = [];
    public ObservableCollection<Choice> Certificates { get; } = [];

    [ObservableProperty] public partial bool IsChecking { get; private set; }

    [RelayCommand]
    private async Task CheckShareAsync()
    {
        IsChecking = true;
        try
        {
            Checks.Clear();
            foreach (var result in await Main.Services.ShareInspector.InspectAsync(Profile.Project))
            {
                Checks.Add(result);
            }
        }
        finally
        {
            IsChecking = false;
        }
    }

    private void LoadCertificates()
    {
        Certificates.Add(new Choice(null, "Niet ondertekenen"));
        foreach (var certificate in Main.Services.FindCertificates())
        {
            Certificates.Add(new Choice(certificate.Thumbprint, certificate.Name));
        }

        // A profile from a colleague may name a certificate this computer does not have. Do not drop it silently.
        if (Profile.Deployment.SigningThumbprint is { Length: > 0 } wanted && Certificates.All(c => !wanted.Equals(c.Value as string, StringComparison.OrdinalIgnoreCase)))
        {
            Certificates.Add(new Choice(wanted, $"Niet op deze computer: {wanted[..Math.Min(8, wanted.Length)]}…"));
        }
    }
}
