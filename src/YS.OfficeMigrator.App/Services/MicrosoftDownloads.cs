using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Net.Http;
using System.Text.RegularExpressions;
using YS.OfficeMigrator.Core.Packaging;

namespace YS.OfficeMigrator.App.Services;

/// <summary>
/// Downloads the ODT and Get Help from Microsoft. A file is only used when Windows accepts its signature and Microsoft
/// signed it; the address alone proves nothing.
/// </summary>
public sealed partial class MicrosoftDownloads(HttpClient http, string cacheFolder) : IToolProvider
{
    public const string OdtUrl = "https://officecdn.microsoft.com/pr/wsus/setup.exe";
    public const string OdtPage = "https://www.microsoft.com/en-us/download/details.aspx?id=49117";
    public const string GetHelpUrl = "https://aka.ms/SaRA_EnterpriseVersionFiles";
    private const string GetHelpExe = "GetHelpCmd.exe";

    /// <summary>A cached Get Help is only used when it still works for this long.</summary>
    private static readonly TimeSpan MinimumLifetime = TimeSpan.FromDays(60);

    /// <summary>Replaced in tests; the real check needs Windows.</summary>
    public Func<string, Authenticode.Signature?> Verify { get; init; } = Authenticode.Verify;

    public async Task<OdtFile> GetOdtAsync(IProgress<BuildProgress> progress, CancellationToken cancel)
    {
        const string task = "Office Deployment Tool ophalen bij Microsoft";
        progress.Report(new BuildProgress(task));
        var folder = Path.Combine(cacheFolder, "ODT");
        var target = Path.Combine(folder, "setup.exe");
        Directory.CreateDirectory(folder);
        try
        {
            await DownloadAsync(OdtUrl, target + ".nieuw", task, progress, cancel).ConfigureAwait(false);
        }
        catch (Exception ex) when (ex is HttpRequestException or PackageException)
        {
            await DownloadFromPageAsync(target + ".nieuw", task, progress, cancel).ConfigureAwait(false);
        }

        RequireMicrosoft(target + ".nieuw", "setup.exe");
        File.Move(target + ".nieuw", target, overwrite: true);
        return new OdtFile(target, FileVersionInfo.GetVersionInfo(target).FileVersion ?? "");
    }

    public async Task<GetHelpFiles> GetGetHelpAsync(bool forceDownload, IProgress<BuildProgress> progress, CancellationToken cancel)
    {
        const string task = "Get Help ophalen bij Microsoft";
        var folder = Path.Combine(cacheFolder, "GetHelp");
        var cached = forceDownload ? null : ReadGetHelp(folder);
        if (cached?.ExpiresUtc - DateTime.UtcNow > MinimumLifetime)
        {
            return cached!;
        }

        progress.Report(new BuildProgress(task));
        Directory.CreateDirectory(cacheFolder);
        var zip = Path.Combine(cacheFolder, "GetHelp.zip");
        var fresh = folder + ".nieuw";
        DeleteFolder(fresh);
        try
        {
            await DownloadAsync(GetHelpUrl, zip, task, progress, cancel).ConfigureAwait(false);
        }
        catch (PackageException) when (cached is { ExpiresUtc: null })
        {
            // Nothing newer can be fetched now, and this one does not expire.
            return cached;
        }

        try
        {
            Extract(zip, fresh);
        }
        catch (InvalidDataException ex)
        {
            throw new PackageException("De download van Get Help is geen geldig zipbestand.", "Een proxy of firewall heeft het bestand waarschijnlijk vervangen. Sta aka.ms en microsoft.com toe.", ex);
        }

        File.Delete(zip);
        var executable = Directory.EnumerateFiles(fresh, GetHelpExe, SearchOption.AllDirectories).FirstOrDefault()
            ?? throw new PackageException("In de download van Microsoft zit geen GetHelpCmd.exe.", "Microsoft heeft de opzet veranderd. Zet de engine op Automatisch; dan is Get Help niet nodig.");
        RequireMicrosoft(executable, GetHelpExe);
        DeleteFolder(folder);
        // The program must be in the root of the folder; the client starts it from there.
        Directory.Move(Path.GetDirectoryName(executable)!, folder);
        DeleteFolder(fresh);
        return ReadGetHelp(folder)!;
    }

    /// <summary>What is known about a Get Help folder, or null when there is none.</summary>
    public GetHelpFiles? ReadGetHelp(string folder)
    {
        var executable = new FileInfo(Path.Combine(folder, GetHelpExe));
        if (!executable.Exists)
        {
            return null;
        }

        DateTime? linked;
        using (var stream = executable.OpenRead())
        {
            linked = GetHelpExpiry.ReadLinkTime(stream);
        }

        var built = GetHelpExpiry.BuildDate(DateTime.UtcNow, linked, Verify(executable.FullName)?.SignedUtc, executable.CreationTimeUtc, executable.LastWriteTimeUtc);
        var selectsVersion = GetHelpExpiry.SelectsVersion(folder);
        return new GetHelpFiles(folder, FileVersionInfo.GetVersionInfo(executable.FullName).FileVersion ?? "", built, selectsVersion ? GetHelpExpiry.Expiry(built) : null, selectsVersion);
    }

