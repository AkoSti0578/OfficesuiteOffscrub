using System.Collections.ObjectModel;
using System.IO;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using YS.OfficeMigrator.App.Services;
using YS.OfficeMigrator.Core.Generators;
using YS.OfficeMigrator.Core.Models;
using YS.OfficeMigrator.Core.Packaging;
using YS.OfficeMigrator.Core.Validation;

namespace YS.OfficeMigrator.App.ViewModels;

/// <summary>A long task with progress and a cancel button. One runs at a time.</summary>
public sealed partial class WorkItem : ObservableObject
{
    private CancellationTokenSource? _cancel;

    [ObservableProperty]
    [NotifyCanExecuteChangedFor(nameof(CancelCommand))]
    public partial bool IsRunning { get; private set; }

    [ObservableProperty] public partial string Message { get; private set; } = "";
    [ObservableProperty] public partial double Percent { get; private set; }
    [ObservableProperty] public partial bool IsUnknown { get; private set; }
    [ObservableProperty] public partial string? Error { get; private set; }
    [ObservableProperty] public partial string? Solution { get; private set; }

    /// <summary>Returns the result, or null when it failed or was cancelled; the reason is then in Error and Solution.</summary>
    public async Task<T?> RunAsync<T>(string message, Func<IProgress<BuildProgress>, CancellationToken, Task<T>> work) where T : class
    {
        (Error, Solution, Message, Percent, IsUnknown, IsRunning) = (null, null, message, 0, true, true);
        _cancel = new CancellationTokenSource();
        try
        {
            var progress = new Progress<BuildProgress>(p => (Message, Percent, IsUnknown) = (p.Message, (p.Fraction ?? 0) * 100, p.Fraction is null));
            var token = _cancel.Token;
            return await Task.Run(() => work(progress, token), CancellationToken.None);
        }
        catch (OperationCanceledException) when (_cancel.IsCancellationRequested)
        {
            Error = "Geannuleerd. Er is niets achtergebleven.";
        }
        catch (PackageException ex)
        {
            (Error, Solution) = (ex.Message, ex.Solution);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ProfileFormatException or TaskCanceledException)
        {
            (Error, Solution) = (ex.Message, "Controleer het pad, de vrije schijfruimte en uw rechten, en probeer het opnieuw.");
        }
        finally
        {
            IsRunning = false;
            _cancel.Dispose();
            _cancel = null;
        }

        return null;
    }

    [RelayCommand(CanExecute = nameof(IsRunning))]
    private void Cancel() => _cancel?.Cancel();
}

public sealed partial class GenerateStep : StepViewModel
{
    private string _confirmedFor = "";

