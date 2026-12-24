using System.Globalization;
using System.Text.Json;
using System.Text.Json.Nodes;
using YS.OfficeMigrator.Core.Models;
using YS.OfficeMigrator.Core.Validation;

namespace YS.OfficeMigrator.Core.Generators;

/// <param name="GetHelpExpiresUtc">Null when Get Help is not part of the package, or has no end date.</param>
/// <param name="HasOffScrub">False when the scripts were not available while generating.</param>
/// <param name="SourceVersion">Version of the Office files on the share, or null when they are not included.</param>
public sealed record PackageFacts(
    Guid PackageId,
    DateTime CreatedUtc,
    DateTime? GetHelpExpiresUtc = null,
    bool HasOffScrub = true,
    bool HasGetHelp = true,
    string? SourceVersion = null,
    bool HasCustomerLogo = false,
    bool GetHelpSelectsVersion = false);

/// <summary>Writes settings.json, the only place where the client scripts get the choices of the engineer from.</summary>
public static class SettingsGenerator
{
    public const string FileName = "settings.json";

    public static string Build(MigrationProfile p, PackageFacts facts)
    {
        var changes = ProfileValidator.ChangesMachines(p);
        var root = new JsonObject
        {
            ["schemaVersion"] = 1,
            ["packageId"] = facts.PackageId.ToString(),
            ["createdUtc"] = Utc(facts.CreatedUtc),
            ["generator"] = new JsonObject { ["product"] = Branding.ProductName, ["version"] = Branding.Version },
            ["mode"] = Name(p.Project.Mode),
            ["brand"] = new JsonObject
            {
                ["company"] = Branding.Company,
                ["product"] = Branding.ProductName,
                ["slogan"] = Branding.Slogan,
                ["customer"] = p.Project.CustomerName.Trim(),
                ["customerLogo"] = facts.HasCustomerLogo ? "client\\customer-logo.png" : null,
            },
            ["paths"] = new JsonObject
            {
                ["share"] = PathRules.Normalize(p.Project.SharePath),
                ["log"] = PathRules.Normalize(p.Project.LogPath),
            },
            ["removal"] = new JsonObject
            {
                ["enabled"] = changes && p.Removal.Enabled,
                ["engine"] = Name(p.Removal.Engine),
                ["releases"] = Array(p.Removal.Releases.Order(StringComparer.Ordinal)),
                ["families"] = Array(p.Removal.Families.Order(StringComparer.Ordinal)),
                ["cleanReinstall"] = p.Removal.CleanReinstall,
            },
            ["install"] = new JsonObject
            {
                ["enabled"] = changes && p.Install.Enabled,
                ["productId"] = p.Install.ProductId,
                ["architecture"] = p.Install.Architecture,
                ["channel"] = p.Install.Channel,
                ["version"] = NullIfEmpty(p.Install.Version),
                ["languageMode"] = Name(p.Install.LanguageMode),
                ["languages"] = Array(p.Install.Languages.Select(l => l.ToLowerInvariant())),
                ["whereInstalled"] = WhereInstalled(p.Install),
                ["onlyWhereOffice"] = p.Install.OnlyWhereOffice,
                ["excludedApps"] = Array(p.Install.ExcludedApps.Order(StringComparer.Ordinal)),
                ["source"] = Name(p.Install.Source),
                ["sourceVersion"] = facts.SourceVersion,
                ["sourceLanguages"] = facts.SourceVersion is null ? new JsonArray() : Array(OdtConfigGenerator.SourceLanguages(p.Install)),
            },
            ["user"] = new JsonObject
            {
                ["behaviour"] = Name(p.User.Behaviour),
                ["title"] = p.User.MessageTitle.Trim(),
                ["text"] = p.User.MessageText.Trim(),
                ["support"] = NullIfEmpty(p.User.SupportText),
                ["maxDeferrals"] = p.User.MaxDeferrals,
                ["deferralHours"] = p.User.DeferralHours,
                // Local time of the client on purpose: 17:00 means 17:00 on the user's own clock.
                ["deadline"] = p.User.Deadline?.ToString("yyyy-MM-dd'T'HH:mm:ss", CultureInfo.InvariantCulture),
                ["windowStart"] = p.User.WindowStart.ToString("HH:mm", CultureInfo.InvariantCulture),
                ["windowEnd"] = p.User.WindowEnd.ToString("HH:mm", CultureInfo.InvariantCulture),
                ["windowDays"] = Array(Days(p.User.WindowDays)),
                ["closeAppsCountdownMinutes"] = p.User.CloseAppsCountdownMinutes,
                ["restart"] = Name(p.User.Restart),
                ["restartCountdownMinutes"] = p.User.RestartCountdownMinutes,
                ["randomDelayMinutes"] = p.User.RandomDelayMinutes,
            },
            ["client"] = new JsonObject
            {
                ["allowServers"] = p.Deployment.AllowServers,
                ["allowDomainControllers"] = p.Deployment.AllowDomainControllers,
                ["allowMultiSessionHosts"] = p.Deployment.AllowMultiSessionHosts,
                ["requireAcPower"] = p.Deployment.RequireAcPower,
                ["maxAttempts"] = p.Deployment.MaxAttempts,
            },
            ["engines"] = new JsonObject
            {
                ["offScrub"] = facts.HasOffScrub,
                ["getHelp"] = facts.HasGetHelp,
                ["getHelpSelectsVersion"] = facts is { HasGetHelp: true, GetHelpSelectsVersion: true },
                ["getHelpExpiresUtc"] = facts.GetHelpExpiresUtc is { } expiry ? Utc(expiry) : null,
            },
        };

        return root.ToJsonString(Options).ReplaceLineEndings("\r\n") + "\r\n";
    }

    private static readonly JsonSerializerOptions Options = new(ProfileStore.JsonOptions);

    private static JsonArray WhereInstalled(InstallOptions o)
    {
        var array = new JsonArray();
        if (o.Visio == OptionalProductMode.WhereInstalled)
        {
            array.Add((JsonNode)new JsonObject { ["family"] = "visio", ["productId"] = o.VisioProductId });
        }

        if (o.ProjectApp == OptionalProductMode.WhereInstalled)
        {
            array.Add((JsonNode)new JsonObject { ["family"] = "project", ["productId"] = o.ProjectProductId });
        }

        return array;
    }

    private static IEnumerable<string> Days(WeekDays days) =>
        Enum.GetValues<WeekDays>()
            .Where(d => d is not (WeekDays.None or WeekDays.All or WeekDays.WorkDays) && days.HasFlag(d))
            .Select(d => d.ToString());

    private static JsonArray Array(IEnumerable<string> items) => new([.. items.Select(i => (JsonNode)JsonValue.Create(i)!)]);

    private static string Name<T>(T value) where T : struct, Enum => JsonNamingPolicy.CamelCase.ConvertName(value.ToString());

    private static string? NullIfEmpty(string? text) => string.IsNullOrWhiteSpace(text) ? null : text.Trim();

    private static string Utc(DateTime value) =>
        value.ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", CultureInfo.InvariantCulture);
}
