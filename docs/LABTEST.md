# Labtest

Alles hieronder is **niet** op een echte machine of in een echt domein getest. De logica eromheen wel, met nagebootste machines (zie [Wat al getest is](#wat-al-getest-is)). Loop deze lijst af in een testdomein voordat het naar een klant gaat.

**Nodig:** een testdomein met een domeincontroller en een fileserver, een beheerwerkplek met GPMC, en virtuele machines met Windows 11 en Windows 10 waarvan u een momentopname kunt terugzetten. Houd per scenario een schone momentopname bij de hand.

Werk de blokken in volgorde af. Blok A en B zijn voorwaarde voor de rest.

## A. Installatie en app

- [ ] **A1 MSI installeren.** Dubbelklik op de MSI. *Verwacht:* schermen in paars, snelkoppeling in het startmenu, app start zonder beheerrechten.
- [ ] **A2 Stil installeren en bijwerken.** `msiexec /i <nieuwere msi> /qn` over een oudere versie. *Verwacht:* één vermelding in Programma's en onderdelen. (Draait ook in de pipeline.)
- [ ] **A3 Hoge resolutie.** Open de app op 150% en 200%, en versleep hem tussen twee schermen met verschillende schaling. *Verwacht:* scherpe tekst, niets valt buiten beeld.
- [ ] **A4 Alleen toetsenbord.** Loop de wizard door met Tab, pijlen, spatie, Enter en Alt+letter. *Verwacht:* de focus is altijd zichtbaar en alles is te bedienen.
- [ ] **A5 Downloads.** Genereer een pakket met Get Help, ODT en Office-bron. *Verwacht:* alle drie worden opgehaald, de handtekening klopt, de app meldt of Get Help een vervaldatum heeft. Noteer de duur en de grootte van `1_Share\ODT\Office`.
- [ ] **A6 Pakket zonder extra's.** Genereer een pakket zonder OffScrub-scripts, en een keer met `aka.ms` geblokkeerd. *Verwacht:* een waarschuwing over OffScrub, een melding dat Get Help er niet in zit, en een compleet pakket.
- [ ] **A7 config.office.com.** Exporteer daar een configuratie en importeer hem in stap 3. *Verwacht:* de keuzes kloppen en de app meldt wat niet is overgenomen.

## B. Share en GPO

- [ ] **B1 Voorvertoning.** `.\New-YSOfficeShare.ps1 -WhatIf`. *Verwacht:* een overzicht, en er is niets gewijzigd.
- [ ] **B2 Share maken.** Zonder `-WhatIf`. *Verwacht:* twee shares, alle controlegetallen kloppen.
- [ ] **B3 Rechten van gebruikers.** Log in als gewone gebruiker en probeer te schrijven in beide shares. *Verwacht:* geweigerd.
- [ ] **B4 Rechten van computers.** Start op een werkplek een opdrachtprompt als SYSTEM (`psexec -s cmd`) en probeer: lezen uit het pakket (lukt), schrijven in het pakket (geweigerd), een eigen bestand in de log maken en overschrijven (lukt), een bestand van een andere computer lezen (geweigerd).
- [ ] **B5 Niet-lege map.** Voer het sharescript uit met `-LocalPath` op een map met andere bestanden. *Verwacht:* het script stopt en er is niets gewijzigd.
- [ ] **B6 Referentie van de GPO.** Voer in het testdomein `tools\Export-GpoReference.ps1` uit en draai daarna `dotnet test tests/YS.OfficeMigrator.Core.Tests`. *Verwacht:* de overgeslagen test draait nu en slaagt. **Doe dit vóór B7.**
- [ ] **B7 GPO importeren.** `.\Deploy-YSOfficeGpo.ps1 -WhatIf`, daarna zonder. *Verwacht:* `Import-GPO` slaagt, het script meldt dat de taak en de controlegetallen erin staan. Open de GPO in de editor: er staat één Onmiddellijke taak, als `NT AUTHORITY\System` met hoogste bevoegdheden.
- [ ] **B8 Handmatige route.** Plak `ScheduledTasks.xml` in de editor van een lege GPO, volgens LEESMIJ. *Verwacht:* dezelfde taak.
- [ ] **B9 Van pilot naar productie.** Importeer een pilotpakket met groep en daarna een productiepakket zonder groep, met dezelfde GPO-naam. *Verwacht:* het script vraagt of het filter weg mag. Controleer daarna de beveiligingsfilters.
- [ ] **B10 Koppelen.** `-LinkTo` met een OU, met de domeinroot en met een OU die niet bestaat. *Verwacht:* bij de OU een vraag met het aantal computers, bij de andere twee een weigering.
- [ ] **B11 Leesrecht.** Zet een computer buiten de pilotgroep en draai `gpresult /r /scope computer`. *Verwacht:* de GPO staat bij "niet toegepast: geweigerd (beveiliging)" en niet bij "ontoegankelijk".

## C. Starten op de client

- [ ] **C1 Inventariseren.** Pakket in modus Inventariseren op een machine met Office. *Verwacht:* statusbestand op de logshare, juiste producten, bitversie en talen, en niets gewijzigd. Herhaal dit voor elke Office-versie die uw klanten hebben; dit bevestigt de registersleutels uit BRONNEN.
- [ ] **C2 Dry-run.** `powershell -ExecutionPolicy Bypass -File <share>\client\Start-YSMigration.ps1 -DryRun` op een machine met Office. *Verwacht:* negen fasen in het venster, niets gewijzigd.
- [ ] **C3 Herhalen.** Draai na afloop vijf keer `gpupdate /target:computer`. *Verwacht:* er gebeurt niets meer. De taak stopt binnen een paar seconden.
- [ ] **C4 Aangepast bestand.** Wijzig één teken in `settings.json` op de share. *Verwacht:* de client doet niets, gebeurtenis 910 noemt het bestand en het dashboard toont de machine.
- [ ] **C5 Geplante map.** Maak als gewone gebruiker vooraf `C:\ProgramData\YellowSpring\OfficeMigrator`. *Verwacht:* de taak weigert en meldt dat de map niet door het systeem is gemaakt. Geef daarna op een andere machine gewone gebruikers wijzigrechten op `C:\ProgramData\YellowSpring`. *Verwacht:* ook dan een weigering.
- [ ] **C6 Uitvoeringsbeleid.** Zet per GPO het uitvoeringsbeleid op AllSigned. *Verwacht:* zonder ondertekening een duidelijke melding, met een ondertekend pakket werkt het.
- [ ] **C7 AppLocker of App Control.** Dwing een scriptregel af. *Verwacht:* bij Constrained Language Mode doet de client niets en meldt dat. Met een toegestaan certificaat werkt het. Let ook op de melding aan de gebruiker, die in de sessie van de gebruiker draait.
- [ ] **C8 Defender.** Kijk tijdens C1, D1 en D4 in Defender (for Endpoint) of er iets wordt gemeld.

## D. Verwijderen en installeren

Controleer na elk scenario: Word start en activeert, de talen kloppen, het dashboard zegt Klaar en `C:\ProgramData\YellowSpring\OfficeMigrator` bevat alleen nog logbestanden en de markering.

- [ ] **D1 Office 2016 MSI, met OffScrub.** *Verwacht:* 2016 weg, Microsoft 365 erop. Vergelijk de exitcode in `migration.log` met BRONNEN.
- [ ] **D2 Office 2016 MSI, met alleen Get Help.** *Verwacht:* Office verdwijnt binnen 90 minuten, daarna een herstart en Microsoft 365. **Belangrijkste vraag:** werkt `GetHelpCmd.exe` als SYSTEM zonder aangemelde gebruiker? Noteer de tekst uit het log. Werkt het niet, gebruik deze engine dan niet.
- [ ] **D3 Office 2010 of 2013 MSI met Nederlands taalpakket.** Taalkeuze "zelfde talen als voorheen". *Verwacht:* dezelfde talen terug.
- [ ] **D4 Voorgeïnstalleerde consumentenversie** (`O365HomePremRetail`). *Verwacht:* weg, zakelijke versie erop.
- [ ] **D5 Gemengd:** Office 2010 MSI, Visio 2016 MSI en consumenten-M365. Visio op "alleen waar het al stond". *Verwacht:* alles weg, Microsoft 365 met Visio erop.
- [ ] **D6 Microsoft 365 staat er al goed.** *Verwacht:* binnen een minuut Klaar, zonder melding aan de gebruiker.
- [ ] **D7 32-bits Microsoft 365 naar 64-bits.** *Verwacht:* omgezet zonder verwijderstap. Controleer daarna de invoegtoepassingen.
- [ ] **D8 Access Database Engine 2016.** Met gelijke bitversie. *Verwacht:* blijft staan en werkt nog. Met andere bitversie: de machine krijgt status Aandacht en er is niets verwijderd.
- [ ] **D9 Eén Click-to-Run-product weg**, bijvoorbeeld Project 2019 naast Microsoft 365. *Verwacht:* alleen Project verdwijnt.
- [ ] **D10 Office uit de Microsoft Store.** *Verwacht:* weg voor alle gebruikers, ook na het aanmaken van een nieuw profiel.
- [ ] **D11 Zonder VBScript.** Verwijder de functie VBScript (`Remove-WindowsCapability`). *Verwacht:* engine Automatisch gebruikt het verwijderprogramma van Office zelf. Engine "alleen OffScrub" verwijdert niets en meldt het.
- [ ] **D12 Outlook-profiel.** Controleer bij D1 en D4 of het bestaande Outlook-profiel, handtekeningen en sjablonen er nog zijn.
- [ ] **D13 Office 2003 of 2007**, alleen als klanten dat nog hebben.
- [ ] **D14 Verwijderprogramma van Office zelf.** Pakket zonder OffScrub, op machines met Office 2010, 2013 en 2016 MSI, met Nederlands taalpakket en Visio of Project. *Verwacht:* alles stil weg, ook de taalpakketten, zonder venster en zonder herstart midden in het proces. **Dit is de route die u zonder OffScrub-scripts altijd gebruikt: test hem als eerste.**
- [ ] **D15 Office 2013 Click-to-Run** zonder OffScrub. *Verwacht:* stil verwijderd. Blijft het staan, dan meldt het dashboard dat en is er niets anders aangeraakt.
- [ ] **D16 Beschadigde Office.** Verwijder vooraf de map `OFFICE16` van een Office 2016 MSI. *Verwacht:* het verwijderprogramma van Office lukt of mislukt, maar de machine eindigt altijd met een werkende Office. Een restant geeft status Aandacht. Hernoem op een andere machine vooraf `Office Setup Controller`. *Verwacht:* er wordt niets aangeraakt en het dashboard zegt dat het eigen verwijderprogramma ontbreekt (tenzij OffScrub in het pakket zit).

## E. Als het misgaat

- [ ] **E1 Stroom eraf tijdens het verwijderen.** Zet de virtuele machine hard uit terwijl OffScrub of Get Help loopt. *Verwacht:* na het opstarten gaat hij vanzelf verder en eindigt met Microsoft 365.
- [ ] **E2 Stroom eraf tijdens het installeren.** *Verwacht:* idem.
- [ ] **E3 Netwerk weg na het verwijderen.** *Verwacht:* de installatie gaat door vanaf de lokale kopie. De status komt op de share zodra het netwerk terug is.
- [ ] **E4 Share en internet weg vóór het klaarzetten.** *Verwacht:* de oude Office blijft staan, status Wacht.
- [ ] **E5 Noodrem.** Zet `STOP` op de share vóór het verwijderen, en bij een andere machine tijdens het verwijderen. *Verwacht:* de eerste stopt, de tweede maakt het af.
- [ ] **E6 Schijf bijna vol.** Minder dan 10 GB vrij. *Verwacht:* er wordt niets verwijderd, na vijf pogingen status Mislukt met de reden.
- [ ] **E7 Slaapstand.** Laat een laptop op netstroom tijdens de installatie met rust, met een slaapstand van 5 minuten. *Verwacht:* hij blijft wakker tot het klaar is.
- [ ] **E8 Opnieuw beginnen.** Voer na E6 `Start-YSMigration.ps1 -Reset` uit volgens LEESMIJ. *Verwacht:* de migratie begint opnieuw.

## F. De gebruiker

- [ ] **F1 Melding.** *Verwacht:* venster met klantnaam en tekst, scherp op 150%, de focus blijft waar de gebruiker aan het typen is.
- [ ] **F2 Uitstellen.** Stel drie keer uit. *Verwacht:* het venster telt af en daarna verdwijnt de knop Later.
- [ ] **F3 Uiterste datum voorbij met een niet-opgeslagen document.** *Verwacht:* aftelklok, daarna sluit Word. Kijk of Word het document herstelt.
- [ ] **F4 Twee aangemelde gebruikers** via snel wisselen. *Verwacht:* beiden krijgen de vraag, en uitstel van één van beiden telt.
- [ ] **F5 Tijdvenster.** Venster van 19:00 tot 06:00. *Verwacht:* overdag gebeurt er niets.
- [ ] **F6 Herstart.** Instelling "alleen als het nodig is". *Verwacht:* alleen een aftelklok als het nodig is, daarna gaat het vanzelf verder.

## G. Bijzondere machines

- [ ] **G1 Server, domeincontroller en RDS- of AVD-host.** *Verwacht:* overgeslagen met status Aandacht. Controleer vooral dat Windows 11 Enterprise multi-session wordt herkend.
- [ ] **G2 Windows op ARM.** *Verwacht:* noteer wat er gebeurt; dit is nergens nagebootst.
- [ ] **G3 Opnieuw geïnstalleerde machine met dezelfde naam** en een nieuw computeraccount. *Verwacht:* status in `<naam>.2.json`, en één regel in het dashboard.
- [ ] **G4 VPN.** Een laptop die pas na het aanmelden verbinding heeft. *Verwacht:* begint bij de eerstvolgende beleidsverversing met verbinding.

## H. Dashboard en afronden

- [ ] **H1 Voortgang** met minstens tien machines. *Verwacht:* aantallen kloppen, filteren werkt, de tijdlijn klopt met `migration.log`.
- [ ] **H2 Export.** *Verwacht:* de CSV opent goed in een Nederlandstalige Excel, het klantrapport is af te drukken.
- [ ] **H3 Pakket verversen.** Klik bij Pakketten op Verversen, voer beide scripts opnieuw uit. *Verwacht:* machines die nog niet begonnen waren gebruiken het nieuwe pakket, machines die bezig waren maken het oude af.
- [ ] **H4 Opruimen.** `.\Remove-YSOfficeGpo.ps1`. *Verwacht:* GPO en koppelingen weg.

## Wat al getest is

| Onderdeel | Hoe |
|---|---|
| Generatoren, validatie, import en export | Unittests met vaste referentiebestanden, op Windows |
| De app zelf | Tests die alle pagina's openen, alle knoppen in de wizard doorlopen en een pakket genereren met nagebootste downloads, op Windows |
| Clientscript | Alle fasen op een nagebootste machine, onder Windows PowerShell 5.1 en PowerShell 7: elke exitcode, stroomuitval bij elke opdracht, share weg, beschadigde bron, ontbrekend VBScript, gemengde installaties |
| App en client samen | Een pakket van de app draait met `-DryRun` door alle negen fasen, in Windows PowerShell op Windows. Dezelfde instellingen doorlopen een complete migratie op een nagebootste machine |
| Vertrouwensketen | De echte opdracht uit de GPO, op een echte Windows-server in de pipeline: rechten op de map, controlegetallen, weigeren bij wijzigingen |
| Rechten op de share | De echte NTFS-rechten op een map in de pipeline, zonder domein |
| GPO-scripts | Met nagebootste cmdlets. De indeling van de back-up is vergeleken met echte back-ups van Microsoft. **De import zelf is nooit uitgevoerd** |
| Downloads van Microsoft | De echte Office Deployment Tool en Get Help worden in de pipeline opgehaald en op handtekening gecontroleerd. Ze worden daar nooit uitgevoerd |
| MSI | Installeren, bijwerken, starten en verwijderen in de pipeline |
