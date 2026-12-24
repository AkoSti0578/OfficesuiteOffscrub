using System.Text.RegularExpressions;
using YS.OfficeMigrator.Core.Catalog;
using YS.OfficeMigrator.Core.Generators;
using YS.OfficeMigrator.Core.Models;

namespace YS.OfficeMigrator.Core.Validation;

/// <summary>
/// Checks a profile against the facts recorded in docs/BRONNEN.md. The client scripts repeat the checks that
/// depend on the actual machine, because only there the installed products and their bitness are known.
/// </summary>
public static partial class ProfileValidator
{
    private static readonly ProductCatalog Catalog = ProductCatalog.Default;

    [GeneratedRegex(@"^16\.0\.\d{4,6}\.\d{4,6}$")]
    private static partial Regex VersionPattern();

    [GeneratedRegex(@"^[A-Za-z0-9+/=_\-\.]+$")]
    private static partial Regex TenantKeyPattern();

    /// <param name="offScrubAvailable">False when the scripts are neither part of the app nor added by the engineer.</param>
    public static IReadOnlyList<ValidationIssue> Validate(MigrationProfile profile, DateTime now, bool offScrubAvailable = true)
    {
        List<ValidationIssue> issues =
        [
            .. Project(profile),
            .. Removal(profile, offScrubAvailable),
            .. Combinations(profile),
            .. Install(profile),
            .. User(profile, now),
            .. Deployment(profile),
        ];

        return [.. issues.OrderByDescending(i => i.Severity).ThenBy(i => i.Step)];
    }

    /// <summary>True when the package will change machines; an inventory package never does.</summary>
    public static bool ChangesMachines(MigrationProfile p) => p.Project.Mode != MigrationMode.Inventory;

    private static IEnumerable<ValidationIssue> Project(MigrationProfile p)
    {
        const WizardStep step = WizardStep.Project;
        var o = p.Project;

        if (string.IsNullOrWhiteSpace(o.CustomerName))
        {
            yield return Error("project.customer", step, "Vul de klantnaam in",
                "De klantnaam komt in de gebruikersmelding, het draaiboek en de naam van de map.");
        }
        else if (o.CustomerName.Length > 80 || o.CustomerName.Any(char.IsControl))
        {
            yield return Error("project.customer.invalid", step, "De klantnaam is te lang of bevat vreemde tekens",
                "Gebruik maximaal 80 tekens, zonder regeleinden of tabs.");
        }

        if (!PathRules.IsFqdn(o.DomainFqdn))
        {
            yield return Error("project.domain", step, "Vul het domein in als FQDN",
                "Bijvoorbeeld ad.klant.nl. De korte NetBIOS-naam is niet genoeg om de GPO te kunnen importeren.");
        }

        if (!PathRules.IsUnc(o.SharePath))
        {
            yield return Error("project.share", step, "Vul een geldig sharepad in",
                @"Gebruik een netwerkpad zoals \\server.ad.klant.nl\OfficeMigratie$. Een procentteken of aanhalingsteken " +
                "kan niet, omdat Groepsbeleid dat in de taak anders uitlegt.");
        }
        else
        {
            foreach (var issue in ServerIssues(o.SharePath))
            {
                yield return issue;
            }
        }

        if (!PathRules.IsUnc(o.LogPath))
        {
            yield return Error("project.log", step, "Vul een geldig logpad in",
                @"Gebruik een netwerkpad zoals \\server.ad.klant.nl\OfficeMigratieLog$. Hier schrijven de machines hun status.",
                PathRules.IsUnc(o.SharePath) ? new QuickFix("Pad voorstellen", SuggestLogPath) : null);
        }
        else if (PathRules.IsSameOrInside(o.LogPath, o.SharePath) || PathRules.IsSameOrInside(o.SharePath, o.LogPath))
        {
            yield return Error("project.log.overlap", step, "Het logpad en het sharepad mogen elkaar niet overlappen",
                "Computers mogen in de logmap schrijven. Staat die in de pakketmap, dan kan een besmette machine het " +
                "pakket voor alle andere machines aanpassen.",
                new QuickFix("Aparte logshare gebruiken", SuggestLogPath));
        }
    }

    private static IEnumerable<ValidationIssue> ServerIssues(string sharePath)
    {
        const WizardStep step = WizardStep.Project;
        var server = PathRules.Server(sharePath)!;
        var share = PathRules.ShareName(sharePath)!;

        if (share.Equals("SYSVOL", StringComparison.OrdinalIgnoreCase) || share.Equals("NETLOGON", StringComparison.OrdinalIgnoreCase))
        {
            yield return Error("project.share.sysvol", step, "Zet het pakket niet in SYSVOL of NETLOGON",
                "Die mappen worden naar elke domeincontroller gerepliceerd. Gigabytes aan Office-bestanden horen daar niet. " +
                "Gebruik een gewone share.");
        }
        else if (server.Equals("localhost", StringComparison.OrdinalIgnoreCase) || server.StartsWith("127.", StringComparison.Ordinal))
        {
            yield return Error("project.share.localhost", step, "Het sharepad wijst naar de eigen computer",
                "Elke machine zou dan bij zichzelf zoeken. Gebruik de naam van de fileserver.");
        }
        else if (PathRules.IsIpAddress(server))
        {
            yield return Warning("project.share.ip", step, "Het sharepad gebruikt een IP-adres",
                "Computeraccounts melden zich dan aan met NTLM in plaats van Kerberos. Dat wordt vaak geblokkeerd. " +
                "Gebruik de volledige naam van de server.");
        }
        else if (!server.Contains('.'))
        {
            yield return Info("project.share.shortname", step, "Gebruik liever de volledige servernaam",
                $"Met \"{server}\" zonder domeinnaam kan de naamomzetting via VPN mislukken.");
        }
    }

