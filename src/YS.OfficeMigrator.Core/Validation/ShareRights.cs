namespace YS.OfficeMigrator.Core.Validation;

/// <param name="Sid">Security identifier, because names depend on the language of the domain.</param>
public sealed record AccessEntry(string Sid, string Name, int Rights, bool Allow, bool InheritOnly = false);

public enum CheckLevel
{
    Good,
    Info,
    Warning,
    Error,
}

public sealed record CheckResult(CheckLevel Level, string Title, string Detail);

/// <summary>
/// Judges the rights on the package folder and the log folder. Whoever can write to the package folder is in effect
/// SYSTEM on every machine, so that is the first thing to look at.
/// </summary>
public static class ShareRights
{
    // Values of FileSystemRights; Core has no dependency on Windows.
    public const int ReadData = 0x1;
    public const int CreateFiles = 0x2;
    public const int AppendData = 0x4;
    private const int DeleteChildren = 0x40;
    private const int Delete = 0x10000;
    private const int ChangePermissions = 0x40000;
    private const int TakeOwnership = 0x80000;
    private const int GenericAll = 0x10000000;
    private const int GenericWrite = 0x40000000;
    private const int GenericRead = unchecked((int)0x80000000);
    private const int AnyWrite = CreateFiles | AppendData | DeleteChildren | Delete | ChangePermissions | TakeOwnership | GenericAll | GenericWrite;

    public static IReadOnlyList<CheckResult> JudgePackageFolder(IReadOnlyList<AccessEntry> entries)
    {
        List<CheckResult> results = [];
        var writers = Names(entries.Where(e => e.Allow && IsBroad(e.Sid) && (e.Rights & AnyWrite) != 0));
        if (writers.Length > 0)
        {
            results.Add(new(CheckLevel.Error, "Te veel mensen kunnen in de pakketmap schrijven",
                $"{writers} heeft schrijfrechten. Wie hier kan schrijven, bepaalt wat er als SYSTEM op alle machines draait. " +
                "Voer 3_Setup\\New-YSOfficeShare.ps1 uit, of haal dit recht weg."));
        }
        else
        {
            results.Add(new(CheckLevel.Good, "Gewone gebruikers en computers kunnen niet schrijven", "Alleen beheerders kunnen het pakket wijzigen."));
        }

        results.Add(entries.Any(e => e.Allow && !e.InheritOnly && IsComputer(e.Sid) && (e.Rights & (ReadData | GenericRead | GenericAll)) != 0)
            ? new(CheckLevel.Good, "Computers kunnen het pakket lezen", "")
            : new(CheckLevel.Error, "Computers kunnen het pakket niet lezen",
                "Domeincomputers hebben geen leesrecht op de map. De taak draait als SYSTEM en leest de share met het computeraccount."));
        return results;
    }

    public static IReadOnlyList<CheckResult> JudgeLogFolder(IReadOnlyList<AccessEntry> entries)
    {
        List<CheckResult> results = [];
        results.Add(entries.Any(e => e.Allow && !e.InheritOnly && IsComputer(e.Sid) && (e.Rights & (CreateFiles | GenericWrite | GenericAll)) != 0)
            ? new(CheckLevel.Good, "Computers kunnen hun status schrijven", "")
            : new(CheckLevel.Error, "Computers kunnen hun status niet schrijven",
                "Domeincomputers mogen geen bestanden maken in de logmap. Het dashboard blijft dan leeg."));

        var readers = Names(entries.Where(e => e.Allow && IsBroad(e.Sid) && (e.Rights & (ReadData | GenericRead | GenericAll)) != 0));
        results.Add(readers.Length > 0
            ? new(CheckLevel.Warning, "Computers of gebruikers kunnen alle logbestanden lezen",
                $"{readers} heeft leesrecht. In de logbestanden staan computernamen en geïnstalleerde software. New-YSOfficeShare.ps1 zet dit goed.")
            : new(CheckLevel.Good, "Computers zien elkaars logbestanden niet", ""));
        return results;
    }

    /// <summary>Groups that contain every user or every computer.</summary>
    public static bool IsBroad(string sid) =>
        sid is "S-1-1-0" or "S-1-5-11" or "S-1-5-2" or "S-1-5-4" or "S-1-5-7" or "S-1-5-32-545" or "S-1-5-32-546" ||
        IsDomainGroup(sid, "-513") || IsDomainGroup(sid, "-514") || IsDomainGroup(sid, "-515");

    private static bool IsComputer(string sid) => sid is "S-1-1-0" or "S-1-5-11" || IsDomainGroup(sid, "-515");

    private static bool IsDomainGroup(string sid, string rid) =>
        sid.StartsWith("S-1-5-21-", StringComparison.Ordinal) && sid.EndsWith(rid, StringComparison.Ordinal);

    private static string Names(IEnumerable<AccessEntry> entries) => string.Join(", ", entries.Select(e => e.Name).Distinct());
}
