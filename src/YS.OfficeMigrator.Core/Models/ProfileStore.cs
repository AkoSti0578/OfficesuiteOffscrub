using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace YS.OfficeMigrator.Core.Models;

public sealed class ProfileFormatException(string message, Exception? inner = null) : Exception(message, inner);

/// <summary>Reads and writes customer profiles as readable JSON.</summary>
public static class ProfileStore
{
    public const string Extension = ".ysoffice.json";

    public static JsonSerializerOptions JsonOptions { get; } = new()
    {
        WriteIndented = true,
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        PropertyNameCaseInsensitive = true,
        // Sections are created by the profile itself; fill them instead of replacing them.
        PreferredObjectCreationHandling = JsonObjectCreationHandling.Replace,
        // Customer names contain accents and ampersands; keep the file readable. It is never embedded in HTML.
        Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
        Converters = { new JsonStringEnumConverter(JsonNamingPolicy.CamelCase) },
    };

    public static string Serialize(MigrationProfile profile) => JsonSerializer.Serialize(profile, JsonOptions);

    public static MigrationProfile Deserialize(string json)
    {
        MigrationProfile? profile;
        try
        {
            profile = JsonSerializer.Deserialize<MigrationProfile>(json, JsonOptions);
        }
        catch (JsonException ex)
        {
            throw new ProfileFormatException("Dit bestand is geen geldig profiel of het is beschadigd.", ex);
        }

        if (profile is null || profile.SchemaVersion < 1 || HasMissingSection(profile))
        {
            throw new ProfileFormatException("Dit bestand is geen geldig profiel.");
        }

        if (profile.SchemaVersion > MigrationProfile.CurrentSchemaVersion)
        {
            throw new ProfileFormatException(
                $"Dit profiel is gemaakt met een nieuwere versie van {Branding.ProductName}. Werk de app eerst bij.");
        }

        return profile;
    }

    public static MigrationProfile Clone(MigrationProfile profile) => Deserialize(Serialize(profile));

    public static void Save(MigrationProfile profile, string path)
    {
        // Write next to the target first, so a crash or full disk never leaves half a profile behind.
        var temporary = path + ".tmp";
        File.WriteAllText(temporary, Serialize(profile));
        File.Move(temporary, path, overwrite: true);
    }

    public static MigrationProfile Load(string path) => Deserialize(File.ReadAllText(path));

    // Explicit nulls in a hand-edited file bypass the initialisers.
    private static bool HasMissingSection(MigrationProfile p) =>
        p.Project is null || p.Removal is null || p.Install is null || p.User is null || p.Deployment is null ||
        p.Removal.Releases is null || p.Removal.Families is null || p.Install.Languages is null ||
        p.Install.SourceLanguages is null || p.Install.ExcludedApps is null;
}
