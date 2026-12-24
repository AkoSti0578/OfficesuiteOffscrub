using System.Xml.Linq;
using YS.OfficeMigrator.Core.Generators;

namespace YS.OfficeMigrator.Core.Tests;

public class GpoTests
{
    internal static readonly GpoRequest Request = new("YS - Office migratie & test", "ad.jansen-zoon.nl",
        @"\\fs01.ad.jansen-zoon.nl\Office Migratie & Zoön$", @"\\fs01.ad.jansen-zoon.nl\OfficeLog$",
        Sample.HashA, Sample.HashB,
        Guid.Parse("11111111-1111-1111-1111-111111111111"), Guid.Parse("22222222-2222-2222-2222-222222222222"),
        Guid.Parse("33333333-3333-3333-3333-333333333333"), new DateTime(2026, 12, 14, 9, 0, 0, DateTimeKind.Utc));

    [Fact]
    public void Scheduled_task_matches_reference() =>
        Sample.AssertGolden("ScheduledTasks.golden.xml", GpoGenerator.BuildScheduledTasks(Request).ToString());

    [Fact]
    public void Backup_matches_reference() =>
        Sample.AssertGolden("Backup.golden.xml", GpoGenerator.BuildBackup(Request).ToString());

    [Fact]
    public void Task_runs_as_system_at_every_refresh()
    {
        var task = GpoGenerator.BuildScheduledTasks(Request).Root!.Element("ImmediateTaskV2")!;
        Assert.Equal("{9756B581-76EC-4169-9AFC-0CA8D43ADB5F}", task.Attribute("clsid")!.Value);
        Assert.Equal(@"NT AUTHORITY\System", task.Element("Properties")!.Attribute("runAs")!.Value);
        // "Apply once" is a FilterRunOnce element; it would take away the retry for laptops that were offline.
        Assert.Empty(task.Descendants("FilterRunOnce"));
    }

