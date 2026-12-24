using System.Collections.ObjectModel;
using System.IO;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using YS.OfficeMigrator.App.Services;
using YS.OfficeMigrator.Core.Reporting;

namespace YS.OfficeMigrator.App.ViewModels;

/// <summary>One state in the bar and in the row of counters. Clicking it filters the table.</summary>
public sealed partial class StateTile(StateStyle style) : ObservableObject
{
    public StateStyle Style { get; } = style;
    public string Name => Style.Name;
    public string Explanation => Style.Explanation;
    public string Color => Style.Color;

    [ObservableProperty] public partial int Count { get; set; }
    [ObservableProperty] public partial bool IsSelected { get; set; }
}

public sealed record TimelineRow(string Time, string Phase, string Message, bool IsError, bool IsWarning);

public sealed class MachineRow(MachineStatus status, DateTime nowUtc)
{
    public MachineStatus Status { get; } = status;
    public StateStyle Style { get; } = StatePresentation.Of(status.State);
    public string Computer => Status.Computer;
    public string State => Style.Name;
    public string Color => Style.Color;

    /// <summary>Most urgent first.</summary>
    public int Urgency => (int)MachineState.Critical - (int)Status.State;
    public string Phase => StatePresentation.Phase(Status.Phase);
    public string Message => Status.Message;
    public DateTime Updated => Status.UpdatedUtc.ToLocalTime();
    public string UpdatedText => Ago(nowUtc - Status.UpdatedUtc);
    public bool IsStale => Status.IsStale(nowUtc);
    public string? StaleText => Status.SilentSinceRemoval ? "Het verwijderen was begonnen en daarna heeft deze machine meer dan vier uur niets gemeld. Controleer of ze aanstaat en op het netwerk zit: de gebruiker heeft misschien geen Office."
        : IsStale ? "Deze machine heeft al meer dan twee dagen niets gemeld. Staat ze uit, of is ze niet op het netwerk?" : null;
    public string Before => Join(Status.Before);
    public string After => Join(Status.After);
    public string Windows => Status.Os is { } os ? $"{os.Name} ({os.Build})" : "Onbekend";
    public string AddIns => string.Join(", ", Status.AddIns32);
    public string? NextAttempt => Status.NextAttemptUtc is { } next && Status.State is MachineState.Waiting or MachineState.Critical ? $"Volgende poging: {Status.NextAttemptUtc?.ToLocalTime():dddd HH:mm}" : null;

    public IReadOnlyList<TimelineRow> Timeline { get; } = [.. status.Timeline.OrderByDescending(t => t.Utc)
        .Select(t => new TimelineRow(t.Utc.ToLocalTime().ToString("dd-MM HH:mm", System.Globalization.CultureInfo.InvariantCulture), StatePresentation.Phase(t.Phase), t.Message, t.Level == "error", t.Level == "warning"))];

    public bool Matches(string text) => text.Length == 0 ||
        new[] { Computer, State, Phase, Message, Before, After, Windows, Status.LastError?.Message }.Any(v => v?.Contains(text, StringComparison.CurrentCultureIgnoreCase) == true);

    private static string Join(IReadOnlyList<InstalledOffice> products) => products.Count == 0 ? "Geen Office" : CsvExport.Products(products);

    private static string Ago(TimeSpan age) => age.TotalMinutes switch
    {
        < 2 => "zojuist",
        < 60 => $"{age.TotalMinutes:0} minuten geleden",
        < 120 => "een uur geleden",
        < 1440 => $"{age.TotalHours:0} uur geleden",
        < 2880 => "gisteren",
        _ => $"{age.TotalDays:0} dagen geleden",
    };
}

public sealed partial class DashboardViewModel : ObservableObject
{
    private readonly AppServices _services;
    private readonly StatusReader _reader = new() { OwnerCheck = StatusFileOwner.Check };
    private StatusSnapshot _snapshot = StatusSnapshot.Empty;
    private List<MachineRow> _all = [];

    public DashboardViewModel(AppServices services)
    {
        _services = services;
        LogFolder = services.Memory.LogFolder ?? "";
        Tiles = [.. StatePresentation.All.Select(s => new StateTile(s))];
    }

    public IReadOnlyList<StateTile> Tiles { get; }
    public ObservableCollection<MachineRow> Machines { get; } = [];
    public ObservableCollection<string> Problems { get; } = [];

    /// <summary>Name on the customer report; follows the open profile.</summary>
    public Func<(string Customer, string? LogoPath)> Customer { get; init; } = () => ("", null);

    [ObservableProperty] public partial string LogFolder { get; set; }
    [ObservableProperty] public partial string Search { get; set; } = "";
    [ObservableProperty] public partial MachineRow? Selected { get; set; }
    [ObservableProperty] public partial string? Error { get; private set; }
    [ObservableProperty] public partial string? Info { get; private set; }
    [ObservableProperty] public partial bool IsLoaded { get; private set; }
    [ObservableProperty] public partial int Total { get; private set; }
    [ObservableProperty] public partial string ReadText { get; private set; } = "";
    [ObservableProperty] public partial string DoneText { get; private set; } = "";
    [ObservableProperty] public partial bool HasNothing { get; private set; }