    public static void SuggestLogPath(MigrationProfile p)
    {
        var server = PathRules.Server(p.Project.SharePath);
        var share = PathRules.ShareName(p.Project.SharePath);
        if (server is null || share is null)
        {
            return;
        }

        p.Project.LogPath = $@"\\{server}\{share.TrimEnd('$')}Log$";
    }

    private static IEnumerable<ValidationIssue> Removal(MigrationProfile p, bool offScrubAvailable)
    {
        const WizardStep step = WizardStep.Removal;
        var o = p.Removal;

        if (!ChangesMachines(p))
        {
            yield break;
        }

        if (!o.Enabled && !p.Install.Enabled)
        {
            yield return Error("removal.nothing", step, "Er is niets om te doen",
                "Verwijderen en installeren staan allebei uit. Zet er minstens één aan, of kies de modus Inventariseren.");
            yield break;
        }

        if (!o.Enabled)
        {
            yield return Warning("removal.disabled", step, "Oude Office-versies blijven staan",
                "Machines waarop een versie staat die niet naast Microsoft 365 kan bestaan, worden overgeslagen en " +
                "verschijnen in het dashboard als aandachtspunt.",
                new QuickFix("Verwijderen aanzetten", x => x.Removal.Enabled = true));
            yield break;
        }

        if (o.Releases.Count == 0 || o.Families.Count == 0)
        {
            yield return Error("removal.empty", step, "Er is geen Office-versie gekozen om te verwijderen",
                "Kies minstens één versie en één productsoort, of zet verwijderen uit.",
                new QuickFix("Standaardselectie herstellen", ResetSelection));
            yield break;
        }

        if (!p.Install.Enabled)
        {
            yield return Warning("removal.only", step, "Gebruikers houden geen Office over",
                "Microsoft 365 installeren staat uit. De client verwijdert Office dan zonder te controleren of er een " +
                "nieuwe versie klaarstaat. Kies dit alleen als Office op een andere manier wordt geïnstalleerd.",
                new QuickFix("Installeren aanzetten", x => x.Install.Enabled = true));
        }

        if (o.Engine == RemovalEngine.OffScrub && !offScrubAvailable)
        {
            yield return Error("removal.offscrub.missing", step, "De OffScrub-scripts ontbreken nog",
                "Voeg in deze stap de map met de scripts van Microsoft toe, of zet de engine op Automatisch. Dan gebruikt de client " +
                "het verwijderprogramma van Office zelf.",
                new QuickFix("Engine op Automatisch zetten", x => x.Removal.Engine = RemovalEngine.Auto));
        }

        if (o.Engine == RemovalEngine.Auto && !offScrubAvailable)
        {
            yield return Warning("removal.offscrub.absent", step, "OffScrub zit niet in dit pakket",
                "De client gebruikt nu het verwijderprogramma van Office zelf. Dat verwijdert precies de gekozen producten en heeft geen " +
                "VBScript of internet nodig. Een beschadigde oude Office kan het soms niet weghalen. Hebt u de scripts van Microsoft, " +
                "voeg ze dan in deze stap toe.");
        }

        if (o.Engine == RemovalEngine.GetHelp && o.Releases.Contains(ReleaseKeys.Msi2003))
        {
            yield return Error("removal.gethelp.2003", step, "Get Help kan Office 2003 niet verwijderen",
                "Microsoft ondersteunt met Get Help alleen Office 2007 en nieuwer. Laat de engine op Automatisch staan of " +
                "haal Office 2003 uit de selectie.",
                new QuickFix("Engine op Automatisch zetten", x => x.Removal.Engine = RemovalEngine.Auto));
        }

        if (o.Engine == RemovalEngine.OffScrub && o.Releases.Contains(ReleaseKeys.C2R2010))
        {
            yield return Warning("removal.offscrub.c2r2010", step, "OffScrub kan Office 2010 Click-to-Run niet verwijderen",
                "Voor die zeldzame versie bestaat geen OffScrub-script. Staat hij op een machine, dan doet de client daar niets en " +
                "meldt dat in het dashboard.",
                new QuickFix("Engine op Automatisch zetten", x => x.Removal.Engine = RemovalEngine.Auto));
        }

        if (o.Engine == RemovalEngine.OffScrub)
        {
            yield return Warning("removal.offscrub.vbscript", step, "OffScrub heeft VBScript nodig",
                "Vanaf de Windows 11-update van 2027 staat VBScript standaard uit. Met alleen OffScrub blijven die " +
                "machines staan. De client controleert dit voordat er iets verwijderd wordt.",
                new QuickFix("Engine op Automatisch zetten", x => x.Removal.Engine = RemovalEngine.Auto));
        }

        if (o.Engine == RemovalEngine.GetHelp)
        {
            yield return Warning("removal.gethelp.partial", step, "Get Help verwijdert alles of niets",
                "De versie die Microsoft in december 2026 levert, kan anders dan de documentatie zegt geen Office-versie kiezen. Hij " +
                "verwijdert alle Office-producten, werkt op de achtergrond en heeft internet nodig. Moet er op een machine iets blijven, " +
                "zoals de Access Database Engine, dan doet de client daar niets en meldt dat in het dashboard. Test dit eerst in het lab.",
                new QuickFix("Engine op Automatisch zetten", x => x.Removal.Engine = RemovalEngine.Auto));
        }

        if (o.CleanReinstall)
        {
            yield return Warning("removal.cleanreinstall", step, "Ook goede Microsoft 365-installaties worden verwijderd",
                "Schone herinstallatie staat aan. Machines die al goed staan, krijgen dan toch een volledige herinstallatie " +
                "met onderbreking voor de gebruiker.",
                new QuickFix("Goede installaties met rust laten", x => x.Removal.CleanReinstall = false));
        }

        if (o.Families.Contains(FamilyKeys.AccessDatabaseEngine) || o.Families.Contains(FamilyKeys.AccessRuntime))
        {
            yield return Warning("removal.access", step, "Andere software kan stoppen met werken",
                "Access Runtime en Access Database Engine worden vaak meegeleverd met boekhoud-, planning- en " +
                "importsoftware. Verwijder ze alleen als u zeker weet dat niets ze nodig heeft.",
                new QuickFix("Beide behouden", x =>
                {
                    x.Removal.Families.Set(FamilyKeys.AccessDatabaseEngine, false);
                    x.Removal.Families.Set(FamilyKeys.AccessRuntime, false);
                }));
        }
    }

