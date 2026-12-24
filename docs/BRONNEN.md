# Bronnen

Waar de switches, exitcodes, GUID's, product-ID's en registerpaden in deze tool vandaan komen. Peildatum: 24 december 2026.

| Teken | Betekenis |
|---|---|
| ✔ | Gelezen in de documentatie van Microsoft. |
| ◐ | Bekend uit praktijk of een tweedehands bron, niet in officiële documentatie teruggevonden. Staat in [LABTEST.md](LABTEST.md) om te bevestigen. |

De tool leunt nergens blind op een ◐-gegeven: de laatste kolom zegt wat er gebeurt als het niet klopt.

## Hoofdstuk 2 van de opdracht, opnieuw gecontroleerd

| Feit | Oordeel | Bron |
|---|---|---|
| VBScript wordt standaard uitgeschakeld vanaf de Windows 11-featureupdate van 2027 | ✔ klopt | [VBScript deprecation: timelines and next steps](https://techcommunity.microsoft.com/blog/windows-itpro-blog/vbscript-deprecation-timelines-and-next-steps/4148301) |
| `GetHelpCmd.exe -S OfficeScrubScenario -AcceptEula -OfficeVersion <versie>` met `All`, `M365`, `2024`, `2021`, `2019`, `2016`, `2013`, `2010`, `2007` | ✔ klopt | [Get Help: Office uninstall](https://learn.microsoft.com/en-us/troubleshoot/microsoft-365/admin/miscellaneous/get-help-office-uninstall) |
| Elke build van GetHelpCmd stopt na 90 dagen | ✔ klopt. Letterlijk: "stops working 90 days after the **Created** date that's listed for the GetHelpCmd.exe file" | [Get Help command line overview](https://learn.microsoft.com/en-us/troubleshoot/microsoft-365/admin/miscellaneous/get-help-command-line-overview) |
| Code 06 bij draaiende Office-programma's, 66 en 68 als er niets te vinden is | ✔ klopt. De codes zijn beschreven als tekst in het venster; de client leest daarom tekst én exitcode | zelfde pagina als hierboven |
| `RemoveMSI` verwijdert alleen MSI 2007 t/m 2016 | ✔ klopt, inclusief Visio, Project, SharePoint Designer, InfoPath, Lync 2013+, Access Runtime en Access Database Engine tenzij `IgnoreProduct` ze noemt | [Remove existing MSI versions](https://learn.microsoft.com/en-us/microsoft-365-apps/deploy/upgrade-from-msi-version) |
| `MSICondition` en `MatchPreviousMSI` kijken naar wat er nog staat | ✔ klopt | [ODT configuration options](https://learn.microsoft.com/en-us/microsoft-365-apps/deploy/office-deployment-tool-configuration-options) |
| Click-to-Run en MSI van dezelfde versie gaan niet samen; één bitversie | ✔ klopt | [Supported scenarios for different versions](https://learn.microsoft.com/en-us/microsoft-365-apps/deploy/install-different-office-visio-and-project-versions-on-the-same-computer) |
| Semi-Annual samengevoegd met Monthly Enterprise | ✔ klopt, vanaf versie 2606 (juli 2026) | [Unified update channels](https://learn.microsoft.com/en-us/microsoft-365-apps/updates/unified-update-channels) |
| Publisher vervalt na oktober 2026 | ✔ klopt | [Publisher will no longer be supported after October 2026](https://support.microsoft.com/en-us/publisher/microsoft-publisher-will-no-longer-be-supported-after-october-2026) |
| Windows 10 en Server 2016/2019/2022: alleen beveiligingsupdates tot 10 oktober 2028 | ✔ klopt. Windows Server 2025 loopt tot oktober 2029 | [Windows 10](https://learn.microsoft.com/en-us/microsoft-365-apps/end-of-support/windows-10-support) en [Windows Server](https://learn.microsoft.com/en-us/microsoft-365-apps/end-of-support/windows-server-support) |
| .NET 8 uit support, .NET 10 is LTS | ✔ klopt, .NET 10 tot 14 november 2028 | [.NET support policy](https://dotnet.microsoft.com/en-us/platform/support/policy/dotnet-core) |
| WiX v6 en hoger onder de Open Source Maintenance Fee | ✔ klopt. Let op: beveiligingsupdates voor WiX v5 stopten op 5 februari 2026 | [WiX en de maintenance fee](https://docs.firegiant.com/wix/osmf/) |

**Twee afwijkingen van de opdracht**

1. **Groove is niet het huidige OneDrive.** In de ODT-optiepagina staat "For OneDrive, use Groove", maar [Exclude or uninstall the previous sync client](https://learn.microsoft.com/en-us/sharepoint/exclude-or-uninstall-previous-sync-client) laat zien dat `Groove` de *oude* synchronisatie-app van OneDrive voor Bedrijven is (support gestopt op 11 januari 2021). Het huidige OneDrive heet `OneDrive` in `ExcludeApp`. De app toont ze allebei, met "Oude OneDrive-synchronisatie (Groove)" standaard uitgesloten.
2. **De repository met de OffScrub-scripts is weg.** `OfficeDev/Office-IT-Pro-Deployment-Scripts` geeft 404. Zie [KEUZES.md](KEUZES.md#offscrub).

## Get Help

| Gegeven | Bron | Als het anders blijkt |
|---|---|---|
| Codes 00 gelukt, 06 Office draait, 08 meerdere versies, 09 mislukt, 10 geen beheerder, 66 versie niet gevonden, 67 ongeldige versie, 68 geen Office | ✔ pagina hierboven | Onbekende code telt als mislukt; daarna wordt opnieuw geïnventariseerd |
| Download via `https://aka.ms/SaRA_EnterpriseVersionFiles` | ✔ overzichtspagina | De app meldt dat downloaden niet lukt en biedt aan een map te kiezen |
| Welke datum telt | ✔ aanmaakdatum van het bestand. Omdat kopiëren die verandert, neemt de app de vroegste van linkdatum, handtekening, aanmaak- en wijzigingsdatum en zet de client die terug na het kopiëren | De vervaldatum is hooguit te vroeg, nooit te laat |
| Werkt als SYSTEM zonder aangemelde gebruiker | ◐ niet beschreven | Mislukt de engine, dan probeert de client de volgende; lukt niets, dan blijft Office staan of gaat de installatie door (zie BEHEER) |

## Office Deployment Tool en Click-to-Run

| Gegeven | Bron | Als het anders blijkt |
|---|---|---|
| Elementen en attributen van de configuratie, toegestane `ExcludeApp`-waarden, `Remove`, `RemoveMSI`, `TenantAssociationKey` (ODT 16.0.19929.20062 of nieuwer) | ✔ [ODT configuration options](https://learn.microsoft.com/en-us/microsoft-365-apps/deploy/office-deployment-tool-configuration-options) | |
| Wisselen van bitversie met `MigrateArch` | ✔ [Change from 32-bit to 64-bit](https://learn.microsoft.com/en-us/microsoft-365-apps/deploy/change-bitness) | |
| Product-ID's `O365ProPlusRetail`, `O365BusinessRetail`, `VisioProRetail`, `ProjectProRetail` | ✔ [Product IDs supported by the ODT](https://learn.microsoft.com/en-us/troubleshoot/microsoft-365-apps/office-suite-issues/product-ids-supported-office-deployment-click-to-run) | |
| Volgorde van update-instellingen (Cloud Update, beleid, ODT) | ✔ [Policy precedence](https://learn.microsoft.com/en-us/microsoft-365-apps/updates/change-update-channels#policy-precedence) | Afwijkend kanaal na de installatie is een waarschuwing, geen fout |
| GUID per updatekanaal | ✔ [Manage updates with Configuration Manager](https://learn.microsoft.com/en-us/intune/configmgr/sum/deploy-use/manage-office-365-proplus-updates) | |
| Inventaris onder `HKLM\SOFTWARE\Microsoft\Office\ClickToRun` (`Configuration`, `Inventory\Office\16.0`) | ✔ zelfde pagina en [Change update channels](https://learn.microsoft.com/en-us/microsoft-365-apps/updates/change-update-channels) | |
| Eén regel per taal in "Programma's en onderdelen", zoals `O365ProPlusRetail - nl-nl` | ◐ | Zijn er geen talen te bepalen, dan is dat een waarschuwing en geen reden om opnieuw te installeren |
| `setup.exe` rechtstreeks van `officecdn.microsoft.com/pr/wsus/setup.exe`, anders via de [downloadpagina](https://www.microsoft.com/en-us/download/details.aspx?id=49117) | ◐ de directe link, ✔ de downloadpagina | Zonder geldige handtekening van Microsoft gebruikt de app het bestand niet |
| Bestandsindeling van de Office-bron (`v64.cab`, `stream.x64.x-none.dat`) | ✔ gedeeltelijk, zie [Overview of the ODT](https://learn.microsoft.com/en-us/microsoft-365-apps/deploy/overview-office-deployment-tool) | De client controleert op grootte en handtekening van de cab-bestanden en weigert anders te beginnen |

## Office herkennen dat met Windows Installer is geïnstalleerd

| Gegeven | Bron | Als het anders blijkt |
|---|---|---|
| Opbouw van productcodes 2007–2016 (`{BRMMmmmm-PPPP-LLLL-p000-D000000FF1CE}`) en de SKU-nummers | ✔ [Numbering scheme for product code GUIDs](https://learn.microsoft.com/en-us/office/troubleshoot/office-suite-issues/numbering-scheme-product-code-guids). De pagina beschrijft 2013; dat 2007, 2010 en 2016 hetzelfde werken is ◐ | Wat niet herkend wordt, wordt gemeld en nooit verwijderd |
| Office 2003 (`{9xxxLLLL-6000-11D3-8CFE-0150048383C9}`) | ◐ KB832672 is niet meer online | Onbekende producten worden gemeld en nooit verwijderd |
| Registratie per product als `Office16.PROPLUS`, taalpakketten als `Office16.OMUI.nl-nl` | ◐ | idem |
| Access Database Engine 2016 naast Microsoft 365 mag, bij gelijke bitversie | ✔ [Connect to an Access data source](https://learn.microsoft.com/en-us/sql/integration-services/import-export-data/connect-to-an-access-data-source-sql-server-import-and-export-wizard) | |

## OffScrub

| Gegeven | Bron | Als het anders blijkt |
|---|---|---|
| Exitcodes zijn een bitmask: 0 gelukt, 1 mislukt, 2 herstart nodig, 4 afgebroken, 8 en 16 melden de fase, 32 onvolledig tot na herstart, 64 en hoger mislukt | ◐ tweedehands, want de officiële bron is weg | Na elke verwijdering inventariseert de client opnieuw. Dat resultaat telt, niet de code |
| Switches `ALL`, `CLIENTALL`, `/QUIET`, `/NOCANCEL`, `/LOG` en de lijst met productnamen | ◐ | De client leest vóór gebruik het script zelf en gebruikt alleen switches die er letterlijk in staan. Ontbreekt een onmisbare switch, dan start hij het script niet |

## Groepsbeleid

| Gegeven | Bron | Als het anders blijkt |
|---|---|---|
| `ScheduledTasks` `{CC63F200-7309-4ba0-B154-A71CD118DBCC}`, `ImmediateTaskV2` `{9756B581-76EC-4169-9AFC-0CA8D43ADB5F}` en de attributen van `Properties` | ✔ [MS-GPPREF: Scheduled Tasks](https://learn.microsoft.com/en-us/openspecs/windows_protocols/ms-gppref/12512ed6-0632-4e90-a112-d3d2cd41df6c) | |
| Client-side extension `{AADCED64-746C-4633-A97C-D61349046527}`, tool-extensie `{CAB54552-DEEA-4691-817E-ED4A4D1AFC72}` | ✔ [MS-GPPREF: extensions](https://learn.microsoft.com/en-us/openspecs/windows_protocols/ms-gppref/a00e597a-cd21-4a97-9277-f53fae251acf) | |
| Bestandspad `Machine\Preferences\ScheduledTasks\ScheduledTasks.xml` | ✔ MS-GPPREF | |
| Trigger met `%LocalTimeXmlEx%`, `DeleteExpiredTaskAfter`, aanmeldtype `S4U` | ◐ zoals Groepsbeleidsbeheer het wegschrijft | `Deploy-YSOfficeGpo.ps1` leest de GPO na het importeren terug en stopt als de taak ontbreekt. Er is ook een handmatige route |
| Indeling van een GPO-back-up (`Backup.xml`, `bkupInfo.xml`, `manifest.xml`) | ◐ | idem. `tools/Export-GpoReference.ps1` maakt een echte back-up; de test vergelijkt daar dan mee |
| Parameters van `Import-GPO` | ✔ [Import-GPO](https://learn.microsoft.com/en-us/powershell/module/grouppolicy/import-gpo) | |
| Leesrecht voor computers bij beveiligingsfilters (MS16-072) | ✔ [MS16-072](https://learn.microsoft.com/en-us/security-updates/securitybulletins/2016/ms16-072) | |

## Windows

| Gegeven | Bron | Als het anders blijkt |
|---|---|---|
| Windows Enterprise multi-session meldt zich als server (ProductType 3) | ✔ [Multi-session FAQ](https://learn.microsoft.com/en-us/azure/virtual-desktop/windows-multisession-faq) | |
| EditionID `ServerRdsh` en `TerminalServerMode` om session hosts te herkennen | ◐ | Servers worden standaard overgeslagen, dus ook niet-herkende session hosts |
