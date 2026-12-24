using System.Collections.Concurrent;
using System.Text.Json;

namespace YS.OfficeMigrator.Core.Reporting;

public sealed record StatusSnapshot(IReadOnlyList<MachineStatus> Machines, IReadOnlyList<string> Problems, DateTime ReadUtc)
{
    public static StatusSnapshot Empty { get; } = new([], [], DateTime.MinValue);

    public int Count(MachineState state) => Machines.Count(m => m.State == state);
}

/// <summary>Reads all status files from the log share. One broken file never hides the others.</summary>
public sealed class StatusReader
{
    private const long MaxFileSize = 4 * 1024 * 1024;
    private const string StartSuffix = ".start.json";

    /// <summary>Written by a reinstalled machine that may not replace the file of its old computer account.</summary>
    private const string SecondSuffix = ".2";
    private readonly ConcurrentDictionary<string, (DateTime Written, long Size, MachineStatus Status)> _cache = new(StringComparer.OrdinalIgnoreCase);

    /// <summary>Returns a warning when the account that wrote the file is not the computer it is about.</summary>
    public Func<string, string, string?>? OwnerCheck { get; init; }

    public Func<DateTime> UtcNow { get; init; } = () => DateTime.UtcNow;

    public StatusSnapshot Read(string folder, CancellationToken cancel = default)
    {
        if (!Directory.Exists(folder))
        {
            throw new DirectoryNotFoundException($"De logmap {folder} is niet bereikbaar.");
        }

        var problems = new ConcurrentBag<string>();
        var machines = new ConcurrentDictionary<string, MachineStatus>(StringComparer.OrdinalIgnoreCase);
        var files = new DirectoryInfo(folder).EnumerateFiles("*.json").ToList();

        Parallel.ForEach(files.Where(f => !IsStart(f)), new ParallelOptions { CancellationToken = cancel, MaxDegreeOfParallelism = 16 }, file =>
        {
            var computer = Path.GetFileNameWithoutExtension(file.Name);
            if (computer.EndsWith(SecondSuffix, StringComparison.Ordinal))
            {
                computer = computer[..^SecondSuffix.Length];
            }

            if (Load(file, computer, problems) is { } status)
            {
                machines.AddOrUpdate(computer, status, (_, other) => other.UpdatedUtc >= status.UpdatedUtc ? other : status);
            }
        });

        // A start file means the GPO task refused to run. It only matters while it is newer than the real status.
        foreach (var file in files.Where(IsStart))
        {
            var computer = file.Name[..^StartSuffix.Length];
            if (LoadStart(file, computer, problems) is { } start &&
                (!machines.TryGetValue(computer, out var known) || known.UpdatedUtc < start.UpdatedUtc && known.State != MachineState.Critical))
            {
                machines[computer] = known is null ? start : known with
                {
                    State = start.State,
                    Message = start.Message,
                    LastError = start.LastError,
                    UpdatedUtc = start.UpdatedUtc,
                };
            }
        }

        var now = UtcNow();
        return new StatusSnapshot([.. machines.Values.Select(m => m.AsSeenAt(now)).OrderBy(m => m.Computer, StringComparer.OrdinalIgnoreCase)],
            [.. problems.Order(StringComparer.OrdinalIgnoreCase)], now);
    }

    private static bool IsStart(FileInfo file) => file.Name.EndsWith(StartSuffix, StringComparison.OrdinalIgnoreCase);

    private MachineStatus? Load(FileInfo file, string computer, ConcurrentBag<string> problems)
    {
        try
        {
            if (file.Length is 0 or > MaxFileSize)
            {
                problems.Add($"{file.Name}: leeg of te groot, overgeslagen.");
                return null;
            }

            if (_cache.TryGetValue(file.FullName, out var cached) && cached.Written == file.LastWriteTimeUtc && cached.Size == file.Length)
            {
                return cached.Status;
            }

            var status = JsonSerializer.Deserialize<MachineStatus>(ReadShared(file.FullName), MachineStatus.JsonOptions);
            if (status is null || status.SchemaVersion < 1)
            {
                problems.Add($"{file.Name}: geen statusbestand.");
                return null;
            }

            var warning = !status.Computer.Equals(computer, StringComparison.OrdinalIgnoreCase)
                ? $"Dit bestand zegt over {status.Computer} te gaan, maar heet {file.Name}."
                : OwnerCheck?.Invoke(file.FullName, computer);
            status = status with
            {
                Computer = computer,
                FileWarning = warning,
                // Explicit nulls in the file would bypass the empty defaults.
                Before = status.Before ?? [],
                After = status.After ?? [],
                AddIns32 = status.AddIns32 ?? [],
                Timeline = status.Timeline ?? [],
            };
            _cache[file.FullName] = (file.LastWriteTimeUtc, file.Length, status);
            return status;
        }
        catch (Exception ex) when (ex is JsonException or IOException or UnauthorizedAccessException)
        {
            problems.Add($"{file.Name}: {(ex is JsonException ? "beschadigd of nog niet volledig geschreven" : ex.Message)}");
            return null;
        }
    }

    private static MachineStatus? LoadStart(FileInfo file, string computer, ConcurrentBag<string> problems)
    {
        try
        {
            using var json = JsonDocument.Parse(ReadShared(file.FullName));
            var message = json.RootElement.TryGetProperty("message", out var m) ? m.GetString() ?? "" : "";
            return new MachineStatus
            {
                SchemaVersion = 1,
                Computer = computer,
                State = MachineState.Attention,
                Phase = MachinePhase.Precheck,
                Message = message,
                LastError = new StatusError { Code = "start", Message = message, Phase = MachinePhase.Precheck },
                UpdatedUtc = file.LastWriteTimeUtc,
            };
        }
        catch (Exception ex) when (ex is JsonException or IOException or UnauthorizedAccessException or InvalidOperationException)
        {
            problems.Add($"{file.Name}: niet leesbaar.");
            return null;
        }
    }

    /// <summary>The machine may be replacing the file right now, so do not lock it.</summary>
    private static string ReadShared(string path)
    {
        using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
        using var reader = new StreamReader(stream);
        return reader.ReadToEnd();
    }
}