    public GenerateStep(MainViewModel main) : base(main)
    {
        OutputFolder = main.Services.Memory.OutputFolder ?? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments), "Office-migraties");
        Work.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName == nameof(WorkItem.IsRunning))
            {
                GenerateCommand.NotifyCanExecuteChanged();
                OnPropertyChanged(nameof(BlockedText));
            }
        };
    }

    public WorkItem Work { get; } = new();
    public ObservableCollection<IssueItem> Errors { get; } = [];
    public ObservableCollection<IssueItem> Warnings { get; } = [];
    public IReadOnlyList<SummaryGroup> Groups { get; private set; } = [];

    [ObservableProperty] public partial string OutputFolder { get; set; }
    [ObservableProperty] public partial bool IncludeOfficeSource { get; set; } = true;
    [ObservableProperty] public partial PackageResult? Result { get; private set; }
    [ObservableProperty] public partial string? PublishText { get; private set; }

    /// <summary>One confirmation for all warnings. It lapses as soon as there is a warning the engineer has not seen.</summary>
    [ObservableProperty]
    [NotifyCanExecuteChangedFor(nameof(GenerateCommand))]
    [NotifyPropertyChangedFor(nameof(BlockedText))]
    public partial bool WarningsConfirmed { get; set; }

    public bool UsesShareSource => Profile.Install is { Enabled: true, Source: not OfficeSource.Cdn } && ProfileValidator.ChangesMachines(Profile);

    public string SourceText
    {
        get
        {
            var languages = OdtConfigGenerator.SourceLanguages(Profile.Install).Count;
            var size = $"ongeveer {OfficeFiles.EstimateBytes(languages) / 1e9:0} GB";
            return Profile.Install.Source == OfficeSource.Share
                ? $"Nodig, want machines mogen alleen de share gebruiken ({size})."
                : $"Zo hoeven machines Office niet van internet te halen ({size}). Zonder deze bestanden gebruiken ze het Office CDN.";
        }
    }

    public string ConfirmText => Warnings.Count == 1 ? "Ik heb de waarschuwing gelezen en wil doorgaan" : $"Ik heb de {Warnings.Count} waarschuwingen gelezen en wil doorgaan";

    /// <summary>Why the button is grey.</summary>
    public string? BlockedText => Work.IsRunning ? null
        : Errors.Count == 1 ? "Los eerst het punt hierboven op."
        : Errors.Count > 1 ? $"Los eerst de {Errors.Count} punten hierboven op."
        : Warnings.Count > 0 && !WarningsConfirmed ? "Bevestig eerst de waarschuwingen hierboven."
        : null;

    public string WarningsKey => string.Join('|', Warnings.Select(w => w.Code + w.Title));

    public void Update(IReadOnlyList<IssueItem> issues, IReadOnlyList<SummaryGroup> groups)
    {
        Replace(Errors, issues.Where(i => i.Severity == IssueSeverity.Error));
        Replace(Warnings, issues.Where(i => i.Severity == IssueSeverity.Warning));
        Groups = groups;
        if (WarningsKey != _confirmedFor)
        {
            _confirmedFor = WarningsKey;
            WarningsConfirmed = false;
        }

        OnPropertyChanged(nameof(Groups));
        OnPropertyChanged(nameof(BlockedText));
        OnPropertyChanged(nameof(ConfirmText));
        OnPropertyChanged(nameof(UsesShareSource));
        OnPropertyChanged(nameof(SourceText));
        GenerateCommand.NotifyCanExecuteChanged();
    }

    [RelayCommand]
    private void PickOutput()
    {
        if (Desktop.PickFolder("Map voor het pakket", OutputFolder) is { } folder)
        {
            OutputFolder = folder;
        }
    }

    private bool CanGenerate() => !Work.IsRunning && Errors.Count == 0 && (Warnings.Count == 0 || WarningsConfirmed);

    [RelayCommand(CanExecute = nameof(CanGenerate))]
    private async Task GenerateAsync()
    {
        Result = null;
        PublishText = null;
        // Time passes while the wizard is open; the deadline may have become the past.
        Main.Validate();
        if (!CanGenerate())
        {
            return;
        }

        var options = new BuildOptions(OutputFolder, UsesShareSource && IncludeOfficeSource);
        var builder = Main.Services.CreateBuilder();
        Result = await Work.RunAsync("Pakket maken", (progress, cancel) => builder.BuildAsync(Profile, options, progress, cancel));
        if (Result is not null)
        {
            Main.Services.Memory.OutputFolder = OutputFolder;
            Main.Services.Memory.Remember(Main.Services.Memory.Packages, Result.Folder);
            Main.Packages.Reload();
        }
    }

    [RelayCommand]
    private void OpenFolder() => Desktop.Open(Result!.Folder);

    [RelayCommand]
    private void OpenReadme() => Desktop.Open(new PackageLayout(Result!.Folder).Readme);

    [RelayCommand]
    private async Task PublishAsync() => PublishText = await Publish(Main, Work, Result!.Folder, Profile.Project.SharePath);

    internal static async Task<string?> Publish(MainViewModel main, WorkItem work, string folder, string share)
    {
        if (main.Services.Desktop.Ask("Pakket op de share zetten?",
            $"De inhoud van 1_Share wordt gekopieerd naar:\n{share}\n\nStaat er al een ander pakket, dan wachten machines tot u ook de nieuwe GPO hebt geïmporteerd.", "Kopiëren", "Annuleren") != 0)
        {
            return null;
        }

        var left = await work.RunAsync("Kopiëren naar de share", (progress, cancel) => PackagePublisher.PublishAsync(folder, share, progress, cancel));
        return left is null ? null
            : "Het pakket staat op de share en alle controlegetallen kloppen. Importeer nu de GPO met 2_GPO\\Deploy-YSOfficeGpo.ps1." +
              (left.Count == 0 ? "" : $" Er staan nog {left.Count} bestanden van een eerder pakket; die worden niet gebruikt en mogen weg.");
    }

    private static void Replace(ObservableCollection<IssueItem> target, IEnumerable<IssueItem> items)
    {
        target.Clear();
        foreach (var item in items)
        {
            target.Add(item);
        }
    }
}

/// <summary>Packages made earlier, with the date until which Get Help works, and the button to renew them.</summary>
public sealed partial class PackagesViewModel(MainViewModel main) : ObservableObject
{
    public WorkItem Work { get; } = new();
    public ObservableCollection<PackageItem> Items { get; } = [];

    [ObservableProperty] public partial string? Done { get; private set; }

    public void Reload()
    {
        Items.Clear();
        foreach (var folder in main.Services.Memory.Packages)
        {
            if (PackageItem.TryRead(folder, main.Services) is { } item)
            {
                Items.Add(item);
            }
        }
    }