    /// <summary>Same version with a different technology, and overlapping Click-to-Run versions, are not supported.</summary>
    private static IEnumerable<ValidationIssue> Combinations(MigrationProfile p)
    {
        const WizardStep step = WizardStep.Removal;
        if (!ChangesMachines(p) || !p.Install.Enabled || !p.Removal.Enabled || p.Removal.Releases.Count == 0)
        {
            yield break;
        }

        var releases = p.Removal.Releases;
        var families = p.Removal.Families;

        if (!releases.Contains(ReleaseKeys.Msi2016))
        {
            yield return Error("combo.msi2016", step, "Office 2016 (MSI) kan niet blijven staan",
                "Microsoft 365 Apps en Office 2016 zijn allebei versie 16.0. Dezelfde versie met twee installatietechnieken " +
                "op één computer wordt niet ondersteund.",
                new QuickFix("Office 2016 (MSI) selecteren", x => x.Removal.Releases.Set(ReleaseKeys.Msi2016, true)));
        }
        else
        {
            foreach (var (family, name, product) in ConflictingFamilies)
            {
                if (families.Contains(family))
                {
                    continue;
                }

                yield return Error($"combo.msi2016.{family}", step, $"{product} (MSI) kan niet naast Microsoft 365 blijven staan",
                    $"{product} en Microsoft 365 Apps zijn allebei versie 16.0, maar gebruiken een andere installatietechniek. " +
                    "Die combinatie wordt niet ondersteund en de installatie mislukt." +
                    (family is FamilyKeys.Visio or FamilyKeys.Project
                        ? $" Verwijder {name} en kies in stap 3 \"Alleen waar het al stond\" om de nieuwe versie terug te zetten."
                        : ""),
                    new QuickFix($"{name} selecteren", x => x.Removal.Families.Set(family, true)));
            }
        }

        var target = Catalog.FindSuite(p.Install.ProductId)?.ReleaseKey;
        var keptClickToRun = Catalog.Releases
            .Where(r => r.Technology == OfficeTechnology.C2R && r.Key != target && !releases.Contains(r.Key))
            .ToList();
        if (keptClickToRun.Count > 0)
        {
            var keys = keptClickToRun.Select(r => r.Key).ToList();
            yield return Error("combo.c2r", step, "Een ander Click-to-Run-pakket kan niet blijven staan",
                $"Niet geselecteerd: {string.Join(", ", keptClickToRun.Select(r => r.Name))}. Twee Click-to-Run-pakketten met " +
                "dezelfde programma's op één computer worden niet ondersteund.",
                new QuickFix("Alle Click-to-Run-versies selecteren", x => keys.ForEach(k => x.Removal.Releases.Set(k, true))));
        }
        else if (!families.Contains(FamilyKeys.Suite))
        {
            yield return Error("combo.suite", step, "Het oude Office-pakket moet weg om het nieuwe te kunnen installeren",
                "Zonder \"Office-pakket\" blijven Word, Excel en Outlook van de oude versie staan naast Microsoft 365.",
                new QuickFix("Office-pakket selecteren", x => x.Removal.Families.Set(FamilyKeys.Suite, true)));
        }

        if (!releases.Contains(ReleaseKeys.Appx))
        {
            yield return Warning("combo.appx", step, "Office uit de Microsoft Store blijft staan",
                "De Store-versie en Microsoft 365 Apps door elkaar gebruiken geeft dubbele programma's en activeringsproblemen.",
                new QuickFix("Store-versie selecteren", x => x.Removal.Releases.Set(ReleaseKeys.Appx, true)));
        }

        var keptOldMsi = Catalog.Releases
            .Where(r => r.Technology == OfficeTechnology.Msi && r.Major < 16 && !releases.Contains(r.Key))
            .ToList();
        if (keptOldMsi.Count > 0)
        {
            yield return Warning("combo.oldmsi", step, "Een oude Office-versie blijft naast Microsoft 365 staan",
                $"Niet geselecteerd: {string.Join(", ", keptOldMsi.Select(r => r.Name))}. Dat mag, maar bestandskoppelingen " +
                "en Outlook-profielen kunnen in de war raken en die versies krijgen geen beveiligingsupdates meer.");
        }

        var keptWithBitness = Catalog.Families.Where(f => f.Key != FamilyKeys.Suite && !families.Contains(f.Key)).ToList();
        if (keptWithBitness.Count > 0)
        {
            yield return Warning("combo.bitness", step, "Behouden producten moeten dezelfde bitversie hebben",
                $"U behoudt: {string.Join(", ", keptWithBitness.Select(f => f.Name))}. Staat zo'n product er in een andere " +
                $"bitversie dan {p.Install.Architecture}-bit, dan slaat de client die machine over vóórdat er iets verwijderd " +
                "wordt en meldt dat in het dashboard." +
                (keptWithBitness.Any(f => f.Key == FamilyKeys.AccessRuntime)
                    ? " Access Runtime 2016 (MSI) kan nooit naast Microsoft 365 staan; ook die machines worden overgeslagen."
                    : ""));
        }
    }

