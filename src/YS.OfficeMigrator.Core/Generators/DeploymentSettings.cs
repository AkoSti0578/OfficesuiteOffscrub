using System.Text.Json;
using System.Text.Json.Nodes;
using YS.OfficeMigrator.Core.Models;
using YS.OfficeMigrator.Core.Validation;

namespace YS.OfficeMigrator.Core.Generators;

/// <summary>
/// Values for the administrator scripts. The scripts themselves never change, so they can be signed once and reviewed once.
/// </summary>
public static class DeploymentSettings
{
    public static string Gpo(MigrationProfile p, GpoRequest r) => Text(new JsonObject
    {
        ["schemaVersion"] = 1,
        ["customer"] = p.Project.CustomerName.Trim(),
        ["mode"] = JsonNamingPolicy.CamelCase.ConvertName(p.Project.Mode.ToString()),
        ["domain"] = r.DomainFqdn,
        ["gpoName"] = r.GpoName,
        ["backupId"] = r.BackupId.ToString("B").ToUpperInvariant(),
        ["taskName"] = GpoGenerator.TaskName,
        ["bootstrapHash"] = r.BootstrapHash,
        ["manifestHash"] = r.ManifestHash,
        ["share"] = r.SharePath,
        ["filterGroup"] = FilterGroup(p),
        ["targetOu"] = string.IsNullOrWhiteSpace(p.Deployment.TargetOu) ? null : p.Deployment.TargetOu.Trim(),
    });

    public static string Share(MigrationProfile p, string manifestHash) => Text(new JsonObject
    {
        ["schemaVersion"] = 1,
        ["customer"] = p.Project.CustomerName.Trim(),
        ["domain"] = p.Project.DomainFqdn.Trim(),
        ["share"] = PathRules.Normalize(p.Project.SharePath),
        ["log"] = PathRules.Normalize(p.Project.LogPath),
        ["adminGroup"] = p.Deployment.AdminGroup.Trim(),
        ["manifestHash"] = manifestHash,
    });

    /// <summary>In a pilot only the pilot group counts, whatever the production filter says.</summary>
    public static string? FilterGroup(MigrationProfile p)
    {
        var group = p.Project.Mode == MigrationMode.Pilot ? p.Deployment.PilotGroup : p.Deployment.SecurityFilterGroup;
        return string.IsNullOrWhiteSpace(group) ? null : group.Trim();
    }

    private static string Text(JsonObject json) =>
        json.ToJsonString(ProfileStore.JsonOptions).ReplaceLineEndings("\r\n") + "\r\n";
}