    [RelayCommand]
    private void Add()
    {
        if (main.Services.Desktop.PickFolder("Map van het pakket") is not { } folder)
        {
            return;
        }

        if (!PackageLayout.IsPackage(folder))
        {
            main.Services.Desktop.Ask("Dit is geen pakket", "Kies de map waarin LEESMIJ.html en 1_Share staan.", "Sluiten");
            return;
        }

        main.Services.Memory.Remember(main.Services.Memory.Packages, folder);
        Reload();
    }

    [RelayCommand]
    private async Task RefreshAsync(PackageItem item)
    {
        Done = null;
        if (Work.IsRunning || main.Services.Desktop.Ask("Pakket verversen?",
            $"{item.Customer}\n\nDe app haalt nieuwe versies van Get Help en de Office Deployment Tool op. De controlegetallen veranderen daardoor. Zet het pakket daarna opnieuw op de share en importeer de GPO opnieuw.",
            "Verversen", "Annuleren") != 0)
        {
            return;
        }

        var builder = main.Services.CreateBuilder();
        if (await Work.RunAsync("Pakket verversen", (progress, cancel) => builder.RefreshAsync(item.Folder, progress, cancel)) is { } result)
        {
            Reload();
            Done = result.Notes.Count > 0 ? result.Notes[0] : "Het pakket is bijgewerkt.";
        }
    }

    [RelayCommand]
    private async Task PublishAsync(PackageItem item)
    {
        Done = null;
        if (!Work.IsRunning)
        {
            Done = await GenerateStep.Publish(main, Work, item.Folder, item.SharePath);
        }
    }

    [RelayCommand]
    private void Open(PackageItem item) => main.Services.Desktop.Open(item.Folder);

    [RelayCommand]
    private void OpenReadme(PackageItem item) => main.Services.Desktop.Open(new PackageLayout(item.Folder).Readme);

    [RelayCommand]
    private void EditProfile(PackageItem item) => main.OpenProfileCopy(new PackageLayout(item.Folder).Profile);

    [RelayCommand]
    private void Forget(PackageItem item)
    {
        main.Services.Memory.Packages.Remove(item.Folder);
        main.Services.Memory.Save();
        Reload();
    }
}

public sealed record PackageItem(string Folder, string Customer, string Mode, string SharePath, DateTime Created, DateTime? GetHelpExpires, DateTime Now, bool HasGetHelp = true)
{
    private static readonly System.Globalization.CultureInfo Dutch = System.Globalization.CultureInfo.GetCultureInfo("nl-NL");

    public string CreatedText => $"{Mode}, gemaakt op {Created.ToString("d MMMM yyyy", Dutch)}";

    public int? DaysLeft => GetHelpExpires is { } expires ? (int)Math.Floor((expires - Now).TotalDays) : null;

    public string ExpiryText => DaysLeft switch
    {
        null => HasGetHelp ? "Get Help in dit pakket heeft geen vervaldatum." : "Zonder Get Help; dit pakket verloopt niet.",
        < 0 => $"Get Help is verlopen sinds {GetHelpExpires!.Value.ToString("d MMMM yyyy", Dutch)}. Ververs het pakket.",
        0 => "Get Help verloopt vandaag. Ververs het pakket.",
        _ => $"Get Help werkt tot en met {GetHelpExpires!.Value.ToString("d MMMM yyyy", Dutch)}, nog {DaysLeft} dagen.",
    };

    /// <summary>good, soon or expired.</summary>
    public string ExpiryState => DaysLeft switch { null or > 21 => "good", < 0 => "expired", _ => "soon" };

    public static PackageItem? TryRead(string folder, AppServices services)
    {
        try
        {
            if (!PackageLayout.IsPackage(folder))
            {
                return null;
            }

            var layout = new PackageLayout(folder);
            var profile = ProfileStore.Load(layout.Profile);
            var settings = System.Text.Json.Nodes.JsonNode.Parse(File.ReadAllText(layout.Settings))!;
            return new PackageItem(folder, profile.Project.CustomerName, ProfileSummary.Mode(profile.Project.Mode).Split(':')[0], profile.Project.SharePath,
                ReadDate(settings["createdUtc"]) ?? Directory.GetCreationTime(folder), ReadDate(settings["engines"]?["getHelpExpiresUtc"]), services.Now(),
                (bool?)settings["engines"]?["getHelp"] ?? false);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ProfileFormatException or System.Text.Json.JsonException or InvalidOperationException or FormatException)
        {
            return null;
        }
    }

    private static DateTime? ReadDate(System.Text.Json.Nodes.JsonNode? node) =>
        (string?)node is { Length: > 0 } text ? DateTime.Parse(text, System.Globalization.CultureInfo.InvariantCulture, System.Globalization.DateTimeStyles.RoundtripKind).ToLocalTime() : null;
}
