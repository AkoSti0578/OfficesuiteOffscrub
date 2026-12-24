namespace YS.OfficeMigrator.Core.Packaging;

/// <param name="Fraction">0 to 1, or null when the duration is unknown.</param>
public sealed record BuildProgress(string Message, double? Fraction = null);

/// <summary>A problem the engineer can solve; the message is shown as is.</summary>
public sealed class PackageException(string message, string solution, Exception? inner = null) : Exception(message, inner)
{
    public string Solution { get; } = solution;
}

/// <param name="ExpiresUtc">Moment after which GetHelpCmd refuses to run, calculated conservatively; null for builds without an end date.</param>
/// <param name="SelectsVersion">False for builds that ignore the documentation and always remove every Office product.</param>
public sealed record GetHelpFiles(string Folder, string Version, DateTime BuiltUtc, DateTime? ExpiresUtc, bool SelectsVersion);

public sealed record OdtFile(string SetupPath, string Version);

/// <summary>Downloads tools from Microsoft and refuses anything without a valid Microsoft signature.</summary>
public interface IToolProvider
{
    Task<OdtFile> GetOdtAsync(IProgress<BuildProgress> progress, CancellationToken cancel);

    Task<GetHelpFiles> GetGetHelpAsync(bool forceDownload, IProgress<BuildProgress> progress, CancellationToken cancel);
}

public interface IOfficeSourceDownloader
{
    /// <summary>Runs setup.exe /download and returns the version that was downloaded.</summary>
    Task<string> DownloadAsync(string setupPath, string configurationXml, string sourcePath, IReadOnlyList<string> languages,
        int architecture, IProgress<BuildProgress> progress, CancellationToken cancel);
}

/// <summary>Signs the generated scripts for customers that enforce AllSigned, AppLocker or App Control.</summary>
public interface IScriptSigner
{
    Task SignAsync(IReadOnlyList<string> scripts, string thumbprint, CancellationToken cancel);
}
