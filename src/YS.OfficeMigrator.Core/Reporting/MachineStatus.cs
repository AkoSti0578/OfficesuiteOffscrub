using System.Text.Json;
using System.Text.Json.Serialization;

namespace YS.OfficeMigrator.Core.Reporting;

public enum MachineState
{
    /// <summary>Waiting for the user, the network, power or the next attempt.</summary>
    Waiting,
    Running,
    Completed,
    /// <summary>Inventory only: reported, nothing changed.</summary>
    Inventoried,
    /// <summary>Needs a decision. The user has a working Office: nothing was removed, or the new version is already there.</summary>
    Attention,
    /// <summary>Gave up before anything was removed.</summary>
    Failed,
    /// <summary>Old Office is gone and the new one is not there yet.</summary>
    Critical,
}

public enum MachinePhase
{
    Precheck = 1,
    Inventory,
    Stage,
    User,
    Remove,
    Reboot,
    Install,
    Verify,
    Report,
}

public sealed record InstalledOffice
{
    public string Name { get; init; } = "";
    public string Technology { get; init; } = "";
    public string? Release { get; init; }
    public string? Family { get; init; }
    public string? ProductId { get; init; }
    public string? Version { get; init; }
    public string? Architecture { get; init; }
    public string? Channel { get; init; }
    public IReadOnlyList<string> Languages { get; init; } = [];
}

public sealed record TimelineEntry
{
    public DateTime Utc { get; init; }
    public MachinePhase? Phase { get; init; }

    /// <summary>info, warning or error.</summary>
    public string Level { get; init; } = "info";
    public string Message { get; init; } = "";
}

public sealed record StatusError
{
    public string Code { get; init; } = "";
    public string Message { get; init; } = "";
    public MachinePhase? Phase { get; init; }
}

public sealed record OperatingSystemInfo
{
    public string Name { get; init; } = "";
    public string Build { get; init; } = "";
    public string? ProductType { get; init; }
}

/// <summary>The status file one machine writes to the log share. Treated as untrusted input.</summary>
public sealed record MachineStatus
{
    public int SchemaVersion { get; init; }
    public string Computer { get; init; } = "";
    public string? PackageId { get; init; }
    public string? Mode { get; init; }
    public MachineState State { get; init; }
    public MachinePhase? Phase { get; init; }
    public string Message { get; init; } = "";
    public StatusError? LastError { get; init; }
    public DateTime UpdatedUtc { get; init; }
    public DateTime? StartedUtc { get; init; }
    public DateTime? CompletedUtc { get; init; }
    public DateTime? NextAttemptUtc { get; init; }
    public int Attempts { get; init; }
    public int DeferralsUsed { get; init; }
    public bool RemovalStarted { get; init; }
    public bool DryRun { get; init; }
    public OperatingSystemInfo? Os { get; init; }
    public IReadOnlyList<InstalledOffice> Before { get; init; } = [];
    public IReadOnlyList<InstalledOffice> After { get; init; } = [];
    public IReadOnlyList<string> AddIns32 { get; init; } = [];
    public bool HasPublisher { get; init; }
    public IReadOnlyList<TimelineEntry> Timeline { get; init; } = [];

    /// <summary>Set by the reader when the file itself looks wrong, for example written by another account.</summary>
    [JsonIgnore]
    public string? FileWarning { get; init; }

    /// <summary>
    /// Installing takes an hour or two. A machine that began removing and has been silent for longer may have no Office,
    /// and cannot report that itself when it is switched off or off the network.
    /// </summary>
    public static readonly TimeSpan SilenceAfterRemoval = TimeSpan.FromHours(4);

    public MachineStatus AsSeenAt(DateTime nowUtc) =>
        RemovalStarted && State is MachineState.Running or MachineState.Waiting && nowUtc - UpdatedUtc > SilenceAfterRemoval
            ? this with { State = MachineState.Critical, SilentSinceRemoval = true }
            : this;

    [JsonIgnore]
    public bool SilentSinceRemoval { get; init; }

    public bool IsStale(DateTime nowUtc) =>
        (State is MachineState.Running or MachineState.Waiting or MachineState.Critical) && nowUtc - UpdatedUtc > TimeSpan.FromDays(2);

    internal static readonly JsonSerializerOptions JsonOptions = new()
    {
        PropertyNameCaseInsensitive = true,
        Converters = { new JsonStringEnumConverter() },
    };
}