    /// <summary>Unpacks with the dates from the zip, because "created today" would hide the real age.</summary>
    public static void Extract(string zip, string folder)
    {
        Directory.CreateDirectory(folder);
        var root = Path.GetFullPath(folder) + Path.DirectorySeparatorChar;
        using var archive = ZipFile.OpenRead(zip);
        foreach (var entry in archive.Entries.Where(e => e.Name.Length > 0))
        {
            var target = Path.GetFullPath(Path.Combine(folder, entry.FullName));
            if (!target.StartsWith(root, StringComparison.OrdinalIgnoreCase))
            {
                throw new InvalidDataException("The archive points outside its folder.");
            }

            Directory.CreateDirectory(Path.GetDirectoryName(target)!);
            entry.ExtractToFile(target, overwrite: true);
            File.SetCreationTimeUtc(target, entry.LastWriteTime.UtcDateTime);
            File.SetLastWriteTimeUtc(target, entry.LastWriteTime.UtcDateTime);
        }
    }

    private void RequireMicrosoft(string path, string name)
    {
        if (!Authenticode.IsMicrosoft(Verify(path)))
        {
            File.Delete(path);
            throw new PackageException($"{name} heeft geen geldige handtekening van Microsoft.",
                "Het bestand is niet gebruikt. Controleer of een proxy downloads aanpast en probeer het op een ander netwerk.");
        }
    }

    private async Task DownloadFromPageAsync(string target, string task, IProgress<BuildProgress> progress, CancellationToken cancel)
    {
        string page;
        try
        {
            page = await http.GetStringAsync(OdtPage, cancel).ConfigureAwait(false);
        }
        catch (HttpRequestException ex)
        {
            throw Unreachable("de Office Deployment Tool", "officecdn.microsoft.com, www.microsoft.com en download.microsoft.com", ex);
        }

        var link = InstallerLink().Match(page);
        if (!link.Success)
        {
            throw new PackageException("De Office Deployment Tool is niet gevonden bij Microsoft.", "Microsoft heeft de downloadpagina veranderd. Sta officecdn.microsoft.com toe in de firewall; daar staat het bestand ook.");
        }

        var package = Path.Combine(cacheFolder, "odt-pakket.exe");
        var unpacked = Path.Combine(cacheFolder, "odt-uitgepakt");
        await DownloadAsync(link.Value, package, task, progress, cancel).ConfigureAwait(false);
        RequireMicrosoft(package, "Het ODT-pakket");
        DeleteFolder(unpacked);
        var start = new ProcessStartInfo(package) { UseShellExecute = true, Arguments = $"/quiet /extract:\"{unpacked}\"" };
        using (var process = Process.Start(start))
        {
            await process!.WaitForExitAsync(cancel).ConfigureAwait(false);
        }

        var setup = Path.Combine(unpacked, "setup.exe");
        if (!File.Exists(setup))
        {
            throw new PackageException("De Office Deployment Tool kon niet worden uitgepakt.", "Sta officecdn.microsoft.com toe in de firewall; dan is uitpakken niet nodig.");
        }

        File.Move(setup, target, overwrite: true);
        DeleteFolder(unpacked);
        File.Delete(package);
    }

    private async Task DownloadAsync(string url, string target, string task, IProgress<BuildProgress> progress, CancellationToken cancel)
    {
        try
        {
            using var response = await http.GetAsync(url, HttpCompletionOption.ResponseHeadersRead, cancel).ConfigureAwait(false);
            response.EnsureSuccessStatusCode();
            var final = response.RequestMessage!.RequestUri!;
            if (final.Scheme != Uri.UriSchemeHttps || !final.Host.EndsWith(".microsoft.com", StringComparison.OrdinalIgnoreCase))
            {
                throw new PackageException($"De download komt niet van Microsoft, maar van {final.Host}.", "Controleer de instellingen van de proxy of firewall.");
            }

            var length = response.Content.Headers.ContentLength;
            await using var input = await response.Content.ReadAsStreamAsync(cancel).ConfigureAwait(false);
            await using var output = File.Create(target);
            var buffer = new byte[128 * 1024];
            long done = 0;
            int read;
            while ((read = await input.ReadAsync(buffer, cancel).ConfigureAwait(false)) > 0)
            {
                await output.WriteAsync(buffer.AsMemory(0, read), cancel).ConfigureAwait(false);
                done += read;
                progress.Report(new BuildProgress(task, length > 0 ? (double)done / length : null));
            }

            if (length > 0 && done != length)
            {
                throw new HttpRequestException("The download stopped early.");
            }
        }
        catch (HttpRequestException ex) when (url == GetHelpUrl)
        {
            throw Unreachable("Get Help", "aka.ms en microsoft.com", ex);
        }
    }

    private static PackageException Unreachable(string what, string hosts, Exception ex) =>
        new($"Microsoft is niet bereikbaar om {what} op te halen.", $"Controleer de internetverbinding en sta in de firewall {hosts} toe. Melding: {ex.Message}", ex);

    private static void DeleteFolder(string folder)
    {
        if (Directory.Exists(folder))
        {
            Directory.Delete(folder, recursive: true);
        }
    }

    [GeneratedRegex(@"https://download\.microsoft\.com/download/[A-Za-z0-9/_.\-]+/officedeploymenttool_[0-9\-]+\.exe")]
    private static partial Regex InstallerLink();
}
