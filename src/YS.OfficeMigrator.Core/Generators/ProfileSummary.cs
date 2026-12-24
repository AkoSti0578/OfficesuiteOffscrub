using System.Globalization;
using YS.OfficeMigrator.Core.Catalog;
using YS.OfficeMigrator.Core.Models;
using YS.OfficeMigrator.Core.Validation;

namespace YS.OfficeMigrator.Core.Generators;

public sealed record SummaryLine(string Label, string Value);

/// <summary>The choices of the engineer in plain Dutch, for the summary pane, the review step and LEESMIJ.html.</summary>
public static class ProfileSummary
{
    private static readonly ProductCatalog Catalog = ProductCatalog.Default;
    private static readonly CultureInfo Dutch = CultureInfo.GetCultureInfo("nl-NL");

    public static IReadOnlyList<SummaryLine> Project(MigrationProfile p) =>
    [
        new("Klant", Text(p.Project.CustomerName)),
        new("Domein", Text(p.Project.DomainFqdn)),
        new("Modus", Mode(p.Project.Mode)),
        new("Share", Text(p.Project.SharePath)),
        new("Logmap", Text(p.Project.LogPath)),
    ];

    public static IReadOnlyList<SummaryLine> Removal(MigrationProfile p)
    {
        if (!ProfileValidator.ChangesMachines(p))
        {
            return [new("Verwijderen", "Niets: deze modus rapporteert alleen")];
        }

        if (!p.Removal.Enabled)
        {
            return [new("Verwijderen", "Uit")];
        }

        return
        [
            new("MSI", Releases(p, OfficeTechnology.Msi)),
            new("Click-to-Run", Releases(p, OfficeTechnology.C2R)),
            new("Store", p.Removal.Releases.Contains(ReleaseKeys.Appx) ? "Verwijderen" : "Behouden"),
            new("Behouden", Kept(p)),
            new("Engine", Engine(p.Removal.Engine)),
        ];
    }

    public static IReadOnlyList<SummaryLine> Install(MigrationProfile p)
    {
        if (!ProfileValidator.ChangesMachines(p))
        {
            return [new("Installeren", "Niets: deze modus rapporteert alleen")];
        }

        if (!p.Install.Enabled)
        {
            return [new("Installeren", "Uit")];
        }

        var o = p.Install;
        List<SummaryLine> lines =
        [
            new("Product", $"{Catalog.FindSuite(o.ProductId)?.Name ?? o.ProductId}, {o.Architecture}-bit"),
            new("Kanaal", (Catalog.FindChannel(o.Channel)?.Name ?? o.Channel) + (string.IsNullOrWhiteSpace(o.Version) ? "" : $", versie {o.Version}")),
            new("Talen", Languages(o)),
            new("Visio", Optional(o.Visio)),
            new("Project", Optional(o.ProjectApp)),
            new("Zonder", o.ExcludedApps.Count == 0 ? "Alles wordt geïnstalleerd" : string.Join(", ", o.ExcludedApps.Select(a => ShortAppName(a)))),
            new("Bron", Source(o.Source)),
            new("Machines zonder Office", o.OnlyWhereOffice ? "Worden overgeslagen" : "Krijgen het ook"),
        ];
        if (o.SharedComputerLicensing)
        {
            lines.Add(new("Activering", "Gedeeld (RDS, AVD, gedeelde pc's)"));
        }

        return lines;
    }

    public static IReadOnlyList<SummaryLine> User(MigrationProfile p)
    {
        if (!ProfileValidator.ChangesMachines(p))
        {
            return [new("Gebruiker", "Merkt hier niets van")];
        }

        var o = p.User;
        List<SummaryLine> lines = [new("Aanpak", Behaviour(o))];
        if (o.Behaviour == UserBehaviour.Notify)
        {
            lines.Add(new("Uitstellen", o.MaxDeferrals == 0 ? "Niet mogelijk" : $"{o.MaxDeferrals} keer, telkens {o.DeferralHours} uur"));
        }

        lines.Add(new("Uiterste datum", o.Deadline is { } d ? d.ToString("dddd d MMMM yyyy 'om' HH:mm", Dutch) : "Geen"));
        lines.Add(new("Herstarten", o.Restart switch
        {
            RestartMode.Never => "Nooit automatisch",
            RestartMode.Always => $"Altijd, na {o.RestartCountdownMinutes} minuten aftellen",
            _ => $"Alleen als het nodig is, na {o.RestartCountdownMinutes} minuten aftellen",
        }));
        lines.Add(new("Spreiding", o.RandomDelayMinutes == 0 ? "Geen" : $"Start binnen {o.RandomDelayMinutes} minuten"));
        return lines;
    }

