using CommunityToolkit.Mvvm.ComponentModel;
using YS.OfficeMigrator.Core.Catalog;

namespace YS.OfficeMigrator.Core.Models;

/// <summary>Everything the engineer chose for one customer. Contains no secrets by design.</summary>
public sealed class MigrationProfile
{
    public const int CurrentSchemaVersion = 1;

    public int SchemaVersion { get; set; } = CurrentSchemaVersion;

    public ProjectOptions Project { get; init; } = new();
    public RemovalOptions Removal { get; init; } = new();
    public InstallOptions Install { get; init; } = new();
    public UserOptions User { get; init; } = new();
    public DeploymentOptions Deployment { get; init; } = new();

    public IEnumerable<ObservableObject> Sections => [Project, Removal, Install, User, Deployment];
}

public sealed partial class ProjectOptions : ObservableObject
{
    [ObservableProperty] public partial string CustomerName { get; set; } = "";
    [ObservableProperty] public partial string DomainFqdn { get; set; } = "";

    /// <summary>UNC path of the folder that will hold the contents of 1_Share.</summary>
    [ObservableProperty] public partial string SharePath { get; set; } = "";
    [ObservableProperty] public partial string LogPath { get; set; } = "";
    [ObservableProperty] public partial string? CustomerLogoPath { get; set; }

    /// <summary>The safest mode is the default: a forgotten click must never remove anything.</summary>
    [ObservableProperty] public partial MigrationMode Mode { get; set; } = MigrationMode.Inventory;
}

public sealed partial class RemovalOptions : ObservableObject
{
    [ObservableProperty] public partial bool Enabled { get; set; } = true;

    public ObservableSet Releases { get; init; } = new(ProductCatalog.Default.Releases.Select(r => r.Key));

    /// <summary>Families that are removed. Everything not listed is kept.</summary>
    public ObservableSet Families { get; init; } =
        new(ProductCatalog.Default.Families.Where(f => !f.KeepByDefault).Select(f => f.Key));

    [ObservableProperty] public partial RemovalEngine Engine { get; set; } = RemovalEngine.Auto;

    /// <summary>Also remove a Microsoft 365 Apps installation that already is what we want.</summary>
    [ObservableProperty] public partial bool CleanReinstall { get; set; }

    /// <summary>Add RemoveMSI to the ODT configuration as an extra safety net, where the selection allows it.</summary>
    [ObservableProperty] public partial bool UseRemoveMsiSafetyNet { get; set; } = true;
}

public sealed partial class InstallOptions : ObservableObject
{
    [ObservableProperty] public partial bool Enabled { get; set; } = true;
    [ObservableProperty] public partial string ProductId { get; set; } = "O365ProPlusRetail";
    [ObservableProperty] public partial OptionalProductMode Visio { get; set; } = OptionalProductMode.Never;
    [ObservableProperty] public partial OptionalProductMode ProjectApp { get; set; } = OptionalProductMode.Never;
    [ObservableProperty] public partial string VisioProductId { get; set; } = "VisioProRetail";
    [ObservableProperty] public partial string ProjectProductId { get; set; } = "ProjectProRetail";

    /// <summary>64 or 32.</summary>
    [ObservableProperty] public partial int Architecture { get; set; } = 64;
    [ObservableProperty] public partial string Channel { get; set; } = "MonthlyEnterprise";

    /// <summary>Full build such as 16.0.19426.20218, or empty for the latest one in the channel.</summary>
    [ObservableProperty] public partial string? Version { get; set; }

    [ObservableProperty] public partial LanguageMode LanguageMode { get; set; } = LanguageMode.Fixed;

    /// <summary>First entry is the primary language; it is the fallback for MatchOs and MatchPrevious.</summary>
    public ObservableSet Languages { get; init; } = ["nl-nl"];

    /// <summary>Extra languages that are only placed in the source on the share, for machines that turn out to need them.</summary>
    public ObservableSet SourceLanguages { get; init; } = [];