    [Fact]
    public void Task_command_is_readable_and_safe_for_group_policy()
    {
        var arguments = TaskStub.BuildArguments(Request.SharePath, Request.LogPath, Sample.HashA, Sample.HashB);
        Assert.DoesNotContain("EncodedCommand", arguments, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain('%', arguments);
        Assert.Equal(2, arguments.Count(c => c == '"'));
        Assert.DoesNotContain("__", arguments);
        Assert.DoesNotContain('\n', arguments);
        Assert.Contains(Sample.HashA, arguments);
        Assert.Contains(Sample.HashB, arguments);
        Assert.InRange(arguments.Length, 1, 4000);
    }

    [Theory]
    [InlineData(@"\\server\O'Brien$", @"$s='\\server\O''Brien$'")]
    [InlineData("\\\\server\\O\u2019Brien", "$s='\\\\server\\O\u2019\u2019Brien'")]
    public void Quotes_in_the_path_cannot_end_the_string(string path, string expected) =>
        Assert.Contains(expected, TaskStub.BuildArguments(path, @"\\s\l", Sample.HashA, Sample.HashB));

    [Theory]
    [InlineData("\\\\server\\a\"; calc")]
    [InlineData(@"\\server\%temp%")]
    public void Dangerous_paths_are_refused(string path) =>
        Assert.Throws<ArgumentException>(() => TaskStub.BuildArguments(path, @"\\s\l", Sample.HashA, Sample.HashB));

    [Fact]
    public void Only_real_hashes_are_accepted() =>
        Assert.Throws<ArgumentException>(() => TaskStub.BuildArguments(@"\\s\d", @"\\s\l", "'; calc", Sample.HashB));

    [Fact]
    public void Backup_folder_has_the_expected_files_on_a_single_line()
    {
        var root = Directory.CreateTempSubdirectory("ysgpo").FullName;
        try
        {
            var tasks = GpoGenerator.WriteBackup(root, Request);
            var folder = Path.Combine(root, "{11111111-1111-1111-1111-111111111111}");
            Assert.Equal(Path.Combine(folder, "DomainSysvol", "GPO", "Machine", "Preferences", "ScheduledTasks", "ScheduledTasks.xml"), tasks);
            foreach (var file in new[] { tasks, Path.Combine(folder, "Backup.xml"), Path.Combine(folder, "bkupInfo.xml"), Path.Combine(root, "manifest.xml") })
            {
                var text = File.ReadAllText(file);
                Assert.DoesNotContain('\n', text);
                Assert.NotNull(XDocument.Parse(text).Root);
            }

            XNamespace ns = "http://www.microsoft.com/GroupPolicy/GPOOperations/Manifest";
            Assert.Equal(Request.GpoName, XDocument.Load(Path.Combine(root, "manifest.xml")).Descendants(ns + "GPODisplayName").Single().Value);
        }
        finally
        {
            Directory.Delete(root, recursive: true);
        }
    }

    /// <summary>
    /// Compares the structure with a real backup made by tools/Export-GpoReference.ps1 in a test domain. Without that
    /// reference this check cannot run, and it says so instead of passing.
    /// </summary>
    [ReferenceBackupFact]
    public void Structure_matches_a_real_backup()
    {
        var reference = ReferenceBackupFactAttribute.Folder!;
        var real = Directory.EnumerateDirectories(reference, "{*}").Single();
        AssertSameShape(XDocument.Load(Path.Combine(real, "DomainSysvol", "GPO", "Machine", "Preferences", "ScheduledTasks", "ScheduledTasks.xml")),
            GpoGenerator.BuildScheduledTasks(Request));

        XNamespace bkp = "http://www.microsoft.com/GroupPolicy/GPOOperations";
        var realBackup = XDocument.Load(Path.Combine(real, "Backup.xml"));
        var ours = GpoGenerator.BuildBackup(Request);
        Assert.Equal(realBackup.Descendants(bkp + "MachineExtensionGuids").Single().Value.ToUpperInvariant(),
            ours.Descendants(bkp + "MachineExtensionGuids").Single().Value.ToUpperInvariant());
        Assert.Subset(Names(realBackup), Names(ours));
        Assert.Subset(Names(XDocument.Load(Path.Combine(real, "bkupInfo.xml"))).Append("Backups").ToHashSet(), BackupInfoNames());
    }

    private static HashSet<string> BackupInfoNames()
    {
        var root = Directory.CreateTempSubdirectory("ysgpo").FullName;
        try
        {
            GpoGenerator.WriteBackup(root, Request);
            return Names(XDocument.Load(Path.Combine(root, "manifest.xml")));
        }
        finally
        {
            Directory.Delete(root, recursive: true);
        }
    }

    private static HashSet<string> Names(XDocument d) => [.. d.Descendants().Select(e => e.Name.LocalName)];

    private static void AssertSameShape(XDocument real, XDocument ours)
    {
        static HashSet<string> Shape(XDocument d) =>
        [
            .. d.Descendants().Select(e => string.Join('/', e.AncestorsAndSelf().Reverse().Select(a => a.Name.LocalName))),
            .. d.Descendants().SelectMany(e => e.Attributes().Select(a => $"{e.Name.LocalName}@{a.Name.LocalName}")),
        ];
        Assert.Subset(Shape(real), Shape(ours));
        Assert.Equal(real.Root!.Attribute("clsid")!.Value, ours.Root!.Attribute("clsid")!.Value, ignoreCase: true);
        Assert.Equal(GpoGenerator.ImmediateTaskV2Clsid, real.Descendants("ImmediateTaskV2").First().Attribute("clsid")!.Value, ignoreCase: true);
    }
}

public sealed class ReferenceBackupFactAttribute : FactAttribute
{
    public static string? Folder { get; } = Find();

    public ReferenceBackupFactAttribute()
    {
        if (Folder is null)
        {
            Skip = "Geen referentieback-up in tests/reference/gpo. Maak die met tools/Export-GpoReference.ps1 in een testdomein.";
        }
    }

    private static string? Find()
    {
        for (var folder = new DirectoryInfo(AppContext.BaseDirectory); folder is not null; folder = folder.Parent)
        {
            var candidate = Path.Combine(folder.FullName, "tests", "reference", "gpo");
            if (File.Exists(Path.Combine(candidate, "manifest.xml")))
            {
                return candidate;
            }
        }

        return null;
    }
}