    private static readonly (string Family, string Name, string Product)[] ConflictingFamilies =
    [
        (FamilyKeys.Visio, "Visio", "Visio 2016"),
        (FamilyKeys.Project, "Project", "Project 2016"),
        (FamilyKeys.Lync, "Skype for Business", "Skype for Business 2016"),
        (FamilyKeys.LanguagePack, "Taalpakketten", "Een taalpakket voor Office 2016"),
    ];

    private static IEnumerable<ValidationIssue> Install(MigrationProfile p)
    {
        const WizardStep step = WizardStep.Install;
        var o = p.Install;
        if (!ChangesMachines(p) || !o.Enabled)
        {
            yield break;
        }

        var suite = Catalog.FindSuite(o.ProductId);
        if (suite is null)
        {
            yield return Error("install.product", step, "Kies een Microsoft 365-product",
                $"\"{o.ProductId}\" is geen product dat deze app kan uitrollen.",
                new QuickFix("Microsoft 365 Apps for enterprise kiezen", x => x.Install.ProductId = "O365ProPlusRetail"));
        }

        if (o.Architecture is not (32 or 64))
        {
            yield return Error("install.architecture", step, "Kies 32-bit of 64-bit", "Andere waarden bestaan niet.",
                new QuickFix("64-bit kiezen", x => x.Install.Architecture = 64));
        }
        else if (o.Architecture == 32)
        {
            yield return Info("install.32bit", step, "32-bit Office is alleen nodig voor oude invoegtoepassingen",
                "64-bit is de standaard. De inventarisatie laat zien op welke machines 32-bits invoegtoepassingen staan.");
        }
        else
        {
            yield return Info("install.addins", step, "Oude 32-bits invoegtoepassingen werken niet in 64-bit Office",
                "Draai eerst een inventarisatie. Die laat per machine zien welke 32-bits invoegtoepassingen er staan.");
        }

        if (Catalog.FindChannel(o.Channel) is not { Offered: true } channel)
        {
            var name = Catalog.FindChannel(o.Channel)?.Name ?? o.Channel;
            yield return Error("install.channel", step, $"Updatekanaal \"{name}\" wordt niet meer aangeboden",
                "Semi-Annual Enterprise Channel is in juli 2026 samengevoegd met Monthly Enterprise Channel.",
                new QuickFix("Monthly Enterprise Channel kiezen", x => x.Install.Channel = "MonthlyEnterprise"));
        }
        else if (channel.Key == "CurrentPreview")
        {
            yield return Warning("install.channel.preview", step, "Dit is een voorproefkanaal",
                "Current Channel (Preview) is bedoeld voor een kleine testgroep, niet voor alle werkplekken.");
        }

        if (!string.IsNullOrWhiteSpace(o.Version))
        {
            if (!VersionPattern().IsMatch(o.Version.Trim()))
            {
                yield return Error("install.version", step, "De vaste versie heeft niet de juiste vorm",
                    "Gebruik het volledige buildnummer, bijvoorbeeld 16.0.19426.20218, of laat het veld leeg voor de nieuwste versie.",
                    new QuickFix("Nieuwste versie gebruiken", x => x.Install.Version = null));
            }
            else
            {
                yield return Info("install.version.pinned", step, "Een vaste versie geldt alleen voor de installatie",
                    "Na de installatie werkt Office zichzelf gewoon bij via het gekozen updatekanaal, tenzij updates uit staan.");
            }
        }

        foreach (var issue in Languages(p))
        {
            yield return issue;
        }

        var core = Catalog.Apps.Where(a => a.Core).ToList();
        if (core.All(a => o.ExcludedApps.Contains(a.Id)))
        {
            yield return Error("install.apps", step, "Alle hoofdprogramma's zijn uitgesloten",
                "Word, Excel, PowerPoint en Outlook staan allemaal uit. Laat er minstens één aan.",
                new QuickFix("Hoofdprogramma's weer aanzetten", x => core.ForEach(a => x.Install.ExcludedApps.Set(a.Id, false))));
        }

        if (!string.IsNullOrWhiteSpace(o.TenantAssociationKey) && !TenantKeyPattern().IsMatch(o.TenantAssociationKey.Trim()))
        {
            yield return Error("install.tak", step, "De Tenant Association Key bevat ongeldige tekens",
                "Kopieer de sleutel opnieuw uit config.office.com, zonder spaties of regeleinden.");
        }

        if (o.SharedComputerLicensing && suite?.ReleaseKey == ReleaseKeys.M365Business)
        {
            yield return Warning("install.sca.business", step, "Gedeelde activering werkt niet met elk Business-abonnement",
                "Alleen Microsoft 365 Business Premium geeft recht op gedeelde activering met Apps for business. Controleer de licentie.");
        }

        if (!o.UpdatesEnabled)
        {
            yield return Warning("install.updates", step, "Office krijgt geen beveiligingsupdates",
                "Updates staan uit. Kies dit alleen als updates op een andere manier geregeld zijn.",
                new QuickFix("Updates aanzetten", x => x.Install.UpdatesEnabled = true));
        }

        if (o.Source == OfficeSource.Share)
        {
            yield return Info("install.source.share", step, "Zonder internet als terugval is de share een vereiste",
                "Machines die de share niet kunnen bereiken, wachten met alles en verwijderen niets.",
                new QuickFix("CDN als terugval toevoegen", x => x.Install.Source = OfficeSource.ShareThenCdn));
        }

        yield return Warning("install.os", step, "Oudere Windows-versies krijgen geen nieuwe functies meer",
            "Op Windows 10 en Windows Server 2016, 2019 en 2022 krijgt Microsoft 365 Apps alleen nog beveiligingsupdates, " +
            "tot 10 oktober 2028. Windows 11 en Windows Server 2025 worden volledig ondersteund.");
        yield return Warning("install.publisher", step, "Publisher verdwijnt",
            "Publisher werkt sinds oktober 2026 niet meer binnen Microsoft 365. Gebruikers kunnen .pub-bestanden daarna niet " +
            "meer openen. De inventarisatie laat zien op welke machines Publisher staat; laat die bestanden vooraf omzetten naar PDF of Word.");
    }

