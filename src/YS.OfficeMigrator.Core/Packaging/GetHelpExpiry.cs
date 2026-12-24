using System.Buffers.Binary;

namespace YS.OfficeMigrator.Core.Packaging;

/// <summary>
/// Microsoft: "each build of the application stops working 90 days after the Created date that's listed for the
/// GetHelpCmd.exe file". Copying and unzipping can change that date, so every date that says something about the build
/// is considered and the earliest one counts. A package can then only be refreshed too early, never too late.
/// </summary>
public static class GetHelpExpiry
{
    public const int LifetimeDays = 90;

    public static DateTime BuildDate(DateTime nowUtc, params DateTime?[] candidatesUtc)
    {
        // Reproducible builds store a hash instead of a time in the PE header; such values fall outside this range.
        var plausible = candidatesUtc.OfType<DateTime>().Where(d => d <= nowUtc.AddDays(1) && d > nowUtc.AddDays(-730)).ToList();
        return plausible.Count > 0 ? plausible.Min() : nowUtc;
    }

    public static DateTime Expiry(DateTime buildDateUtc) => buildDateUtc.AddDays(LifetimeDays);

    /// <summary>Reads the link time from the PE header, or null when the file is not an executable.</summary>
    public static DateTime? ReadLinkTime(Stream file)
    {
        Span<byte> buffer = stackalloc byte[64];
        file.Position = 0;
        if (file.ReadAtLeast(buffer, 64, throwOnEndOfStream: false) < 64 || buffer[0] != 'M' || buffer[1] != 'Z')
        {
            return null;
        }

        file.Position = BinaryPrimitives.ReadUInt32LittleEndian(buffer[60..]);
        if (file.ReadAtLeast(buffer[..12], 12, throwOnEndOfStream: false) < 12 || buffer[0] != 'P' || buffer[1] != 'E')
        {
            return null;
        }

        return DateTimeOffset.FromUnixTimeSeconds(BinaryPrimitives.ReadUInt32LittleEndian(buffer[8..])).UtcDateTime;
    }
}
