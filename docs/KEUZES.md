# Keuzes

Waar de opdracht ruimte liet, is steeds de veiligste optie gekozen. Per keuze staat er waarom, en waar u hem kunt veranderen.

## Moet u kennen

### OffScrub

De officiële repository `OfficeDev/Office-IT-Pro-Deployment-Scripts` bestaat niet meer. De scripts zijn daarom **niet** meegeleverd en ook niet uit een willekeurige kopie op GitHub gehaald: code die als SYSTEM op klantmachines draait, moet van een aantoonbaar zuivere bron komen.

- Heeft u de scripts nog van vroeger, wijs in stap 2 dan de map aan. De app zet ze ongewijzigd in het pakket, met hun SHA256 in het manifest.
- Zonder scripts werkt de tool ook: de engine Automatisch gebruikt dan het verwijderprogramma van Office zelf. Zie hieronder.
- De client vertrouwt de scripts niet op hun naam. Hij leest vóór gebruik welke switches er echt in staan, en controleert na afloop zelf wat er nog geïnstalleerd is.

### Get Help

Get Help is volgens Microsoft de opvolger van OffScrub. Het programma dat Microsoft nu aanbiedt, doet alleen niet wat de documentatie zegt: het kan geen versie kiezen, verwijdert alles, werkt op de achtergrond verder en heeft internet nodig. Dat is in het programma zelf nagelezen, zie [BRONNEN.md](BRONNEN.md#get-help). Daarom:

- **Het is de laatste keus in plaats van de eerste terugval.** De engine Automatisch probeert OffScrub, dan het verwijderprogramma van Office zelf, dan Get Help.
- **Het wordt alleen gebruikt waar alles weg mag.** Staat er een product dat moet blijven, zoals de Access Database Engine, dan start de client Get Help niet.
- **Het wordt niet gebruikt als herstarten uitstaat.** Het kan dan nog op de achtergrond bezig zijn en de nieuwe Office weer weghalen.
- **Het houdt niets tegen.** Lukt het downloaden niet, dan maakt de app het pakket zonder Get Help en zegt dat erbij.
- **Het herstelt vanzelf.** Brengt Microsoft een versie uit die `-OfficeVersion` kent, dan ziet de app dat bij het genereren, inclusief de vervaldatum van 90 dagen.

### Het verwijderprogramma van Office zelf

Elke Office-installatie met Windows Installer (2007 t/m 2016) brengt een eigen verwijderprogramma mee, met een door Microsoft beschreven stille stand. Voor Click-to-Run doet de Office Deployment Tool hetzelfde. Die route heeft geen VBScript, internet of extra bestanden nodig en verwijdert precies wat u kiest. Een beschadigde installatie krijgt hij soms niet weg; daar is OffScrub sterker. Hebt u die scripts, voeg ze dan toe.

De client kijkt vooraf of het verwijderprogramma er staat, in de vaste map van Office. Een vreemde opdracht in het register voert hij niet uit. Is er geen enkele bruikbare methode, dan blijft de oude Office staan en krijgt de machine status Aandacht.

### Office wordt nooit verwijderd zonder vangnet

De verwijderfuncties weigeren zonder een intern bewijs dat de nieuwe installatiebestanden compleet en gecontroleerd op de eigen schijf staan. Dat bewijs verloopt en wordt voor elke verwijdering opnieuw gevraagd. De enige uitzondering is een pakket waarin installeren bewust uitstaat; de app waarschuwt daarvoor.

### Groove is niet OneDrive

De opdracht vraagt "Groove = OneDrive", en één pagina van Microsoft schrijft dat ook. Maar `Groove` is de oude synchronisatie-app, die sinds januari 2021 niet meer wordt ondersteund. De app toont ze apart: OneDrive blijft standaard, de oude synchronisatie niet. Zie [BRONNEN.md](BRONNEN.md).

### Machines zonder Office

Standaard krijgt elke machine waarvoor de GPO geldt Microsoft 365, ook een zonder Office. In stap 3 staat een vinkje om die over te slaan.

### Openbare repository

Deze repository is openbaar. Er staan geen klantgegevens in en dat moet zo blijven. Een referentieback-up uit `tools/Export-GpoReference.ps1` bevat een domeinnaam en SID's: gebruik daarvoor een testdomein, of maak de repository eerst besloten.

## Techniek

| Keuze | Waarom |
|---|---|
| WiX 5.0.2 | Laatste versie zonder Open Source Maintenance Fee. Nadeel: sinds februari 2026 geen beveiligingsupdates meer. WiX draait alleen op de bouwserver, dus het risico zit in de bouwstraat en niet bij de klant. |
| `Core` zonder Windows-afhankelijkheden | Modellen, validatie en generatoren zijn zo op elk systeem te testen. |
| Eén `catalog.json` voor app en client | Productnamen, GUID's en regels kunnen niet uit elkaar lopen. |
| Vaste clientscripts, instellingen in `settings.json` | Er wordt geen PowerShell gegenereerd. Daardoor zijn de scripts te lezen, te testen en te ondertekenen. |
| Taak en clientscripts laden alleen modules van Windows zelf (`$PSHOME\Modules`) | Sommige software overschrijft `PSModulePath` op de machine. Dan ontbreken basisopdrachten zoals `Get-FileHash`, of laadt SYSTEM modules uit een map waar anderen in mogen schrijven. |
| Get Help en ODT worden bij het genereren gedownload | Alleen via HTTPS van Microsoft, en alleen met een geldige handtekening van Microsoft. |
| Vervaldatum van Get Help, als die er is = vroegste aannemelijke datum + 90 dagen | Liever een week te vroeg waarschuwen dan een engine die niet meer start. |
| Aparte shares voor pakket en log | Computers schrijven in de log. Dat hoort niet bij bestanden die als SYSTEM draaien. |

## Verwijderen en installeren

| Keuze | Waarom |
|---|---|
| Onbekende Office-producten en serverproducten blijven altijd staan | Melden is veilig, gokken niet. |
| `RemoveMSI` gaat alleen mee als alle MSI-versies 2007 t/m 2016 geselecteerd zijn en alles wat blijft is uit te zonderen | Anders verwijdert Microsoft 365 alsnog iets wat u wilde behouden. |
| `RemoveMSI` gaat alleen bij de eerste installatiepoging mee | Mislukt het, dan stopt de ODT de hele installatie. Een restant van oude Office mag Microsoft 365 niet tegenhouden. |
| OffScrub krijgt nooit `/BYPASS` | Die switch slaat controles over. |
| Kan een oud product niet weg, dan gaat de installatie na drie rondes toch door | Een gebruiker met Microsoft 365 en een restant is beter af dan een zonder Office. De machine krijgt status Aandacht. |
| Afwijkend updatekanaal na installatie is een waarschuwing | Meestal zet een GPO of Cloud Update dat terug. Opnieuw installeren helpt dan niet. |
| Semi-Annual uit een geïmporteerde XML wordt Monthly Enterprise | De kanalen zijn samengevoegd. |
| Productsleutels uit een geïmporteerde XML worden niet overgenomen | Geen geheimen in profiel of pakket. |
| Een onmogelijke combinatie op een machine geeft status Aandacht en wordt elke dag opnieuw bekeken | Haalt iemand het product weg, dan gaat de migratie vanzelf verder. |

## Gebruiker

| Keuze | Waarom |
|---|---|
| Niet geantwoord telt niet als uitstel | Iemand die in een vergadering zit, verliest geen beurt. |
| Geforceerd sluiten alleen na de uiterste datum | Op zijn de keren uitstel, dan verdwijnt de knop, maar er sluit niets vanzelf. |
| De melding pakt de toetsenbordfocus niet | Wie zit te typen, start de migratie niet per ongeluk met Enter. |
| Zonder iemand aangemeld gaat het direct door, tenzij er nog Office-processen draaien | Bijvoorbeeld een geplande taak met Excel. |
| Na het verwijderen houdt de client de computer wakker | Een laptop die halverwege in slaap valt, heeft geen Office. |

## Wanneer opgeven

| Situatie | Wat de client doet |
|---|---|
| Nog niets verwijderd, vijf keer mislukt | Stopt met status Mislukt. De oude Office werkt nog. |
| Share en internet zijn onbereikbaar | Wacht en telt geen poging, tot 30 dagen na de start. |
| Al verwijderd, installeren mislukt | Stopt nooit. Wisselt tussen de bronnen en blijft rood in het dashboard. |
| Een andere installatie blijft hangen na het verwijderen | Installeert na een uur wachten toch. |
| Openstaande herstart van Windows | Wacht hooguit drie dagen. |
| Meer dan vier uur stil na het begin van verwijderen | Het dashboard kleurt de machine rood. |

## Share en GPO

| Keuze | Waarom |
|---|---|
| Het sharescript weigert een map waarin iets anders staat | Het zet nieuwe rechten. Dat mag nooit gebeuren op een bestaande map met gegevens. |
| Van een vorig pakket worden alleen bestanden opgeruimd die in het vorige manifest staan | Wat iemand er zelf bij zette, blijft. |
| Rechten op SID, niet op naam | Werkt ook op een Nederlandstalige domeincontroller. |
| Het GPO-script weigert een GPO met andere instellingen | `Import-GPO` zou die wissen. |
| Van pilot naar productie: het oude filter verdwijnt pas na bevestiging | `Import-GPO` laat het filter staan, dus anders zou alleen de pilotgroep meedoen. |
| Koppelen alleen aan een OU, met het aantal computers in de bevestiging | De domeinroot wordt geweigerd. |

## App

| Keuze | Waarom |
|---|---|
| "Kopie" van een profiel wist klantgegevens en zet de modus op Inventariseren | Zo rolt niemand per ongeluk het pakket van klant A uit bij klant B. |
| Eén bevestiging voor alle waarschuwingen, die vervalt als er een bij komt | Wat u niet gezien hebt, hebt u niet bevestigd. |
| Genereren schrijft alleen in uw eigen map | Op de share komt pas iets als u het sharescript uitvoert of op "Naar de share kopiëren" klikt. |