    private static IEnumerable<ValidationIssue> Languages(MigrationProfile p)
    {
        const WizardStep step = WizardStep.Install;
        var o = p.Install;
        if (o.Languages.Count == 0)
        {
            yield return Error("install.language", step, "Kies minstens één taal",
                o.LanguageMode == LanguageMode.Fixed
                    ? "De eerste taal is de weergavetaal van Office."
                    : "Deze taal wordt gebruikt als de taal van een machine niet beschikbaar is.",
                new QuickFix("Nederlands kiezen", x => x.Install.Languages.Set("nl-nl", true)));
            yield break;
        }

        var unknown = o.Languages.Concat(o.SourceLanguages).Where(l => Catalog.FindLanguage(l) is null).Distinct().ToList();
        if (unknown.Count > 0)
        {
            yield return Error("install.language.unknown", step, "Office kent deze taal niet",
                $"Onbekend: {string.Join(", ", unknown)}.",
                new QuickFix("Onbekende talen verwijderen", x => unknown.ForEach(l =>
                {
                    x.Install.Languages.Set(l, false);
                    x.Install.SourceLanguages.Set(l, false);
                })));
        }

        var suiteOnly = o.Languages.Select(Catalog.FindLanguage).OfType<OfficeLanguage>().Where(l => l.SuiteOnly).ToList();
        if (suiteOnly.Count > 0 && (o.Visio != OptionalProductMode.Never || o.ProjectApp != OptionalProductMode.Never))
        {
            yield return Info("install.language.visio", step, "Visio en Project bestaan niet in elke taal",
                string.Join(" ", suiteOnly.Select(l =>
                    $"{l.Name} wordt voor Visio en Project vervangen door {Catalog.FindLanguage(OdtConfigGenerator.VisioProjectLanguage(l.Id))!.Name}.")));
        }

        if (o.LanguageMode != LanguageMode.Fixed && o.Source == OfficeSource.Share)
        {
            yield return Warning("install.language.source", step, "Niet elke taal staat op de share",
                "Welke talen nodig zijn, blijkt pas op de machines. Een taal die niet op de share staat, wordt overgeslagen. " +
                "Voeg verwachte talen toe onder \"Extra talen op de share\" of laat het CDN als terugval toe.",
                new QuickFix("CDN als terugval toevoegen", x => x.Install.Source = OfficeSource.ShareThenCdn));
        }
    }