    /// <summary>Refreshed by the view every half minute while the page is open.</summary>
    [ObservableProperty] public partial bool AutoRefresh { get; set; } = true;

    partial void OnSearchChanged(string value) => ApplyFilter();

    [RelayCommand]
    private void PickFolder()
    {
        if (_services.Desktop.PickFolder("Logmap kiezen", LogFolder) is { } folder)
        {
            LogFolder = folder;
            RefreshCommand.Execute(null);
        }
    }

    [RelayCommand]
    private async Task RefreshAsync()
    {
        var folder = LogFolder.Trim();
        if (folder.Length == 0)
        {
            Error = "Kies eerst de logmap van deze klant.";
            return;
        }

        try
        {
            _snapshot = await Task.Run(() => _reader.Read(folder));
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            Error = ex is UnauthorizedAccessException ? $"U mag de logmap {folder} niet lezen. Voeg uw account toe aan de beheergroep van de share." : ex.Message;
            return;
        }

        Error = null;
        IsLoaded = true;
        if (_services.Memory.LogFolder != folder)
        {
            _services.Memory.LogFolder = folder;
            _services.Memory.Save();
        }

        Show();
    }

    [RelayCommand]
    private void Toggle(StateTile tile)
    {
        tile.IsSelected = !tile.IsSelected;
        ApplyFilter();
    }

    [RelayCommand]
    private void ClearFilter()
    {
        foreach (var tile in Tiles)
        {
            tile.IsSelected = false;
        }

        Search = "";
        ApplyFilter();
    }

    [RelayCommand]
    private void ExportCsv()
    {
        if (_services.Desktop.SaveFile("Exporteren naar CSV", "CSV-bestand|*.csv", $"{ReportName()}.csv") is { } path)
        {
            Save(path, () => CsvExport.Save(path, Machines.Select(m => m.Status)), $"{Machines.Count} machines opgeslagen in {path}.");
        }
    }

    [RelayCommand]
    private void ExportReport()
    {
        if (_services.Desktop.SaveFile("Klantrapport opslaan", "HTML-rapport|*.html", $"{ReportName()}.html") is not { } path)
        {
            return;
        }

        var (customer, logo) = Customer();
        Save(path, () => File.WriteAllText(path, CustomerReport.Build(customer.Length > 0 ? customer : "Onbekende klant", _snapshot, _services.Now(), File.Exists(logo) ? File.ReadAllBytes(logo) : null),
            new System.Text.UTF8Encoding(true)), $"Rapport opgeslagen in {path}.");
        if (Error is null)
        {
            _services.Desktop.Open(path);
        }
    }

    [RelayCommand]
    private void CopyDetails()
    {
        if (Selected is { } m)
        {
            _services.Desktop.Copy(string.Join(Environment.NewLine, new[] { $"{m.Computer}: {m.State}", m.Message, $"Windows: {m.Windows}", $"Vooraf: {m.Before}", $"Nu: {m.After}", "" }
                .Concat(m.Timeline.Select(t => $"{t.Time}  {t.Phase,-15} {t.Message}"))));
            Info = $"Gegevens van {m.Computer} gekopieerd.";
        }
    }

    private void Save(string path, Action write, string done)
    {
        try
        {
            write();
            (Error, Info) = (null, done);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            (Error, Info) = ($"Opslaan in {path} is mislukt: {ex.Message} Staat het bestand nog open in Excel?", null);
        }
    }

    private string ReportName()
    {
        var customer = Customer().Customer;
        return $"{(customer.Length > 0 ? Core.Packaging.PackageLayout.SafeName(customer) + "_" : "")}Office-migratie_{_services.Now():yyyy-MM-dd}";
    }

    private void Show()
    {
        var now = _services.Now().ToUniversalTime();
        _all = [.. _snapshot.Machines.Select(m => new MachineRow(m, now))];
        foreach (var tile in Tiles)
        {
            tile.Count = _snapshot.Count(tile.Style.State);
        }

        Total = _all.Count;
        HasNothing = Total == 0;
        var done = _snapshot.Count(MachineState.Completed);
        DoneText = Total == 0 ? "" : $"{done} van {Total} klaar ({100.0 * done / Total:0}%)";
        ReadText = $"Bijgewerkt om {_services.Now():HH:mm:ss}";
        Problems.Clear();
        foreach (var problem in _snapshot.Problems)
        {
            Problems.Add(problem);
        }

        ApplyFilter();
    }

    private void ApplyFilter()
    {
        var states = Tiles.Where(t => t.IsSelected).Select(t => t.Style.State).ToHashSet();
        var selected = Selected?.Computer;
        var rows = _all.Where(m => (states.Count == 0 || states.Contains(m.Status.State)) && m.Matches(Search.Trim())).OrderBy(m => m.Urgency).ThenBy(m => m.Computer, StringComparer.OrdinalIgnoreCase).ToList();
        Machines.Clear();
        foreach (var row in rows)
        {
            Machines.Add(row);
        }

        Selected = Machines.FirstOrDefault(m => m.Computer == selected);
    }
}
