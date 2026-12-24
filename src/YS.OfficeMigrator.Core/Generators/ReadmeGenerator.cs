using System.Globalization;
using System.Text;
using YS.OfficeMigrator.Core.Models;
using YS.OfficeMigrator.Core.Validation;
using static YS.OfficeMigrator.Core.Generators.HtmlPage;

namespace YS.OfficeMigrator.Core.Generators;

/// <summary>LEESMIJ.html: the runbook with the values of this customer filled in.</summary>
public static class ReadmeGenerator
{
    private static readonly CultureInfo Dutch = CultureInfo.GetCultureInfo("nl-NL");

    /// <summary>The methods of this package in the order the client tries them.</summary>
    public static string? RemovalMethods(MigrationProfile p, PackageFacts facts)
    {
        if (!ProfileValidator.ChangesMachines(p) || !p.Removal.Enabled)
        {
            return null;
        }

        List<string> methods = [];
        if (facts.HasOffScrub && p.Removal.Engine != RemovalEngine.GetHelp)
        {
            methods.Add("OffScrub");
        }

        if (p.Removal.Engine == RemovalEngine.Auto)
        {
            methods.Add("het verwijderprogramma van Office zelf");
        }

        if (facts.HasGetHelp && p.Removal.Engine != RemovalEngine.OffScrub)
        {
            methods.Add(facts.GetHelpSelectsVersion ? "Get Help" : "Get Help (alleen als alle Office-producten weg mogen)");
        }

        var text = string.Join(", dan ", methods);
        return text.Length == 0 ? null : char.ToUpper(text[0], Dutch) + text[1..];
    }

