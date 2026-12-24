using YS.OfficeMigrator.App.Services;

namespace YS.OfficeMigrator.App.Tests;

/// <summary>Uses files that Microsoft signed and that are on every computer with the .NET SDK or Edge.</summary>
public sealed class SignatureTests
{
    private static string? Signed { get; } = new[]
    {
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "dotnet", "dotnet.exe"),
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86), "Microsoft", "Edge", "Application", "msedge.exe"),
    }.FirstOrDefault(File.Exists);

    [Fact]
    public void Microsoft_file_is_accepted()
    {
        Assert.SkipWhen(Signed is null, "No signed Microsoft file on this computer");
        var signature = Authenticode.Verify(Signed!);
        Assert.True(Authenticode.IsMicrosoft(signature), signature?.ToString());
    }

    [Fact]
    public void Changed_file_is_refused()
    {
        Assert.SkipWhen(Signed is null, "No signed Microsoft file on this computer");
        var copy = Path.GetTempFileName();
        try
        {
            var bytes = File.ReadAllBytes(Signed!);
            bytes[bytes.Length / 2] ^= 0xFF;
            File.WriteAllBytes(copy, bytes);
            Assert.False(Authenticode.IsMicrosoft(Authenticode.Verify(copy)));
        }
        finally
        {
            File.Delete(copy);
        }
    }

    [Fact]
    public void Unsigned_file_is_refused() =>
        Assert.False(Authenticode.IsMicrosoft(Authenticode.Verify(typeof(SignatureTests).Assembly.Location)));

    [Fact]
    public void Looking_for_certificates_works_without_a_personal_store() => Assert.NotNull(ScriptSigner.FindCertificates());
}