    private static IEnumerable<ValidationIssue> User(MigrationProfile p, DateTime now)
    {
        const WizardStep step = WizardStep.User;
        var o = p.User;
        if (!ChangesMachines(p))
        {
            yield break;
        }

        if (string.IsNullOrWhiteSpace(o.MessageTitle) || string.IsNullOrWhiteSpace(o.MessageText))
        {
            yield return Error("user.message", step, "Vul de melding voor de gebruiker in",
                "Ook zonder uitstelmogelijkheid ziet een aangemelde gebruiker deze tekst voordat programma's sluiten.",
                new QuickFix("Standaardtekst gebruiken", x =>
                {
                    var defaults = new UserOptions();
                    x.User.MessageTitle = defaults.MessageTitle;
                    x.User.MessageText = defaults.MessageText;
                }));
        }
        else if (o.MessageTitle.Length > 80 || o.MessageText.Length > 800)
        {
            yield return Error("user.message.length", step, "De melding is te lang",
                "Gebruik maximaal 80 tekens voor de titel en 800 voor de tekst, anders past de melding niet op kleine schermen.");
        }

        if (o.MaxDeferrals is < 0 or > 50)
        {
            yield return Error("user.deferrals", step, "Kies 0 tot 50 keer uitstellen", "Een hoger aantal maakt de uitrol onvoorspelbaar.",
                new QuickFix("Op 3 zetten", x => x.User.MaxDeferrals = 3));
        }

        if (o.DeferralHours is < 1 or > 72)
        {
            yield return Error("user.deferralhours", step, "Kies 1 tot 72 uur tussen twee meldingen", "Korter stoort, langer schuift de migratie voor zich uit.",
                new QuickFix("Op 4 uur zetten", x => x.User.DeferralHours = 4));
        }

        if (o.Deadline is { } deadline && deadline <= now)
        {
            yield return Error("user.deadline.past", step, "De uiterste datum ligt in het verleden",
                "Alle machines zouden direct zonder uitstel beginnen.",
                new QuickFix("Over twee weken zetten", x => x.User.Deadline = SuggestDeadline(now)));
        }
        else if (o.Deadline is null)
        {
            yield return o.Behaviour == UserBehaviour.Notify
                ? Error("user.deadline.missing", step, "Kies een uiterste datum",
                    "Zonder uiterste datum weet een gebruiker niet waar hij aan toe is.",
                    new QuickFix("Over twee weken zetten", x => x.User.Deadline = SuggestDeadline(now)))
                : Warning("user.deadline.none", step, "Zonder uiterste datum kan een machine blijven wachten",
                    o.Behaviour == UserBehaviour.NoUser
                        ? "Laptops waarop altijd iemand is aangemeld, komen nooit aan de beurt."
                        : "Machines die in het tijdvenster altijd uit staan, komen nooit aan de beurt.",
                    new QuickFix("Over twee weken zetten", x => x.User.Deadline = SuggestDeadline(now)));
        }

        if (o.Behaviour == UserBehaviour.TimeWindow)
        {
            var length = WindowLength(o);
            if (length == TimeSpan.Zero || o.WindowDays == WeekDays.None)
            {
                yield return Error("user.window", step, "Het tijdvenster is leeg",
                    "Kies een begin- en eindtijd die van elkaar verschillen en minstens één dag.");
            }
            else if (length < TimeSpan.FromHours(2))
            {
                yield return Warning("user.window.short", step, "Het tijdvenster is kort",
                    "Reken op een uur per machine. Een machine die eenmaal begonnen is met verwijderen, maakt het altijd af, ook na het venster.");
            }
        }

        if (o.CloseAppsCountdownMinutes is < 1 or > 240)
        {
            yield return Error("user.close", step, "Kies 1 tot 240 minuten om werk op te slaan",
                "Zonder die tijd verliest een gebruiker niet-opgeslagen werk.",
                new QuickFix("Op 15 minuten zetten", x => x.User.CloseAppsCountdownMinutes = 15));
        }
        else if (o.CloseAppsCountdownMinutes < 5)
        {
            yield return Warning("user.close.short", step, "Gebruikers krijgen weinig tijd om op te slaan",
                "Na de uiterste datum worden programma's gesloten zodra de aftelklok op nul staat.");
        }

        if (o.Restart != RestartMode.Never && o.RestartCountdownMinutes is < 1 or > 240)
        {
            yield return Error("user.restart.countdown", step, "Kies 1 tot 240 minuten aftellen voor een herstart",
                "Een herstart zonder waarschuwing kost de gebruiker zijn werk.",
                new QuickFix("Op 10 minuten zetten", x => x.User.RestartCountdownMinutes = 10));
        }

        if (o.Restart == RestartMode.Never && p.Removal is { Enabled: true, Engine: RemovalEngine.GetHelp })
        {
            yield return Error("user.restart.gethelp", step, "Get Help heeft een herstart nodig",
                "Get Help ruimt op de achtergrond op. Zonder herstart kan het de nieuwe Office weer weghalen.",
                new QuickFix("Alleen herstarten als het nodig is", x => x.User.Restart = RestartMode.IfNeeded));
        }
        else if (o.Restart == RestartMode.Never && p.Removal.Enabled)
        {
            yield return Warning("user.restart.never", step, "Een herstart kan nodig zijn om verder te gaan",
                "Na het verwijderen is soms een herstart nodig. Staat die uit, dan heeft de gebruiker geen Office tot hij zelf herstart.",
                new QuickFix("Alleen herstarten als het nodig is", x => x.User.Restart = RestartMode.IfNeeded));
        }

        if (o.RandomDelayMinutes is < 0 or > 720)
        {
            yield return Error("user.delay", step, "Kies een startvertraging van 0 tot 720 minuten", "",
                new QuickFix("Op 60 minuten zetten", x => x.User.RandomDelayMinutes = 60));
        }
        else if (o.RandomDelayMinutes < 15 && p.Project.Mode == MigrationMode.Production)
        {
            yield return Warning("user.delay.short", step, "Alle machines beginnen bijna tegelijk",
                "Iedere machine haalt ongeveer 3 GB op. Een ruimere spreiding ontlast de share en de internetverbinding.",
                new QuickFix("Op 60 minuten zetten", x => x.User.RandomDelayMinutes = 60));
        }
    }