    public static IReadOnlyList<SummaryLine> Deployment(MigrationProfile p)
    {
        var o = p.Deployment;
        return
        [
            new("GPO", Text(o.GpoName)),
            new("Geldt voor", DeploymentSettings.FilterGroup(p) ?? "Alle computers in de gekoppelde OU"),
            new("Koppelen aan", string.IsNullOrWhiteSpace(o.TargetOu) ? "Nog niet; dat doet u zelf" : o.TargetOu),
            new("Beheergroep share", Text(o.AdminGroup)),
            new("Servers", o switch
            {
                { AllowServers: false, AllowDomainControllers: false, AllowMultiSessionHosts: false } => "Worden overgeslagen",
                _ => "Toegestaan: " + string.Join(", ", new[]
                {
                    o.AllowServers ? "servers" : null,
                    o.AllowMultiSessionHosts ? "RDS- en AVD-hosts" : null,
                    o.AllowDomainControllers ? "domeincontrollers" : null,
                }.OfType<string>()),
            }),
        ];
    }

    public static string Mode(MigrationMode mode) => mode switch
    {
        MigrationMode.Inventory => "Inventariseren: verandert niets",
        MigrationMode.Pilot => "Pilot: alleen de pilotgroep",
        _ => "Productie",
    };

    public static string Engine(RemovalEngine engine) => engine switch
    {
        RemovalEngine.OffScrub => "Alleen OffScrub",
        RemovalEngine.GetHelp => "Alleen Get Help",
        _ => "Automatisch: OffScrub, dan Office zelf, dan Get Help",
    };

    public static string Source(OfficeSource source) => source switch
    {
        OfficeSource.Cdn => "Office CDN (internet)",
        OfficeSource.Share => "Alleen de share",
        _ => "Share, met het Office CDN als terugval",
    };

    public static string ShortAppName(string id) => (Catalog.FindApp(id)?.Name ?? id).Split('(')[0].Trim();

    private static string Languages(InstallOptions o)
    {
        var names = string.Join(", ", o.Languages.Select(l => Catalog.FindLanguage(l)?.Name ?? l));
        return o.LanguageMode switch
        {
            LanguageMode.MatchOs => $"Taal van Windows, anders {names}",
            LanguageMode.MatchPrevious => $"Zelfde als voorheen, anders {names}",
            _ => names,
        };
    }

    private static string Optional(OptionalProductMode mode) => mode switch
    {
        OptionalProductMode.Always => "Altijd",
        OptionalProductMode.WhereInstalled => "Alleen waar het al stond",
        _ => "Niet",
    };

    private static string Behaviour(UserOptions o) => o.Behaviour switch
    {
        UserBehaviour.NoUser => "Alleen als niemand is aangemeld",
        UserBehaviour.TimeWindow => $"Tussen {o.WindowStart:HH\\:mm} en {o.WindowEnd:HH\\:mm}",
        _ => "Melding met uitstelmogelijkheid",
    };

    private static string Releases(MigrationProfile p, OfficeTechnology technology)
    {
        var all = Catalog.Releases.Where(r => r.Technology == technology).ToList();
        var selected = all.Where(r => p.Removal.Releases.Contains(r.Key)).ToList();
        return selected.Count == 0 ? "Niets" : selected.Count == all.Count ? "Alle versies" :
            string.Join(", ", selected.Select(r => r.Name.Replace("Office ", "", StringComparison.Ordinal)));
    }

    private static string Kept(MigrationProfile p)
    {
        var kept = Catalog.Families.Where(f => !p.Removal.Families.Contains(f.Key)).Select(f => f.Name).ToList();
        return kept.Count == 0 ? "Niets" : string.Join(", ", kept);
    }

    private static string Text(string? value) => string.IsNullOrWhiteSpace(value) ? "–" : value.Trim();
}
