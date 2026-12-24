using System.Diagnostics;
using System.IO;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using YS.OfficeMigrator.Core.Packaging;

namespace YS.OfficeMigrator.App.Services;

public sealed record SigningCertificate(string Thumbprint, string Name);

/// <summary>Signs the generated scripts with a certificate of the engineer, through Set-AuthenticodeSignature.</summary>
public sealed class ScriptSigner(string toolFolder) : IScriptSigner
{
    private const string CodeSigning = "1.3.6.1.5.5.7.3.3";

    public static IReadOnlyList<SigningCertificate> FindCertificates()
    {
        using var store = new X509Store(StoreName.My, StoreLocation.CurrentUser);
        try
        {
            store.Open(OpenFlags.ReadOnly | OpenFlags.OpenExistingOnly);
        }
        catch (CryptographicException)
        {
            // A new user profile has no personal store yet.
            return [];
        }

        return [.. store.Certificates
            .Where(c => c.HasPrivateKey && c.NotAfter > DateTime.Now && c.Extensions.OfType<X509EnhancedKeyUsageExtension>().Any(e => e.EnhancedKeyUsages[CodeSigning] is not null))
            .OrderByDescending(c => c.NotAfter)
            .Select(c => new SigningCertificate(c.Thumbprint, $"{c.GetNameInfo(X509NameType.SimpleName, false)}, geldig tot {c.NotAfter:d MMMM yyyy}"))];
    }

    public async Task SignAsync(IReadOnlyList<string> scripts, string thumbprint, CancellationToken cancel)
    {
        var list = Path.GetTempFileName();
        try
        {
            await File.WriteAllLinesAsync(list, scripts, new UTF8Encoding(true), cancel).ConfigureAwait(false);
            var start = new ProcessStartInfo(Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe"))
            {
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardError = true,
                RedirectStandardOutput = true,
            };
            // Started from PowerShell 7, this app would pass on a module path that Windows PowerShell cannot use.
            start.Environment.Remove("PSModulePath");
            foreach (var argument in new[] { "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "RemoteSigned", "-File", Path.Combine(toolFolder, "Sign-Scripts.ps1"), "-ListPath", list, "-Thumbprint", thumbprint })
            {
                start.ArgumentList.Add(argument);
            }

            using var process = Process.Start(start)!;
            var output = process.StandardOutput.ReadToEndAsync(cancel);
            var error = process.StandardError.ReadToEndAsync(cancel);
            await process.WaitForExitAsync(cancel).ConfigureAwait(false);
            if (process.ExitCode != 0)
            {
                throw new PackageException("Ondertekenen is mislukt.",
                    $"Controleer het certificaat en of de tijdstempelserver bereikbaar is. Melding: {(await output.ConfigureAwait(false) + await error.ConfigureAwait(false)).Trim()}");
            }
        }
        finally
        {
            File.Delete(list);
        }
    }
}
