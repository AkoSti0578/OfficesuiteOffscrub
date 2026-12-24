namespace YS.OfficeMigrator.Core.Packaging;

/// <summary>
/// Puts 1_Share on the share and returns the files that do not belong to this package. The manifest and the bootstrap go last: machines that start halfway find the old package
/// or a mismatch, and in both cases do nothing.
/// </summary>
public static class PackagePublisher
{
    private const int BufferSize = 1024 * 1024;

    public static async Task<IReadOnlyList<string>> PublishAsync(string packageFolder, string sharePath, IProgress<BuildProgress> progress, CancellationToken cancel)
    {
        var layout = new PackageLayout(packageFolder);
        var manifest = PackageManifest.Parse(await File.ReadAllTextAsync(layout.Manifest, cancel).ConfigureAwait(false));
        if (!Directory.Exists(sharePath))
        {
            throw new PackageException($"De share {sharePath} is niet bereikbaar.",
                "Maak de share eerst met 3_Setup\\New-YSOfficeShare.ps1, of controleer het pad en uw rechten.");
        }

        var total = Math.Max(1, manifest.Files.Sum(f => f.Size));
        long done = 0;
        foreach (var file in manifest.Files)
        {
            cancel.ThrowIfCancellationRequested();
            var source = Local(layout.Share, file.Path);
            var target = Local(sharePath, file.Path);
            var before = done;
            if (!await IsSameAsync(target, file, cancel).ConfigureAwait(false))
            {
                await CopyAsync(source, target, bytes => progress.Report(new BuildProgress($"Kopiëren naar {sharePath}", (double)(before + bytes) / total)), cancel).ConfigureAwait(false);
                if (!await IsSameAsync(target, file, cancel).ConfigureAwait(false))
                {
                    throw new PackageException($"{file.Path} is niet goed aangekomen.", "Controleer de verbinding met de fileserver en probeer het opnieuw.");
                }
            }

            done += file.Size;
            progress.Report(new BuildProgress($"Kopiëren naar {sharePath}", (double)done / total));
        }

        // The bootstrap is not in the manifest: the GPO holds its hash.
        foreach (var path in new[] { layout.Bootstrap, layout.Manifest })
        {
            await CopyAsync(path, Path.Combine(sharePath, Path.GetFileName(path)), _ => { }, cancel).ConfigureAwait(false);
        }

        // Left-overs of an earlier package are harmless, because only files in the manifest are used, but they confuse people.
        var wanted = manifest.Files.Select(f => f.Path).Concat([PackageManifest.FileName, "bootstrap.ps1", "STOP", "STOP.txt"]).ToHashSet(StringComparer.OrdinalIgnoreCase);
        return [.. Directory.EnumerateFiles(sharePath, "*", SearchOption.AllDirectories)
            .Select(f => Path.GetRelativePath(sharePath, f).Replace('/', '\\'))
            .Where(f => !wanted.Contains(f))
            .Order(StringComparer.OrdinalIgnoreCase)];
    }

    private static string Local(string root, string relative) => Path.Combine(root, relative.Replace('\\', Path.DirectorySeparatorChar));

    private static async Task<bool> IsSameAsync(string path, ManifestFile file, CancellationToken cancel) =>
        new FileInfo(path) is { Exists: true } info && info.Length == file.Size &&
        (await PackageManifest.HashAsync(path, cancel).ConfigureAwait(false)).Equals(file.Sha256, StringComparison.OrdinalIgnoreCase);

    private static async Task CopyAsync(string source, string target, Action<long> report, CancellationToken cancel)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(target)!);
        var temporary = target + ".nieuw";
        await using (var input = new FileStream(source, FileMode.Open, FileAccess.Read, FileShare.Read, BufferSize, useAsync: true))
        await using (var output = new FileStream(temporary, FileMode.Create, FileAccess.Write, FileShare.None, BufferSize, useAsync: true))
        {
            var buffer = new byte[BufferSize];
            long copied = 0;
            int read;
            while ((read = await input.ReadAsync(buffer, cancel).ConfigureAwait(false)) > 0)
            {
                await output.WriteAsync(buffer.AsMemory(0, read), cancel).ConfigureAwait(false);
                report(copied += read);
            }
        }

        // Get Help stops working 90 days after its creation date, so that date has to survive the copy.
        File.SetCreationTimeUtc(temporary, File.GetCreationTimeUtc(source));
        File.SetLastWriteTimeUtc(temporary, File.GetLastWriteTimeUtc(source));
        File.Move(temporary, target, overwrite: true);
    }
}
