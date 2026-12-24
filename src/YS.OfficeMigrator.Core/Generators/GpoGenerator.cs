using System.Globalization;
using System.Text;
using System.Xml;
using System.Xml.Linq;

namespace YS.OfficeMigrator.Core.Generators;

public sealed record GpoRequest(
    string GpoName,
    string DomainFqdn,
    string SharePath,
    string LogPath,
    string BootstrapHash,
    string ManifestHash,
    Guid BackupId,
    Guid GpoId,
    Guid TaskUid,
    DateTime CreatedUtc);

/// <summary>
/// Generates the scheduled task preference and wraps it in a GPO backup for Import-GPO. The structure is the same as in
/// the backups of Microsoft's own security baselines (docs/BRONNEN.md); tools/Export-GpoReference.ps1 makes a real
/// backup of a scheduled task to compare with.
/// </summary>
public static class GpoGenerator
{
    public const string TaskName = "YS Office Migrator - start";
    public const string ScheduledTasksClsid = "{CC63F200-7309-4ba0-B154-A71CD118DBCC}";
    public const string ImmediateTaskV2Clsid = "{9756B581-76EC-4169-9AFC-0CA8D43ADB5F}";
    public const string ScheduledTasksCse = "{AADCED64-746C-4633-A97C-D61349046527}";
    public const string ScheduledTasksTool = "{CAB54552-DEEA-4691-817E-ED4A4D1AFC72}";
    public const string PreferencesCse = "{00000000-0000-0000-0000-000000000000}";
    public const string ScheduledTasksFile = @"Preferences\ScheduledTasks\ScheduledTasks.xml";

    private const string System = @"NT AUTHORITY\System";
    private static readonly XNamespace Bkp = "http://www.microsoft.com/GroupPolicy/GPOOperations";
    private static readonly XNamespace Mfst = "http://www.microsoft.com/GroupPolicy/GPOOperations/Manifest";

    /// <summary>
    /// The default permissions of a GPO, without the groups of a domain: authenticated users read and apply, SYSTEM and
    /// the creator have full control. Import-GPO does not copy permissions, but every real backup contains them.
    /// </summary>
    public const string SecurityDescriptor =
        "01 00 04 9c 00 00 00 00 00 00 00 00 00 00 00 00 14 00 00 00 04 00 80 00 05 00 00 00 " +
        "05 02 28 00 00 01 00 00 01 00 00 00 8f fd ac ed b3 ff d1 11 b4 1d 00 a0 c9 68 f9 39 01 01 00 00 00 00 00 05 0b 00 00 00 " +
        "00 02 14 00 94 00 02 00 01 01 00 00 00 00 00 05 09 00 00 00 00 02 14 00 94 00 02 00 01 01 00 00 00 00 00 05 0b 00 00 00 " +
        "00 02 14 00 ff 00 0f 00 01 01 00 00 00 00 00 05 12 00 00 00 00 0a 14 00 ff 00 0f 00 01 01 00 00 00 00 00 03 00 00 00 00";

