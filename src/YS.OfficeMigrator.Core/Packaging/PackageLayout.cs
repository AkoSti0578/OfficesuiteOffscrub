using System.Text;

namespace YS.OfficeMigrator.Core.Packaging;

/// <summary>Names and places inside a generated package.</summary>
public sealed class PackageLayout(string root)
{
    public string Root { get; } = root;

    public string Share => Path.Combine(Root, "1_Share");
    public string Gpo => Path.Combine(Root, "2_GPO");
    public string Setup => Path.Combine(Root, "3_Setup");
    public string Readme => Path.Combine(Root, "LEESMIJ.html");
    public string Profile => Path.Combine(Root, "profiel.ysoffice.json");

    public string Bootstrap => Path.Combine(Share, "bootstrap.ps1");
    public string Manifest => Path.Combine(Share, PackageManifest.FileName);
    public string Settings => Path.Combine(Share, "settings.json");
    public string Odt => Path.Combine(Share, "ODT");
    public string OdtSetup => Path.Combine(Odt, "setup.exe");
    public string OdtConfig => Path.Combine(Odt, "install.xml");
    public string GetHelp => Path.Combine(Share, "GetHelp");
    public string OffScrub => Path.Combine(Share, "OffScrub");
    public string GpoBackup => Path.Combine(Gpo, "Backup");
    public string GpoTasks => Path.Combine(Gpo, "ScheduledTasks.xml");
    public string GpoSettings => Path.Combine(Gpo, "gpo-settings.json");
    public string ShareSettings => Path.Combine(Setup, "share-settings.json");

    public static bool IsPackage(string folder) =>
        File.Exists(new PackageLayout(folder).Profile) && File.Exists(new PackageLayout(folder).Manifest);

    public static string FolderName(string customer, DateTime date) =>
        $"{SafeName(customer)}_OfficeMigratie_{date:yyyy-MM-dd}";

    /// <summary>Keeps letters with accents, drops everything Windows or a command line could trip over.</summary>
    public static string SafeName(string name)
    {
        var builder = new StringBuilder();
        foreach (var c in name.Trim())
        {
            if (char.IsLetterOrDigit(c) || c is '-' or '_')
            {
                builder.Append(c);
            }
            else if (builder.Length > 0 && builder[^1] != '-')
            {
                builder.Append('-');
            }
        }

        var safe = builder.ToString().Trim('-');
        safe = safe.Length > 40 ? safe[..40].TrimEnd('-') : safe;
        return safe.Length == 0 ? "Klant" : safe;
    }

    public static string FreeFolder(string parent, string name)
    {
        var path = Path.Combine(parent, name);
        for (var i = 2; Directory.Exists(path) || File.Exists(path); i++)
        {
            path = Path.Combine(parent, $"{name}_{i}");
        }

        return path;
    }
}