    public static DateTime SuggestDeadline(DateTime now)
    {
        var day = now.Date.AddDays(14);
        while (day.DayOfWeek is DayOfWeek.Saturday or DayOfWeek.Sunday or DayOfWeek.Friday)
        {
            day = day.AddDays(1);
        }

        return day.AddHours(17);
    }

    public static TimeSpan WindowLength(UserOptions o)
    {
        var length = o.WindowEnd - o.WindowStart;
        return length < TimeSpan.Zero ? length + TimeSpan.FromDays(1) : length;
    }

    private static IEnumerable<ValidationIssue> Deployment(MigrationProfile p)
    {
        const WizardStep step = WizardStep.Deployment;
        var o = p.Deployment;

        if (string.IsNullOrWhiteSpace(o.GpoName) || o.GpoName.Length > 200 || o.GpoName.Any(char.IsControl))
        {
            yield return Error("gpo.name", step, "Vul een naam in voor de GPO", "Maximaal 200 tekens.",
                new QuickFix("Naam voorstellen", x => x.Deployment.GpoName = new DeploymentOptions().GpoName));
        }
        else if (o.GpoName.Trim().Equals("Default Domain Policy", StringComparison.OrdinalIgnoreCase) ||
                 o.GpoName.Trim().Equals("Default Domain Controllers Policy", StringComparison.OrdinalIgnoreCase))
        {
            yield return Error("gpo.name.default", step, "Gebruik geen standaard-GPO van Windows",
                "Importeren overschrijft alle instellingen van de GPO met die naam. Kies een eigen naam.",
                new QuickFix("Naam voorstellen", x => x.Deployment.GpoName = new DeploymentOptions().GpoName));
        }

        if (p.Project.Mode == MigrationMode.Pilot && string.IsNullOrWhiteSpace(o.PilotGroup))
        {
            yield return Error("gpo.pilot", step, "Vul de pilotgroep in",
                "In de modus Pilot geldt de GPO alleen voor leden van deze groep. Zet er computeraccounts in, geen gebruikers.");
        }

        foreach (var (code, name) in new[] { ("gpo.pilot.invalid", o.PilotGroup), ("gpo.filter.invalid", o.SecurityFilterGroup), ("gpo.admin.invalid", o.AdminGroup) })
        {
            if (!string.IsNullOrWhiteSpace(name) && name.IndexOfAny(['"', '/', '[', ']', ':', ';', '|', '=', ',', '+', '*', '?', '<', '>']) >= 0)
            {
                yield return Error(code, step, $"\"{name}\" is geen geldige groepsnaam",
                    "Gebruik de naam van de groep zoals die in Active Directory staat, zonder DN.");
            }
        }

        if (string.IsNullOrWhiteSpace(o.AdminGroup))
        {
            yield return Error("gpo.admin", step, "Vul de beheergroep van de share in",
                "Alleen deze groep mag het pakket wijzigen. Wie op de share kan schrijven, bepaalt wat er als SYSTEM op alle machines draait.",
                new QuickFix("Domain Admins gebruiken", x => x.Deployment.AdminGroup = "Domain Admins"));
        }

        foreach (var issue in TargetOu(p))
        {
            yield return issue;
        }

        if (o.AllowDomainControllers)
        {
            yield return Warning("gpo.dc", step, "Domeincontrollers doen mee",
                "Op een domeincontroller hoort geen Office te staan. Laat dit uit, tenzij u er bewust Office van wilt verwijderen.",
                new QuickFix("Domeincontrollers overslaan", x => x.Deployment.AllowDomainControllers = false));
        }

        if (o.AllowServers)
        {
            yield return Warning("gpo.servers", step, "Servers doen mee",
                "Een server kan tijdens werktijd herstarten. Gebruik een aparte GPO met een tijdvenster voor servers.",
                new QuickFix("Servers overslaan", x => x.Deployment.AllowServers = false));
        }

        if (o.AllowMultiSessionHosts)
        {
            yield return Warning("gpo.multisession", step, "RDS- en AVD-hosts doen mee",
                "Alle aangemelde gebruikers worden tegelijk onderbroken. Beter: werk de golden image bij en rol die uit.",
                new QuickFix("Deze hosts overslaan", x => x.Deployment.AllowMultiSessionHosts = false));
            if (p.Install is { Enabled: true, SharedComputerLicensing: false } && ChangesMachines(p))
            {
                yield return Error("gpo.multisession.sca", step, "Gedeelde activering is nodig op RDS- en AVD-hosts",
                    "Zonder gedeelde activering verbruikt elke gebruiker op elke host een van zijn vijf activeringen.",
                    new QuickFix("Gedeelde activering aanzetten", x => x.Install.SharedComputerLicensing = true));
            }
        }

        if (o.MaxAttempts is < 1 or > 20)
        {
            yield return Error("gpo.attempts", step, "Kies 1 tot 20 pogingen", "",
                new QuickFix("Op 5 zetten", x => x.Deployment.MaxAttempts = 5));
        }

        if (p.Project.Mode == MigrationMode.Production)
        {
            yield return Info("gpo.pilotfirst", step, "Heeft u al een pilot gedraaid?",
                "Begin met Inventariseren, daarna een pilot van 5 tot 10 machines, en pas daarna Productie. Hetzelfde profiel " +
                "is daarvoor te hergebruiken: verander alleen de modus.");
        }
    }