    /// <summary>
    /// "Apply once" is left out on purpose: the task runs again at every policy refresh, which is the retry for laptops
    /// that could not reach the share. The task itself stops within a second when there is nothing to do.
    /// </summary>
    public static XDocument BuildScheduledTasks(GpoRequest r)
    {
        var task = new XElement("Task", new XAttribute("version", "1.3"),
            new XElement("RegistrationInfo",
                new XElement("Author", Branding.ProductName),
                new XElement("Description", $"Start de Office-migratie van {Branding.Company}. Pakket {r.ManifestHash[..12]}.")),
            new XElement("Principals",
                new XElement("Principal", new XAttribute("id", "Author"),
                    new XElement("UserId", System),
                    new XElement("LogonType", "S4U"),
                    new XElement("RunLevel", "HighestAvailable"))),
            new XElement("Settings",
                new XElement("IdleSettings",
                    new XElement("Duration", "PT10M"),
                    new XElement("WaitTimeout", "PT1H"),
                    new XElement("StopOnIdleEnd", "false"),
                    new XElement("RestartOnIdle", "false")),
                new XElement("MultipleInstancesPolicy", "IgnoreNew"),
                new XElement("DisallowStartIfOnBatteries", "false"),
                new XElement("StopIfGoingOnBatteries", "false"),
                new XElement("AllowHardTerminate", "true"),
                new XElement("StartWhenAvailable", "true"),
                new XElement("RunOnlyIfNetworkAvailable", "false"),
                new XElement("AllowStartOnDemand", "true"),
                new XElement("Enabled", "true"),
                new XElement("Hidden", "false"),
                new XElement("RunOnlyIfIdle", "false"),
                new XElement("WakeToRun", "false"),
                new XElement("ExecutionTimeLimit", "PT1H"),
                new XElement("Priority", "7"),
                new XElement("DeleteExpiredTaskAfter", "PT0S")),
            new XElement("Triggers",
                new XElement("TimeTrigger",
                    // Group Policy Preferences replaces this variable with the current time on the client.
                    new XElement("StartBoundary", "%LocalTimeXmlEx%"),
                    new XElement("EndBoundary", "%LocalTimeXmlEx%"),
                    new XElement("Enabled", "true"))),
            new XElement("Actions", new XAttribute("Context", "Author"),
                new XElement("Exec",
                    new XElement("Command", TaskStub.Command),
                    new XElement("Arguments", TaskStub.BuildArguments(r.SharePath, r.LogPath, r.BootstrapHash, r.ManifestHash)))));

        return new XDocument(new XDeclaration("1.0", "utf-8", null),
            new XElement("ScheduledTasks", new XAttribute("clsid", ScheduledTasksClsid),
                new XElement("ImmediateTaskV2",
                    new XAttribute("clsid", ImmediateTaskV2Clsid),
                    new XAttribute("name", TaskName),
                    new XAttribute("image", "0"),
                    new XAttribute("changed", r.CreatedUtc.ToString("yyyy-MM-dd HH:mm:ss", CultureInfo.InvariantCulture)),
                    new XAttribute("uid", Braces(r.TaskUid)),
                    new XAttribute("userContext", "0"),
                    new XAttribute("removePolicy", "0"),
                    new XElement("Properties",
                        new XAttribute("action", "C"),
                        new XAttribute("name", TaskName),
                        new XAttribute("runAs", System),
                        new XAttribute("logonType", "S4U"),
                        task))));
    }

    /// <summary>Writes the backup folder and returns the path of ScheduledTasks.xml inside it.</summary>
    public static string WriteBackup(string backupRoot, GpoRequest r)
    {
        var folder = Path.Combine(backupRoot, Braces(r.BackupId));
        var machine = Path.Combine(folder, "DomainSysvol", "GPO", "Machine");
        var tasks = Path.Combine(machine, "Preferences", "ScheduledTasks");
        Directory.CreateDirectory(tasks);
        Directory.CreateDirectory(Path.Combine(folder, "DomainSysvol", "GPO", "User"));

        var tasksFile = Path.Combine(tasks, "ScheduledTasks.xml");
        SaveSingleLine(BuildScheduledTasks(r), tasksFile);
        SaveSingleLine(BuildBackup(r), Path.Combine(folder, "Backup.xml"));

        var instance = BackupInstance(r);
        SaveSingleLine(new XDocument(new XElement(instance)), Path.Combine(folder, "bkupInfo.xml"));
        SaveSingleLine(new XDocument(new XElement(Mfst + "Backups",
            new XAttribute(XNamespace.Xmlns + "mfst", Mfst.NamespaceName),
            new XAttribute("xmlns", Mfst.NamespaceName),
            new XAttribute(Mfst + "version", "1.0"),
            instance)), Path.Combine(backupRoot, "manifest.xml"));
        return tasksFile;
    }

