# YS Office Migrator

Windows-app (WPF, .NET 10) die een pakket maakt om via GPO en share oude Office te verwijderen en Microsoft 365 te installeren. De clientscripts draaien als SYSTEM op machines van klanten. Fouten daarin zijn duur.

## Regels

- **Voer OffScrub, GetHelpCmd, `setup.exe /configure` en de client-, share- en GPO-scripts nooit echt uit op een ontwikkelmachine.** Alleen `-DryRun`, mocks en unittests.
- **Er wordt nooit Office verwijderd voordat de nieuwe bron lokaal klaarstaat en gecontroleerd is.** `lib/Removal.ps1` eist daarvoor een vergunning uit `lib/Source.ps1`. Omzeil die niet en laat de tests in de context "Removal never starts before the new Office is ready" staan.
- Na `removalStarted` stopt de client nooit voordat er Office op staat.
- Vertrouw niet op geheugen voor switches, codes, GUID's en registerpaden. Zoek het op en noteer de bron in `docs/BRONNEN.md`, met ✔ of ◐. Een ◐-gegeven mag nooit de enige bewaker zijn.
- Naam of vorm van iets in `settings.json` gewijzigd? Pas `SettingsGenerator`, het referentiebestand, `New-TestSettings` en de client samen aan; een contracttest bewaakt dat.
- Claim niets wat niet getest is. Wat een domein of echte Office nodig heeft, komt in `docs/LABTEST.md`.
- Keuzes die de engineer moet kennen, komen in `docs/KEUZES.md`.
- UI, rapporten, meldingen en documentatie in het Nederlands; code, identifiers, commentaar en commits in het Engels.
- De repository is openbaar: geen klantnamen, domeinen of SID's.

## Opbouw

| Onderdeel | Let op |
|---|---|
| `src/YS.OfficeMigrator.Core` | Geen Windows-afhankelijkheden; tests draaien ook op Linux |
| `src/YS.OfficeMigrator.App` | MVVM. Eigen stijlen in `Ui/Theme.xaml`; niets komt uit het Windows-thema. Nooit witte tekst op geel |
| `src/YS.OfficeMigrator.Client/Share` | Wordt letterlijk naar de share gekopieerd. Geen gegenereerde code: instellingen komen uit `settings.json` |
| `client/catalog.json` | Enige bron voor versies, producten, kanalen en talen, voor app én client |
| `Gpo/TaskStub.ps1` | Wordt één regel in de GPO-taak. Geen dubbele aanhalingstekens of procenttekens; moet ook in Constrained Language Mode werken |
| `Directory.Build.props` | Enige plek voor naam, bedrijf en slogan. `YsUpgradeCode` nooit wijzigen |

De client is een toestandsmachine: `precheck → inventory → stage → user → remove → reboot → install → verify → report`. Elke fase geeft `next`, `wait`, `retry` of `finish` terug (`lib/Workflow.ps1`). De toestand staat na elke stap op schijf. Alles wat Windows aanraakt zit in `lib/Platform.ps1` en is in de tests vervangen door `TestMachine.ps1`.

## Testen

```bash
dotnet test tests/YS.OfficeMigrator.Core.Tests
pwsh tests/Invoke-ScriptTests.ps1
```

- App-tests, MSI en NTFS-rechten draaien alleen op Windows (GitHub Actions).
- Referentiebestanden bijwerken: `UPDATE_GOLDEN=<volledig pad naar Golden> dotnet test …`, en daarna de diff nalezen. `status.client.json` komt van het clientscript: `UPDATE_STATUS=1` bij `Workflow.Tests.ps1`.
- Scripts zijn UTF-8 met BOM en CRLF. `python3 tools/Format-Scripts.py` zet de BOM.
- Windows PowerShell 5.1 is de norm. Bekende verschillen: `$PSScriptRoot` is leeg in standaardwaarden van parameters bij `-File`, en `if` zonder `else` als waarde in een hashtable geeft een fout.

## Pipeline

Elke push: scripts testen (5.1 en 7), analyzer, app testen, een gegenereerd pakket proefdraaien met `-DryRun`, MSI bouwen, installeren, bijwerken, starten en verwijderen. `microsoft-downloads.yml` controleert wekelijks of de ODT en Get Help nog zijn wat `docs/BRONNEN.md` zegt. Tag `v1.2.3` maakt een release. WiX blijft op 5.x (zie `docs/README.md`).
