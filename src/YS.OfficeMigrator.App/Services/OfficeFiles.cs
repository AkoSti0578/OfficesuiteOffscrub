using System.Diagnostics;
using System.IO;
using System.Text;
using YS.OfficeMigrator.Core.Packaging;

namespace YS.OfficeMigrator.App.Services;

/// <summary>Lets setup.exe download the Office files into the package. This installs nothing on this computer.</summary>
public sealed class OfficeFiles : IOfficeSourceDownloader
{
    // Measured sizes, rounded up: the shared part and one language.
    public const long SharedBytes = 3_300_000_000;
    public const long LanguageBytes = 420_000_000;

    public static long EstimateBytes(int languages) => SharedBytes + (languages * LanguageBytes);

    public async Task<string> DownloadAsync(string setupPath, string configurationXml, string sourcePath, IReadOnlyList<string> languages,
        int architecture, IProgress<BuildProgress> progress, CancellationToken cancel)
    {
        var expected = EstimateBytes(languages.Count);
        RequireSpace(sourcePath, expected);

        var configuration = Path.Combine(sourcePath, "download.xml");
        await File.WriteAllTextAsync(configuration, configurationXml, new UTF8Encoding(true), cancel).ConfigureAwait(false);
        try
        {
            var start = new ProcessStartInfo(setupPath) { UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = sourcePath };
            start.ArgumentList.Add("/download");
            start.ArgumentList.Add(configuration);
            using var process = Process.Start(start) ?? throw new InvalidOperationException("setup.exe did not start.");
            await using (cancel.Register(() => Stop(process)))
            {
                while (!process.HasExited)
                {
                    var size = SizeOf(sourcePath);
                    progress.Report(new BuildProgress($"Office-bestanden downloaden: {size / 1e9:0.0} van ongeveer {expected / 1e9:0.0} GB", Math.Min(0.99, (double)size / expected)));
                    await Task.WhenAny(process.WaitForExitAsync(CancellationToken.None), Task.Delay(1000, CancellationToken.None)).ConfigureAwait(false);
                }
            }

            cancel.ThrowIfCancellationRequested();
            if (process.ExitCode != 0)
            {
                throw new PackageException($"Office downloaden is mislukt (code {process.ExitCode}).",
                    "Controleer of officecdn.microsoft.com bereikbaar is, of er genoeg schijfruimte is en of de gekozen versie nog bestaat in dit kanaal.");
            }
        }
        catch (System.ComponentModel.Win32Exception ex)
        {
            throw new PackageException("setup.exe van Microsoft kon niet starten.", $"Een beveiligingsbeleid of virusscanner houdt het bestand tegen. Melding: {ex.Message}", ex);
        }
        finally
        {
            File.Delete(configuration);
        }

        return Validate(sourcePath, languages, architecture);
    }

    /// <summary>setup.exe can return 0 with files missing, so the result is checked as well.</summary>
    public static string Validate(string sourcePath, IReadOnlyList<string> languages, int architecture)
    {
        var bits = architecture == 32 ? "x86" : "x64";
        var data = Path.Combine(sourcePath, "Office", "Data");
        var version = Directory.Exists(data)
            ? Directory.EnumerateDirectories(data).Select(Path.GetFileName).Where(n => Version.TryParse(n, out _)).OrderByDescending(n => Version.Parse(n!)).FirstOrDefault()
            : null;
        List<string> missing = version is null ? ["de versiemap"] : [];
        if (!File.Exists(Path.Combine(data, architecture == 32 ? "v32.cab" : "v64.cab")))
        {
            missing.Add(architecture == 32 ? "v32.cab" : "v64.cab");
        }

        if (version is not null)
        {
            missing.AddRange(languages.Prepend("x-none").Select(l => $"stream.{bits}.{l}.dat").Where(f => !File.Exists(Path.Combine(data, version, f))));
        }

        return missing.Count == 0 ? version! : throw new PackageException("De Office-bestanden zijn niet compleet.",
            $"Dit ontbreekt: {string.Join(", ", missing)}. Genereer het pakket opnieuw.");
    }

    private static void RequireSpace(string folder, long bytes)
    {
        var root = Path.GetPathRoot(Path.GetFullPath(folder))!;
        // A UNC path has no drive letter; Windows then reports the problem itself while downloading.
        if (!root.StartsWith(@"\\", StringComparison.Ordinal) && new DriveInfo(root).AvailableFreeSpace is var free && free < bytes * 1.1)
        {
            throw new PackageException($"Te weinig ruimte op {root}",
                $"De Office-bestanden zijn ongeveer {bytes / 1e9:0.0} GB en er is {free / 1e9:0.0} GB vrij. Kies een andere uitvoermap of minder talen.");
        }
    }

    private static long SizeOf(string folder)
    {
        try
        {
            return new DirectoryInfo(folder).EnumerateFiles("*", SearchOption.AllDirectories).Sum(f => f.Length);
        }
        catch (IOException)
        {
            // setup.exe moves files while we count.
            return 0;
        }
    }

    private static void Stop(Process process)
    {
        try
        {
            process.Kill(entireProcessTree: true);
        }
        catch (InvalidOperationException)
        {
            // Already finished.
        }
    }
}
