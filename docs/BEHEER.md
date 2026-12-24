# Beheer

Voor de engineer die een migratie uitvoert, en voor wie de tool zelf onderhoudt.

## Een migratie van begin tot eind

1. **Inventariseren.** Maak een profiel in de modus Inventariseren en rol het uit. Er verandert niets, en na een dag of twee weet u precies wat er staat: versies, bitversies, talen, Publisher en 32-bits invoegtoepassingen.
2. **Keuzes maken.** Bekijk het dashboard. Let op machines met een behouden product in een andere bitversie, op Access Runtime en op invoegtoepassingen die alleen 32-bits bestaan.
3. **Pilot.** Zet de modus op Pilot en kies een groep met computers. Neem gebruikers met verschillende werkplekken, niet alleen de IT-afdeling.
4. **Productie.** Zet de modus op Productie, genereer opnieuw en voer beide scripts opnieuw uit. Het GPO-script vraagt of het pilotfilter weg mag.
5. **Afronden.** Exporteer het klantrapport, verwijder de GPO met `Remove-YSOfficeGpo.ps1` en daarna de share.

`LEESMIJ.html` in het pakket is het draaiboek met de waarden van die klant al ingevuld.

## Statussen

| Status | Betekenis | Wat doet u |
|---|---|---|
| Wacht | De machine wacht op de gebruiker, een tijdvenster, netstroom of een verbinding | Niets |
| Bezig | Er wordt gekopieerd, verwijderd of geïnstalleerd | Niets |
| Klaar | Gecontroleerd in orde | Niets |
| Inventaris | Alleen gerapporteerd | Niets |
| Aandacht | Overgeslagen, of klaar met een kanttekening. De reden staat erbij | Beoordelen |
| Mislukt | Gestopt na te veel pogingen. De oude Office staat er nog, tenzij installeren uitstond | Oorzaak oplossen, dan `-Reset` |
| **Kritiek** | Office is weg en Microsoft 365 staat er nog niet op. De machine blijft proberen | **Nu naar kijken** |

Een machine die is begonnen met verwijderen en daarna vier uur niets laat horen, wordt ook rood.

## Op de machine kijken

| Wat | Waar |
|---|---|
| Logbestand | `C:\ProgramData\YellowSpring\OfficeMigrator\logs\migration.log` |
| Logbestanden van OffScrub en van het verwijderprogramma van Office | dezelfde map |
| Logbestanden van Office | `C:\Windows\Temp`, beginnend met de computernaam |
| Voortgang | `C:\ProgramData\YellowSpring\OfficeMigrator\state\state.json` |
| Lokale taak | Taakplanner, map YellowSpring, taak OfficeMigrator |

De map is alleen leesbaar voor beheerders.

| Gebeurtenis (logboek Toepassing) | Betekenis |
|---|---|
| 900 | Migratie gestart |
| 901 | Verwijderen begint |
| 902 | Klaar, of overgeslagen met een kanttekening |
| 910 (bron YSOfficeMigratorStart) | De GPO-taak heeft geweigerd te starten; de tekst zegt waarom |
| 930 | Fout. De tekst zegt of er een nieuwe poging komt |
| 940 | Er staat geen Office meer en installeren is mislukt |

## Veelvoorkomende handelingen

**Bekijken wat er zou gebeuren**, zonder iets te wijzigen:

```powershell
powershell -ExecutionPolicy Bypass -File "\\server\share\client\Start-YSMigration.ps1" -DryRun
```

**Alles stilleggen.** Zet een leeg bestand `STOP` op de pakketshare. Machines controleren dat vóór elke stap, tot het verwijderen begint. Wie al bezig is met verwijderen, maakt het af. Haal het bestand weg om door te gaan.

**Een machine opnieuw laten beginnen**, als administrator op die machine:

```powershell
powershell -ExecutionPolicy Bypass -File "\\server\share\client\Start-YSMigration.ps1" -Reset
```

```powershell
gpupdate /target:computer
```

**Een pakket verversen.** Bij Pakketten haalt Verversen nieuwe versies van Get Help en de Office Deployment Tool op. Heeft Get Help een vervaldatum, dan ziet u daar hoeveel dagen er nog zijn. De versie van eind 2026 heeft er geen. Voer daarna **beide** scripts opnieuw uit: door de nieuwe bestanden veranderen de controlegetallen, dus ook de GPO. Doet u alleen de share, dan weigeren machines te starten. Machines die al bezig waren, maken het oude pakket af.

