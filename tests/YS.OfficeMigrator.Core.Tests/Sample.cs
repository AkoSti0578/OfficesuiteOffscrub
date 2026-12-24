using YS.OfficeMigrator.Core.Models;
using YS.OfficeMigrator.Core.Validation;

namespace YS.OfficeMigrator.Core.Tests;

internal static class Sample
{
    public static readonly DateTime Now = new(2026, 12, 14, 10, 0, 0);

    public static readonly string HashA = new('A', 64);
    public static readonly string HashB = new('B', 64);

    /// <summary>A production profile without errors, with the characters that tend to break things.</summary>
    public static MigrationProfile Valid(Action<MigrationProfile>? change = null)
    {
        var p = new MigrationProfile();
        p.Project.CustomerName = "Jansen & Zoön B.V.";
        p.Project.DomainFqdn = "ad.jansen-zoon.nl";
        p.Project.SharePath = @"\\fs01.ad.jansen-zoon.nl\Office Migratie & Zoön$";
        p.Project.LogPath = @"\\fs01.ad.jansen-zoon.nl\OfficeLog$";
        p.Project.Mode = MigrationMode.Production;
        p.User.Deadline = Now.AddDays(14);
        change?.Invoke(p);
        return p;
    }

    public static IReadOnlyList<string> Codes(MigrationProfile p, IssueSeverity? severity = null) =>
        [.. ProfileValidator.Validate(p, Now).Where(i => severity is null || i.Severity == severity).Select(i => i.Code)];

    public static string Golden(string name, string actual)
    {
        var path = Path.Combine(AppContext.BaseDirectory, "Golden", name);
        if (Environment.GetEnvironmentVariable("UPDATE_GOLDEN") is { Length: > 0 } folder)
        {
            File.WriteAllText(Path.Combine(folder, name), Normalize(actual));
            return Normalize(actual);
        }

        return File.ReadAllText(path);
    }

    public static void AssertGolden(string name, string actual) => Assert.Equal(Golden(name, actual), Normalize(actual));

    private static string Normalize(string text) => text.ReplaceLineEndings("\n");
}