    public static string Build(MigrationProfile p, PackageFacts facts, GpoRequest gpo)
    {
        var changes = ProfileValidator.ChangesMachines(p);
        var body = new StringBuilder();

        body.Append(KeyValues(
            ("Klant", p.Project.CustomerName),
            ("Domein", p.Project.DomainFqdn),
            ("Modus", ProfileSummary.Mode(p.Project.Mode)),
            ("Share", gpo.SharePath),
            ("Logmap", gpo.LogPath),
            ("GPO", gpo.GpoName),
            ("Geldt voor", DeploymentSettings.FilterGroup(p) ?? "Alle computers in de gekoppelde OU"),
            ("Office in dit pakket", facts.SourceVersion),
            ("Oude Office verwijderen met", RemovalMethods(p, facts)),
            ("Get Help werkt tot en met", facts.HasGetHelp && facts.GetHelpExpiresUtc is null ? "Deze versie heeft geen vervaldatum"
                : facts.GetHelpExpiresUtc?.ToLocalTime().ToString("d MMMM yyyy", Dutch))));

        if (facts.GetHelpExpiresUtc is { } expiry && expiry > facts.CreatedUtc)
        {
            body.Append($"<div class=\"let\"><b>Ververs dit pakket vóór {E(expiry.ToLocalTime().ToString("d MMMM yyyy", Dutch))}</b>" +
                "Get Help stopt 90 dagen nadat Microsoft het heeft gemaakt. Open het pakket in de app en kies <em>Pakket verversen</em>. " +
                "Zet daarna 1_Share opnieuw op de share en importeer de GPO opnieuw.</div>");
        }

        body.Append("<h2>Uitrollen in vijf stappen</h2>");
        Step(body, 1, "Share maken",
            $"<p>Kopieer deze hele map naar de fileserver <code>{E(PathRules.Server(gpo.SharePath))}</code>. Open daar Windows PowerShell als administrator in de map <code>3_Setup</code>. Bekijk eerst wat het script gaat doen:</p>" +
            Command(@".\New-YSOfficeShare.ps1 -WhatIf") +
            "<p>Klopt het? Voer het dan uit. Het script vraagt waar de bestanden moeten komen, maakt de shares, zet de rechten en kopieert het pakket.</p>" +
            Command(@".\New-YSOfficeShare.ps1") +
            $"<p>Schrijven mag alleen <b>{E(p.Deployment.AdminGroup)}</b>. Wie op deze share kan schrijven, bepaalt wat er met de hoogste rechten op alle machines draait.</p>");
        Step(body, 2, "GPO importeren",
            "<p>Doe dit op een domeincontroller of beheerwerkplek met de module GroupPolicy, in de map <code>2_GPO</code>:</p>" +
            Command(@".\Deploy-YSOfficeGpo.ps1 -WhatIf") + Command(@".\Deploy-YSOfficeGpo.ps1") +
            "<p>Het script maakt of werkt de GPO bij, zet het beveiligingsfilter en controleert daarna of de taak er goed in staat. De GPO is dan nog nergens actief.</p>");
        Step(body, 3, "GPO koppelen",
            (string.IsNullOrWhiteSpace(p.Deployment.TargetOu)
                ? "<p>Koppel de GPO in Groepsbeleidsbeheer aan de OU met werkplekken, of laat het script dat doen:</p>" +
                  Command($".\\Deploy-YSOfficeGpo.ps1 -LinkTo 'OU=Werkplekken,DC={string.Join(",DC=", p.Project.DomainFqdn.Trim().Split('.'))}'")
                : "<p>Het script koppelt alleen als u de OU opgeeft en bevestigt:</p>" +
                  Command($".\\Deploy-YSOfficeGpo.ps1 -LinkTo '{p.Deployment.TargetOu.Trim().Replace("'", "''", StringComparison.Ordinal)}'")) +
            "<p>Koppelen aan het hele domein weigert het script.</p>");
        Step(body, 4, "Eén machine testen",
            "<p>Voer op een testmachine als administrator uit:</p>" + Command("gpupdate /target:computer /force") +
            $"<p>Binnen een paar minuten staat er een map <code>C:\\ProgramData\\YellowSpring\\OfficeMigrator</code> en verschijnt de machine in <code>{E(gpo.LogPath)}</code>.</p>");
        Step(body, 5, "Voortgang volgen",
            $"<p>Open in {E(Branding.ProductName)} het onderdeel <b>Voortgang</b> en kies de logmap. Daar ziet u per machine de fase, de tijdlijn en eventuele fouten.</p>");

        if (changes)
        {
            body.Append("<h2>Noodrem</h2><p>Is er iets mis? Maak een leeg bestand met de naam <code>STOP</code> (zonder extensie) op de share:</p>")
                .Append(Command($"New-Item -ItemType File -Path '{gpo.SharePath.Replace("'", "''", StringComparison.Ordinal)}\\STOP'"))
                .Append("<p>Machines beginnen dan niet meer en stoppen zolang het verwijderen nog niet begonnen is. Een machine die al aan het verwijderen is, " +
                        "maakt de installatie altijd af. Anders zou de gebruiker zonder Office zitten. Verwijder het bestand om weer door te gaan.</p>");
        }

        body.Append("<h2>Wat er op een machine gebeurt</h2>");
        body.Append(changes
            ? "<ol><li>De GPO start een korte taak. Die controleert de bestanden aan de hand van controlegetallen en zet alles lokaal klaar.</li>" +
              "<li>De machine wordt geïnventariseerd en er komt een plan voor precies die machine.</li>" +
              (p.Install.Enabled ? "<li>De nieuwe Office-versie wordt volledig opgehaald en gecontroleerd. <b>Pas als die klaarstaat, gaat het verder.</b></li>" : "") +
              "<li>De gebruiker krijgt een melding en kan volgens uw instellingen uitstellen.</li>" +
              (p.Removal.Enabled ? "<li>De oude versies worden verwijderd. Daarna wordt opnieuw gekeken of ze echt weg zijn.</li>" : "") +
              (p.Install.Enabled ? "<li>Microsoft 365 wordt geïnstalleerd en gecontroleerd op product, versie, kanaal, talen en programma's.</li>" : "") +
              "<li>Het resultaat gaat naar de logmap. De taak en de tijdelijke bestanden worden opgeruimd.</li></ol>" +
              "<p>Stroomuitval, een herstart of een weggevallen netwerk is op elk moment veilig: de machine gaat verder waar ze was.</p>"
            : "<p>In deze modus verandert er niets. De machine rapporteert welke Office-versies, talen en 32-bits invoegtoepassingen er staan.</p>");

        body.Append("<h2>Uw keuzes</h2>");
        foreach (var (title, lines) in new[]
        {
            ("Verwijderen", ProfileSummary.Removal(p)), ("Installeren", ProfileSummary.Install(p)),
            ("Gebruiker", ProfileSummary.User(p)), ("GPO", ProfileSummary.Deployment(p)),
        })
        {
            body.Append($"<h3>{E(title)}</h3>").Append(KeyValues([.. lines.Select(l => (l.Label, (string?)l.Value))]));
        }

        var warnings = ProfileValidator.Validate(p, facts.CreatedUtc.ToLocalTime()).Where(i => i.Severity == IssueSeverity.Warning).ToList();
        if (warnings.Count > 0)
        {
            body.Append("<h2>Bevestigde waarschuwingen</h2><table><tbody>");
            foreach (var issue in warnings)
            {
                body.Append($"<tr><td><b>{E(issue.Title)}</b><br>{E(issue.Detail)}</td></tr>");
            }

            body.Append("</tbody></table>");
        }

        body.Append("<h2>GPO met de hand maken</h2><p>Lukt importeren niet, dan kan het ook zo:</p><ol>" +
            "<li>Maak in Groepsbeleidsbeheer een nieuwe, lege GPO en open die in de editor.</li>" +
            "<li>Ga naar <b>Computerconfiguratie &gt; Voorkeuren &gt; Instellingen van Configuratiescherm &gt; Geplande taken</b>.</li>" +
            "<li>Kopieer het bestand <code>2_GPO\\ScheduledTasks.xml</code> in Verkenner (Ctrl+C) en plak het in de lijst met geplande taken (Ctrl+V).</li>" +
            "<li>Controleer dat er een taak <b>" + E(GpoGenerator.TaskName) + "</b> van het type Onmiddellijke taak staat, die draait als NT AUTHORITY\\System.</li>" +
            "<li>Laat <b>Eenmalig toepassen</b> uit. De taak draait bij elke beleidsverversing opnieuw en stopt meteen als er niets te doen is.</li>" +
            "<li>Zet bij Beveiligingsfilter de juiste groep, en geef Domeincomputers leesrecht op het tabblad Delegering.</li></ol>");

        body.Append("<h2>Als het niet werkt</h2><table><thead><tr><th>Wat u ziet</th><th>Oorzaak en oplossing</th></tr></thead><tbody>" +
            Problem("Er gebeurt niets op de machine", "Kijk met <code>gpresult /r /scope computer</code> of de GPO wordt toegepast. Zo niet: controleer de koppeling, het filter en of de computer na toevoegen aan de groep opnieuw is gestart.") +
            Problem("Gebeurtenis 910 van YSOfficeMigratorStart", "De taak is gestopt voordat er iets gebeurde. In de tekst staat waarom. Meestal hoort het pakket op de share niet bij de GPO: importeer de GPO opnieuw.") +
            Problem("Scripts zijn niet toegestaan", "Een beleid voor uitvoering, AppLocker of App Control houdt het script tegen. Kies in de app bij Share en GPO een certificaat voor ondertekening en genereer het pakket opnieuw.") +
            Problem("Status Aandacht in het dashboard", "De machine is overgeslagen en er is niets veranderd. De reden staat erbij, bijvoorbeeld een product dat u wilt behouden maar dat niet naast Microsoft 365 kan bestaan.") +
            Problem("Status Mislukt in het dashboard", "De machine is gestopt na te veel pogingen. Zolang er niets is verwijderd, heeft de gebruiker de oude Office gewoon nog. Los de oorzaak op die in het dashboard staat en laat de machine opnieuw beginnen, als administrator op die machine:" +
                Command($@"powershell -ExecutionPolicy Bypass -File ""{PathRules.Normalize(p.Project.SharePath)}\client\Start-YSMigration.ps1"" -Reset") + "Daarna <code>gpupdate /target:computer</code>, of wacht op de volgende beleidsverversing.") +
            Problem("Een beheerscript start niet", "Een beleid voor uitvoering houdt het tegen, of Windows ziet het als gedownload bestand. Start het zo, vanuit de map van het script:" +
                Command(@"powershell -ExecutionPolicy Bypass -File .\Deploy-YSOfficeGpo.ps1 -WhatIf")) +
            Problem("Status Kritiek in het dashboard", "Office is verwijderd, maar Microsoft 365 staat er nog niet op. De machine blijft het zelf proberen. Kijk als eerste naar internettoegang en vrije schijfruimte.") +
            "</tbody></table>");

        body.Append("<h2>Opruimen na afloop</h2><p>Zijn alle machines klaar? Verwijder dan de koppeling en de GPO, en daarna de share:</p>" +
            Command(@".\Remove-YSOfficeGpo.ps1 -WhatIf") + Command(@".\Remove-YSOfficeGpo.ps1"));

        body.Append("<h2>Controlegetallen</h2>").Append(KeyValues(
            ("Pakket", facts.PackageId.ToString()),
            ("Gemaakt op", facts.CreatedUtc.ToLocalTime().ToString("d MMMM yyyy HH:mm", Dutch)),
            ("SHA256 van bootstrap.ps1", gpo.BootstrapHash),
            ("SHA256 van manifest.json", gpo.ManifestHash)));

        return HtmlPage.Build($"Office-migratie {p.Project.CustomerName.Trim()}", "Draaiboek voor de beheerder", body.ToString());
    }

    private static void Step(StringBuilder body, int number, string title, string html) =>
        body.Append($"<section class=\"stap\"><b>{number}</b><div><h3>{E(title)}</h3>{html}</div></section>");

    private static string Problem(string symptom, string solutionHtml) => $"<tr><td>{E(symptom)}</td><td>{solutionHtml}</td></tr>";
}
