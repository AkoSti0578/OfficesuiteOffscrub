using YS.OfficeMigrator.Core.Models;

namespace YS.OfficeMigrator.Core.Validation;

public enum IssueSeverity
{
    /// <summary>Good to know. Does not need confirmation.</summary>
    Info,
    /// <summary>Must be confirmed before generating.</summary>
    Warning,
    /// <summary>Blocks generating.</summary>
    Error,
}

public enum WizardStep
{
    Project = 1,
    Removal = 2,
    Install = 3,
    User = 4,
    Deployment = 5,
    Generate = 6,
}

/// <summary>A repair the app can carry out with one click.</summary>
public sealed record QuickFix(string Label, Action<MigrationProfile> Apply);

/// <param name="Code">Stable identifier, used by tests and for confirming warnings.</param>
/// <param name="Title">What is wrong, in one line.</param>
/// <param name="Detail">Why it matters and how to solve it.</param>
public sealed record ValidationIssue(
    string Code,
    IssueSeverity Severity,
    WizardStep Step,
    string Title,
    string Detail,
    QuickFix? Fix = null);
