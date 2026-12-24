# YS Office Migrator

Stelt een compleet migratiepakket samen: oude Office-versies verwijderen van domeinmachines en Microsoft 365 Apps installeren, uitgerold met een GPO en een share. U loopt zes stappen door, klikt op Genereren en krijgt een map met alles erin.

![Stap 2 van de wizard](afbeeldingen/wizard.png)

## Wat het doet

- **Verwijdert** Office 2003 t/m 2024, Microsoft 365 en Office uit de Store, met keuze per versie en per product. Visio, Project, Access Runtime en andere losse producten zijn apart te behouden.
- **Installeert** Microsoft 365 Apps met een configuratie die per machine wordt gemaakt, bijvoorbeeld met dezelfde talen en alleen Visio waar het al stond.
- **Verwijdert pas als de nieuwe versie klaarstaat.** De installatiebestanden zijn dan al lokaal gekopieerd en gecontroleerd. Een mislukte download laat nooit iemand zonder Office zitten.
- **Laat zien hoe het gaat.** Een dashboard met alle machines, en een rapport voor de klant.

## Beginnen

1. Download de MSI bij [Releases](../../../releases) of als artifact van de laatste build, en installeer hem. Stil kan ook: `msiexec /i YS-Office-Migrator-<versie>.msi /qn`.
2. Start YS Office Migrator en loop de stappen door. Rechts ziet u steeds uw keuzes, met waarschuwingen en fouten.
3. Klik op Genereren. U krijgt deze map:

   ```
   <Klant>_OfficeMigratie_<datum>/
     1_Share/       alles wat op de share komt
     2_GPO/         de GPO en het script om hem te importeren
     3_Setup/       het script dat de share maakt en de rechten zet
     LEESMIJ.html   draaiboek met de waarden van deze klant
   ```

4. Volg `LEESMIJ.html`. U hoeft geen bestand met de hand aan te passen.

> **Lees dit eerst.** De tool is uitgebreid getest met nagebootste machines, maar nog niet in een echt domein. Werk [LABTEST.md](LABTEST.md) af voordat u hem bij een klant gebruikt.

![Voortgang](afbeeldingen/voortgang.png)

## Nodig

| Waar | Wat |
|---|---|
| Werkplek van de engineer | Windows 10 1607 of nieuwer, 64-bit. .NET zit in de MSI |
| Machines bij de klant | Windows PowerShell 5.1, lid van het domein, 10 GB vrije schijfruimte |
| Beheer | Module GroupPolicy (GPMC) voor de GPO, een Windows-fileserver voor de share |

De OffScrub-scripts van Microsoft zitten er niet bij, omdat de officiële bron is verdwenen. Zonder die scripts gebruikt de client het verwijderprogramma van Office zelf. Hebt u nog een eigen kopie, dan kunt u die toevoegen. Zie [KEUZES.md](KEUZES.md#offscrub).

## Documentatie

| Document | Voor |
|---|---|
| [BEHEER.md](BEHEER.md) | Uitvoeren, problemen oplossen, zelf bouwen en uitbrengen |
| [LABTEST.md](LABTEST.md) | Afvinklijst voor het testdomein |
| [KEUZES.md](KEUZES.md) | Welke keuzes er gemaakt zijn en waarom |
| [BRONNEN.md](BRONNEN.md) | Waar elk feit vandaan komt, en wat nog bevestigd moet worden |

## Opbouw

| Map | Inhoud |
|---|---|
| `src/YS.OfficeMigrator.App` | De Windows-app (C#, .NET 10, WPF) |
| `src/YS.OfficeMigrator.Core` | Modellen, validatie en generatoren |
| `src/YS.OfficeMigrator.Client` | De scripts die in het pakket komen (Windows PowerShell 5.1) |
| `installer` | De MSI (WiX) |
| `tests` | xUnit en Pester |
| `tools` | Hulpmiddelen voor de ontwikkeling |

**Waarom WiX 5?** Vanaf versie 6 vraagt WiX een onderhoudsbijdrage bij commercieel gebruik (Open Source Maintenance Fee). Daarom staat het project vast op 5.0.2, de laatste versie zonder die voorwaarde. Die krijgt sinds februari 2026 geen beveiligingsupdates meer. WiX draait alleen op de bouwserver en niet bij de klant. Kiest Yellow Spring ervoor de bijdrage te betalen, verhoog dan het versienummer in `installer/YS.OfficeMigrator.Installer.wixproj`.

Yellow Spring. ICT kan slimmer. Het kan.
