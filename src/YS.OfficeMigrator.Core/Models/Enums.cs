namespace YS.OfficeMigrator.Core.Models;

public enum MigrationMode
{
    /// <summary>Report only, change nothing.</summary>
    Inventory,
    Pilot,
    Production,
}

public enum RemovalEngine
{
    /// <summary>OffScrub first, Get Help when OffScrub cannot run or did not finish the job.</summary>
    Auto,
    OffScrub,
    GetHelp,
}

public enum OptionalProductMode
{
    Never,
    WhereInstalled,
    Always,
}

public enum LanguageMode
{
    Fixed,
    MatchOs,
    MatchPrevious,
}

public enum OfficeSource
{
    Cdn,
    Share,
    ShareThenCdn,
}

public enum UserBehaviour
{
    /// <summary>Notify the user, who may postpone until the deadline.</summary>
    Notify,
    /// <summary>Only run while nobody is signed in.</summary>
    NoUser,
    /// <summary>Only run inside a daily time window.</summary>
    TimeWindow,
}

public enum RestartMode
{
    Never,
    IfNeeded,
    Always,
}

[Flags]
public enum WeekDays
{
    None = 0,
    Monday = 1,
    Tuesday = 2,
    Wednesday = 4,
    Thursday = 8,
    Friday = 16,
    Saturday = 32,
    Sunday = 64,
    WorkDays = Monday | Tuesday | Wednesday | Thursday | Friday,
    All = WorkDays | Saturday | Sunday,
}