    private static IEnumerable<ValidationIssue> TargetOu(MigrationProfile p)
    {
        const WizardStep step = WizardStep.Deployment;
        var o = p.Deployment;
        if (string.IsNullOrWhiteSpace(o.TargetOu))
        {
            yield return Info("gpo.ou.none", step, "De GPO wordt niet gekoppeld",
                "U koppelt hem zelf in Groepsbeleidsbeheer, of later met het script en de parameter -LinkTo.");
            yield break;
        }

        var dn = DistinguishedName.TryParse(o.TargetOu);
        if (dn is null)
        {
            yield return Error("gpo.ou.invalid", step, "De doel-OU heeft niet de juiste vorm",
                "Gebruik de DN, bijvoorbeeld OU=Werkplekken,DC=ad,DC=klant,DC=nl.");
        }
        else if (dn.IsDomainRoot)
        {
            yield return Error("gpo.ou.root", step, "Koppel de GPO nooit aan het hele domein",
                "Dan geldt hij ook voor servers en domeincontrollers. Kies de OU waar de werkplekken in staan.",
                new QuickFix("Doel-OU leegmaken", x => x.Deployment.TargetOu = null));
        }
        else if (!dn.IsOrganizationalUnit)
        {
            yield return Error("gpo.ou.container", step, "Aan deze map kan geen GPO gekoppeld worden",
                "Dat kan alleen aan een OU. De standaardmap CN=Computers is geen OU; verplaats de werkplekken naar een OU.");
        }
        else if (PathRules.IsFqdn(p.Project.DomainFqdn) &&
                 !dn.DomainFqdn.Equals(p.Project.DomainFqdn.Trim(), StringComparison.OrdinalIgnoreCase))
        {
            yield return Error("gpo.ou.domain", step, "De doel-OU ligt in een ander domein",
                $"De OU hoort bij {dn.DomainFqdn}, maar het project is voor {p.Project.DomainFqdn.Trim()}.");
        }
        else if (dn.Parts[0].Value.Equals("Domain Controllers", StringComparison.OrdinalIgnoreCase))
        {
            yield return Error("gpo.ou.dc", step, "Koppel de GPO niet aan de OU met domeincontrollers",
                "Kies de OU waar de werkplekken in staan.",
                new QuickFix("Doel-OU leegmaken", x => x.Deployment.TargetOu = null));
        }
    }

    private static void ResetSelection(MigrationProfile p)
    {
        var defaults = new RemovalOptions();
        p.Removal.Releases.ReplaceWith(defaults.Releases);
        p.Removal.Families.ReplaceWith(defaults.Families);
    }

    private static ValidationIssue Error(string code, WizardStep step, string title, string detail, QuickFix? fix = null) =>
        new(code, IssueSeverity.Error, step, title, detail, fix);

    private static ValidationIssue Warning(string code, WizardStep step, string title, string detail, QuickFix? fix = null) =>
        new(code, IssueSeverity.Warning, step, title, detail, fix);

    private static ValidationIssue Info(string code, WizardStep step, string title, string detail, QuickFix? fix = null) =>
        new(code, IssueSeverity.Info, step, title, detail, fix);
}