    public ObservableSet ExcludedApps { get; init; } = ["Groove", "Lync", "Publisher"];

    [ObservableProperty] public partial bool SharedComputerLicensing { get; set; }
    [ObservableProperty] public partial string? TenantAssociationKey { get; set; }
    [ObservableProperty] public partial bool UpdatesEnabled { get; set; } = true;
    [ObservableProperty] public partial OfficeSource Source { get; set; } = OfficeSource.ShareThenCdn;

    /// <summary>Skip machines that have no Office suite, Visio or Project at all.</summary>
    [ObservableProperty] public partial bool OnlyWhereOffice { get; set; }

    /// <summary>
    /// Elements of an imported config.office.com file that this app has no control for (AppSettings, unknown
    /// properties). They are carried over unchanged so an import never silently loses a setting.
    /// </summary>
    [ObservableProperty] public partial string? PreservedXml { get; set; }
}

public sealed partial class UserOptions : ObservableObject
{
    [ObservableProperty] public partial UserBehaviour Behaviour { get; set; } = UserBehaviour.Notify;
    [ObservableProperty] public partial string MessageTitle { get; set; } = "Office wordt vernieuwd";

    [ObservableProperty]
    public partial string MessageText { get; set; } =
        "Uw versie van Office wordt vervangen door Microsoft 365. Sla uw werk op en sluit de Office-programma's. " +
        "Het vernieuwen duurt ongeveer een uur. In die tijd kunt u Word, Excel en Outlook niet gebruiken.";

    [ObservableProperty] public partial string? SupportText { get; set; }
    [ObservableProperty] public partial int MaxDeferrals { get; set; } = 3;

    /// <summary>Hours between two notifications after a postponement.</summary>
    [ObservableProperty] public partial int DeferralHours { get; set; } = 4;

    /// <summary>Local time of the client. After this moment the user can no longer postpone.</summary>
    [ObservableProperty] public partial DateTime? Deadline { get; set; }

    [ObservableProperty] public partial TimeOnly WindowStart { get; set; } = new(19, 0);
    [ObservableProperty] public partial TimeOnly WindowEnd { get; set; } = new(6, 0);
    [ObservableProperty] public partial WeekDays WindowDays { get; set; } = WeekDays.All;

    /// <summary>Minutes a user gets to save work after the deadline, before apps are closed by force.</summary>
    [ObservableProperty] public partial int CloseAppsCountdownMinutes { get; set; } = 15;

    [ObservableProperty] public partial RestartMode Restart { get; set; } = RestartMode.IfNeeded;
    [ObservableProperty] public partial int RestartCountdownMinutes { get; set; } = 10;
    [ObservableProperty] public partial int RandomDelayMinutes { get; set; } = 60;
}

public sealed partial class DeploymentOptions : ObservableObject
{
    [ObservableProperty] public partial string GpoName { get; set; } = "YS - Office migratie";

    /// <summary>Group of computers that receives the pilot.</summary>
    [ObservableProperty] public partial string? PilotGroup { get; set; }
    [ObservableProperty] public partial string? TargetOu { get; set; }

    /// <summary>Optional group of computers for production; empty means every computer in the linked OU.</summary>
    [ObservableProperty] public partial string? SecurityFilterGroup { get; set; }

    /// <summary>The only group with write access to the share.</summary>
    [ObservableProperty] public partial string AdminGroup { get; set; } = "Domain Admins";

    [ObservableProperty] public partial bool AllowServers { get; set; }
    [ObservableProperty] public partial bool AllowDomainControllers { get; set; }
    [ObservableProperty] public partial bool AllowMultiSessionHosts { get; set; }
    [ObservableProperty] public partial bool RequireAcPower { get; set; } = true;
    [ObservableProperty] public partial int MaxAttempts { get; set; } = 5;

    /// <summary>Thumbprint of a code-signing certificate of the engineer, to sign the generated scripts.</summary>
    [ObservableProperty] public partial string? SigningThumbprint { get; set; }
}