    public static XDocument BuildBackup(GpoRequest r)
    {
        var policies = $@"\\{r.DomainFqdn}\sysvol\{r.DomainFqdn}\Policies\{Braces(r.GpoId)}\Machine";
        // GPMC stores files without an extension of their own under this ID.
        const string filesExtension = "{F15C46CD-82A0-4C2D-A210-5D0D3182A418}";

        return new XDocument(new XDeclaration("1.0", "utf-8", null),
            new XElement(Bkp + "GroupPolicyBackupScheme",
                // Declared last, so elements are written without a prefix, like GPMC does.
                new XAttribute(XNamespace.Xmlns + "bkp", Bkp.NamespaceName),
                new XAttribute("xmlns", Bkp.NamespaceName),
                new XAttribute(Bkp + "version", "2.0"),
                new XAttribute(Bkp + "type", "GroupPolicyBackupTemplate"),
                new XElement(Bkp + "GroupPolicyObject",
                    new XElement(Bkp + "SecurityGroups"),
                    new XElement(Bkp + "FilePaths"),
                    new XElement(Bkp + "GroupPolicyCoreSettings",
                        CData("ID", Braces(r.GpoId)),
                        CData("Domain", r.DomainFqdn),
                        new XElement(Bkp + "SecurityDescriptor", SecurityDescriptor),
                        CData("DisplayName", r.GpoName),
                        CData("Options", "1"),
                        CData("UserVersionNumber", "0"),
                        CData("MachineVersionNumber", "65537"),
                        CData("MachineExtensionGuids", $"[{PreferencesCse}{ScheduledTasksTool}][{ScheduledTasksCse}{ScheduledTasksTool}]"),
                        new XElement(Bkp + "UserExtensionGuids"),
                        new XElement(Bkp + "WMIFilter")),
                    new XElement(Bkp + "GroupPolicyExtension",
                        new XAttribute(Bkp + "ID", filesExtension),
                        new XAttribute(Bkp + "DescName", "Unknown Extension"),
                        FileSystemObject("FSObjectDir", policies, "Preferences"),
                        FileSystemObject("FSObjectDir", policies, @"Preferences\ScheduledTasks"),
                        FileSystemObject("FSObjectFile", policies, ScheduledTasksFile)))));
    }

    private static XElement FileSystemObject(string element, string sysvol, string relative) =>
        new(Bkp + element,
            new XAttribute(Bkp + "Path", $@"%GPO_MACH_FSPATH%\{relative}"),
            new XAttribute(Bkp + "SourceExpandedPath", $@"{sysvol}\{relative}"),
            new XAttribute(Bkp + "Location", $@"DomainSysvol\GPO\Machine\{relative}"));

    private static XElement BackupInstance(GpoRequest r) =>
        new(Mfst + "BackupInst",
            ManifestCData("GPOGuid", Braces(r.GpoId)),
            ManifestCData("GPODomain", r.DomainFqdn),
            ManifestCData("GPODomainGuid", Braces(Guid.Empty)),
            ManifestCData("GPODomainController", r.DomainFqdn),
            ManifestCData("BackupTime", r.CreatedUtc.ToString("yyyy-MM-dd'T'HH:mm:ss", CultureInfo.InvariantCulture)),
            ManifestCData("ID", Braces(r.BackupId)),
            ManifestCData("Comment", $"{Branding.ProductName} {Branding.Version}, pakket {r.ManifestHash[..12]}"),
            ManifestCData("GPODisplayName", r.GpoName));

    private static XElement CData(string name, string value) => new(Bkp + name, new XCData(value));

    private static XElement ManifestCData(string name, string value) => new(Mfst + name, new XCData(value));

    private static string Braces(Guid id) => id.ToString("B").ToUpperInvariant();

    /// <summary>GPMC writes these files on one line, and imports are reported to fail when they are reformatted.</summary>
    private static void SaveSingleLine(XDocument document, string path)
    {
        using var stream = File.Create(path);
        using var writer = XmlWriter.Create(stream, new XmlWriterSettings
        {
            Encoding = new UTF8Encoding(encoderShouldEmitUTF8Identifier: false),
            Indent = false,
            OmitXmlDeclaration = document.Declaration is null,
        });
        document.Save(writer);
    }
}