**Iets anders wijzigen aan een uitgerold pakket.** Pas nooit een bestand op de share aan; machines weigeren dan. Open het profiel, genereer een nieuw pakket en voer beide scripts uit.

## Ondertekenen

Klanten met AppLocker, App Control of een uitvoeringsbeleid AllSigned hebben ondertekende scripts nodig.

1. Installeer het certificaat voor programmacode in uw persoonlijke archief (Certificaten > Huidige gebruiker > Persoonlijk).
2. Kies het in stap 5, bij Share en GPO. De app ondertekent dan alle eigen scripts, met tijdstempel. De scripts van Microsoft blijven ongewijzigd.
3. Vertrouw de uitgever bij de klant: het certificaat in Vertrouwde uitgevers en een regel in AppLocker of App Control.

De melding aan de gebruiker draait in de sessie van die gebruiker. Houdt AppLocker alleen gebruikers tegen, dan verschijnt een gewoon Windows-bericht en staat er een waarschuwing in de tijdlijn.

## Beveiliging

- **Wie op de pakketshare kan schrijven, bepaalt nooit zelfstandig wat er draait.** De GPO bevat het controlegetal van de bootstrap en van het manifest, en het manifest dat van elk ander bestand. Er wordt eerst lokaal gekopieerd, dan gecontroleerd, dan pas uitgevoerd.
- **Wie de GPO kan bewerken, bepaalt dat wel.** Beperk dat recht zoals bij elke GPO met een taak als SYSTEM.
- De lokale map is alleen toegankelijk voor SYSTEM en Administrators. Eigenaar en rechten worden bij elke start gecontroleerd, ook als de map al bestond.
- Het venster van de gebruiker kan alleen vier vaste antwoorden geven. Al het andere telt als geen antwoord, en geen enkel antwoord slaat een controle over.
- Statusbestanden zijn invoer van buiten. Het dashboard waarschuwt als een bestand niet van de computer is waar het over gaat.

## Zelf bouwen

```bash
dotnet test tests/YS.OfficeMigrator.Core.Tests
```

```bash
pwsh tests/Invoke-ScriptTests.ps1
```

De generator en de meeste scripttests draaien op elk systeem. De app, de MSI en de rechtentests hebben Windows nodig en draaien in GitHub Actions. Elke push levert een installeerbare MSI op als artifact, met versie `0.1.<nummer>`.

**Een versie uitbrengen.** Zet een tag als `v1.2.0`. De pipeline test, bouwt en maakt een GitHub Release met de MSI en de SHA256.

**Code signing van de app en de MSI.** Maak in GitHub twee secrets: `SIGNING_CERTIFICATE` (het PFX-bestand in Base64) en `SIGNING_PASSWORD`. Ontbreken ze, dan slaat de pipeline het ondertekenen over.

**Downloads van Microsoft.** De workflow `microsoft-downloads.yml` haalt elke maandag de Office Deployment Tool en Get Help op met de code van de app, en controleert de handtekening en het gedrag. Wordt hij rood, dan heeft Microsoft iets veranderd: lees de melding en werk `BRONNEN.md` en `KEUZES.md` bij. GitHub draait zo'n schema alleen op de standaardtak, en stopt ermee als er 60 dagen niets in de repository verandert.

**Naam of huisstijl wijzigen.** Productnaam, bedrijf en slogan staan alleen in `Directory.Build.props`. Een logo zet u neer als `assets/logo.png`; ontbreekt dat, dan gebruikt de app het woordmerk als tekst. De kleuren staan in `src/YS.OfficeMigrator.App/Ui/Theme.xaml`, `src/YS.OfficeMigrator.Core/Generators/Templates/style.css`, `src/YS.OfficeMigrator.Core/Reporting/StatePresentation.cs` en `Show-YSDialog.ps1`.

**Nieuwe Office-versie of nieuw kanaal.** Voeg een regel toe aan `src/YS.OfficeMigrator.Client/Share/client/catalog.json`. App en client lezen allebei dat bestand.
