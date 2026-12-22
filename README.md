# humanmouse

<img src="docs/icon.png" width="128" alt="HumanMouse-icoon">

Een native macOS-programma (Swift) in je menubalk dat je muis beweegt als je even weg bent, zoals jij dat zelf zou doen. Daarnaast keert het een extern muiswiel om en dimt het je scherm verder dan je laptop zelf kan. Werkt op **Intel-Macs en Apple Silicon** (universal binary).

## Waarom Swift?

- **Native toegang** tot CoreGraphics `CGEvent`, dezelfde laag waar echte HID-muisevents doorheen gaan. Geen bridges, geen runtime.
- **Precieze timing**: gecompileerde code zonder garbage collector, dus de events komen exact op het geplande moment (125–1000 Hz). In Python of JavaScript zie je haperingen door GC- en interpreter-jitter, en juist die timing verraadt nepbewegingen.
- **Universal binary**: één bestand voor `x86_64` (Intel) en `arm64` (M-chips).
- Het bewegingsmodel (`HumanMotion`) is puur Swift zonder OS-afhankelijkheden, dus ook op Linux te testen.

## Hoe het menselijk wordt

Een rechte lijn met wat ruis erbovenop valt meteen op. Dit model volgt in plaats daarvan hoe de menselijke motoriek werkt, op basis van de wetenschappelijke literatuur:

| Laag | Wat het doet | Bron |
|---|---|---|
| **Fitts' law** | Bewegingstijd = a + b·log₂(afstand/doelgrootte + 1). Verre en kleine doelen kosten meer tijd. | Fitts 1954 |
| **Minimum-jerk-profiel** | Elke beweging versnelt en remt vloeiend af (klokvormig snelheidsprofiel). | Flash & Hogan 1985 |
| **Scheef snelheidsprofiel** | De topsnelheid ligt vóór het midden, met een lange afremfase richting het doel. | |
| **Submovements** | Een snelle, onnauwkeurige eerste slag (meestal net te kort), daarna kleinere correcties die elkaar deels overlappen. | Meyer et al. 1988 |
| **Signaalafhankelijke ruis** | Hoe sneller de beweging, hoe groter de afwijking, zowel aan het eindpunt als onderweg. | Harris & Wolpert 1998 |
| **Gebogen banen** | Lichte bogen door rotatie rond pols/elleboog, afhankelijk van richting en hand (links/rechts). | |
| **Tremor en drift** | Fysiologische tremor (~8–12 Hz) en een langzame houdingsdrift (Ornstein–Uhlenbeck). Die gaat door tussen bewegingen, dus de cursor springt nooit. | |
| **Sensor-realisme** | Samples op de rapportagefrequentie van een echte muis (125 Hz, met jitter), afgerond op het pixelraster, met gehele delta's. | |
| **Klikken** | Een korte pauze vóór het klikken, een log-normaal verdeelde houdduur (~95 ms) en de juiste klik-status bij dubbelklikken. | |

Elke beweging is reproduceerbaar met `--seed`.

## Installeren

Je hebt de Xcode Command Line Tools nodig (`xcode-select --install`), Swift 5.7 of nieuwer en macOS 11 of nieuwer.

```bash
git clone https://github.com/yorbott/humanmouse.git
```

```bash
cd humanmouse && make build
```

Een universal binary (Intel + Apple Silicon) bouw je met:

```bash
make universal
```

Die komt in `dist/humanmouse`. De CI bouwt hem ook bij elke push en zet hem als artifact bij de GitHub Actions-run.

Faalt `make build` met *"no such module 'PackageDescription'"*? Dan is het pakketsysteem van Swift (SwiftPM) op je Mac stuk, maar de compiler zelf werkt wel. Bouw dan zonder SwiftPM:

```bash
make build-swiftc
```

Het programma komt dan in `.build/swiftc/humanmouse`. De app (`make app`) gebruikt SwiftPM sowieso niet.

### Toestemming

macOS laat alleen programma's met **Toegankelijkheid**-toestemming de muis besturen:

```bash
.build/release/humanmouse check
```

Zet daarna je Terminal (of iTerm, of de binary zelf) aan onder **Systeeminstellingen → Privacy en beveiliging → Toegankelijkheid**.

## Gebruik

```bash
humanmouse move 800 450
```

```bash
humanmouse click 1200 80 --width 40
```

```bash
humanmouse click 640 400 --double
```

```bash
humanmouse drag 300 300 900 500
```

```bash
humanmouse demo --count 15
```

Coördinaten zijn macOS-schermpunten, met (0, 0) linksboven op het hoofdscherm.

**Opties:** `--steady` (bij `demo` en `idle`: tempo en doelgrootte niet laten variëren), `--width` (doelgrootte in punten, standaard 24), `--profile standard|relaxed|precise|fast`, `--speed 1.3`, `--rate 500` (Hz), `--hand left`, `--seed 42`, `--no-guard`.

**Veiligheid:** zodra je zelf de muis beweegt, stopt het afspelen. Ctrl-C laat ook altijd een ingedrukte knop los.

## De app

```bash
make app && open dist/HumanMouse.app
```

In het **menu in de menubalk** zitten de dingen voor elke dag: automatisch bewegen, je scherm wakker houden, het muiswiel en dimmen. Het grote venster heeft vier onderdelen:

- **Bewegen:** automatisch bewegen instellen, een profiel kiezen, tempo en doelgrootte instellen (standaard het gemiddelde: ze dwalen er tijdens het bewegen langzaam omheen, zoals aandacht en vermoeidheid bij een mens), een live voorbeeld bekijken, een demo starten, of naar een punt bewegen of klikken (aan te wijzen met de cursor).
- **Kalibreren:** een korte oefening (40 doelen, ongeveer 1 minuut) die jouw manier van bewegen leert.
- **Analyse:** vergelijkt jouw bewegingen met nagebootste. *Bewaar in Mijn profiel* maakt het profiel beschikbaar in de app en in de CLI (`--profile mine`).
- **Echt of nep:** kijk of je een echte beweging van jezelf van een nagebootste kunt onderscheiden.

Zonder eigen certificaat moet je na elke nieuwe build opnieuw toestemming geven. Met een certificaat, dat je één keer maakt, hoeft dat niet meer: zie *Toestemming na een nieuwe build*.

Zie je in het Dock een leeg icoon? macOS bewaart iconen in een cache. `make app` vernieuwt die nu zelf. Helpt dat niet, herstart dan het Dock met `killall Dock`.


### In je Apps-map en het Dock

```bash
make install-app
```

Dit bouwt de app, zet hem in */Programma's* (Applications) en opent hem. Daarna vind je HumanMouse in Launchpad en via Spotlight (⌘ spatie). Om hem in het Dock te houden: klik met de rechtermuisknop op het icoon in het Dock › *Opties* › *Bewaar in Dock*. Updates via de app werken die kopie ook bij.

### Vergelijk mens en bot (experimenteel)

Zet dit aan in *HumanMouse › Instellingen… › Geavanceerd*. Onderaan het Analyse-scherm komt dan een knop *Start vergelijking*: hij neemt eerst jou een ingestelde tijd op (standaard 1 minuut), en laat daarna de bot **exact dezelfde bewegingen nalopen** — dezelfde afstanden en doelgroottes (raak de muis dan niet aan). Zo verschillen de twee opnames alleen in de beweging zelf, niet in de taak, en meet je eerlijk. Vervolgens draait `scripts/detect_tells.py` op beide en zie je de uitslag — welke kenmerken mens en bot scheiden — meteen in de app. De twee opnames worden bewaard in *~/Library/Application Support/humanmouse/vergelijking/*, zodat je ze ook los kunt analyseren. Vereist `python3` op je Mac.

### Bijwerken vanuit de app

Na één keer `make app` weet de app uit welke map hij gebouwd is. Hij kijkt dan zelf af en toe of er een nieuwe versie is. Is die er, dan verschijnt *Update beschikbaar* in de zijbalk en in het menubalkpaneel. *Werk bij en herstart* doet `git pull` en `make app` in die map en start de nieuwe versie. Handmatig controleren kan via *HumanMouse › Zoek naar updates…*. Zonder app kan het ook met `make update`.

### Toestemming na een nieuwe build

Zonder vast certificaat ziet macOS elke nieuwe build als een ander programma. De oude regel in Toegankelijkheid werkt dan niet meer, en er verschijnt geen nieuwe. Reset de toestemming:

```bash
make reset-permission
```

Open daarna de app en geef opnieuw toestemming.

**Eenmalig, zodat dit niet meer nodig is:**
1. Open Sleutelhangertoegang en kies Sleutelhangertoegang → Certificaatassistent → Maak een certificaat aan.
2. Vul als naam `HumanMouse Development` in, kies als identiteitstype *Zelfondertekende basis* en als certificaattype *Codesignering*.
3. Maak het certificaat aan.

`make app` gebruikt het daarna automatisch, en de toestemming blijft bewaard bij nieuwe builds.

### Menubalk en automatisch bewegen

Rechtsboven in de menubalk, naast het Bedieningspaneel, staat een HumanMouse-icoon. Een klik opent een klein paneel met een schakelaar voor automatisch bewegen met de wachttijd in minuten, het omkeren van een extern muiswiel, extra dimmen van het scherm, een profielkeuze en een knop om het venster weer te openen. Dat werkt ook als het venster dicht is.

Apps van anderen kunnen niets toevoegen aan het Bedieningspaneel zelf. Dat kan pas vanaf macOS 26, via een widget-extensie die je met de volledige Xcode bouwt en ondertekent. Daarom zit de snelle toegang in de menubalk.

**Automatisch bij inactiviteit** (in de app onder *Bewegen*, of in de menubalk) begint na een instelbare tijd zonder muis- of toetsenbordgebruik (standaard 2 minuten) af en toe te bewegen, over al je aangesloten schermen, met het gekozen profiel. Het stopt zodra je de muis beweegt, typt, klikt of scrolt. Zonder app kan het ook in de terminal:

```bash
humanmouse idle --after 120
```

**Willekeur** (onder *Bewegen*) regelt hoeveel alles varieert: hoe ver tempo en doelgrootte langzaam schommelen, hoe snel en hoe grillig dat gaat, een extra tempoverschil per losse beweging, en van hoe klein tot hoe groot de doelen zijn bij de demo en automatisch bewegen. *Standaard* zet alles terug.

**Gedrag** (voor demo en automatisch bewegen, elk los aan te zetten in de app of met een optie in de terminal):

| App | Terminal | Wat het doet |
|---|---|---|
| Een tijdje in één gebied blijven | `--stay-in-area` | Blijft een aantal bewegingen in een gebied, met veel kortere pauzes, en gaat dan naar een ander gebied. |
| Echt klikken | `--clicks` | Meestal links, soms rechts. Nooit in de buurt van de menubalk of het Dock, nooit dubbel. Na een rechtermuisklik gaat de cursor eerst minstens 500 pt weg en sluit het menu met een linkerklik, zodat er niets uit gekozen wordt. Let op: dit klikt echt op wat er onder de cursor staat. |
| Scrollwielknop ingedrukt houden | `--middle-drag` | Soms de middelste knop vasthouden tijdens een beweging, zoals bij verschuiven in een node graph. |
| Af en toe scrollen | `--scroll` | Een paar tikken van het scrollwiel die versnellen en vertragen, soms een tweede tik of een kleine correctie terug. |

Klikken en scrollen van HumanMouse zelf tellen niet als "je bent terug". Alleen jouw eigen toetsen, klikken en scrolls stoppen het.

Hoe vaak er geklikt en gescrold wordt, en hoe een scrollbeweging eruitziet, leert HumanMouse van je **vrije opname** (zie hieronder). Zonder opname gelden de standaardwaarden.

**Sluimer.** Standaard stopt automatisch bewegen zodra je scherm volgens je instellingen zou gaan sluimeren of de schermbeveiliging zou starten, en wacht het tot je terug bent. Met *Scherm wakker houden* vraagt HumanMouse macOS om het scherm aan te houden zolang automatisch bewegen aanstaat: geen sluimer en geen schermbeveiliging, ook niet tijdens de wachttijd. Je Mac vergrendelt dan dus ook niet vanzelf. Vergrendel je hem zelf, dan stopt het altijd. Controleren kan met `pmset -g assertions`: daar staat dan *HumanMouse: scherm wakker houden*.

**Video.** Kijk je een film, dan raak je de muis ook een tijd niet aan. Met *Niet tijdens video* begint automatisch bewegen pas als geen andere app het scherm meer aanhoudt. Dat geldt ook voor videogesprekken en voor apps als Amphetamine. Standaard staat dit uit.

**Dock.** HumanMouse staat alleen in het Dock zolang er een venster open is. Sluit je dat, dan blijft het in de menubalk.

**Sneltoetsen.** Met ⌃⌥⌘I zet je automatisch bewegen aan of uit, vanuit elke app; je hoort een kort geluid. Met ⌃⌥⌘D zet je het extra dimmen aan of uit, zonder geluid: handig als het scherm te donker is om het menu te vinden. In de app start ⌘R een demo, stopt Esc of ⌘. hem, en wissel je met ⌘1 tot ⌘4 van onderdeel.

**Starten bij inloggen.** Met *Start bij inloggen* (in *HumanMouse › Instellingen…*, ⌘,) opent HumanMouse zonder venster als je inlogt en staat het alleen in de menubalk. Dit maakt `~/Library/LaunchAgents/com.github.yorbott.humanmouse.plist` aan.

## Je eigen bewegingen leren en nabootsen

1. **Gegevens verzamelen.** Kies een van deze drie:
   - **Kalibreren** in de app (aanbevolen). De doelen en hun grootte zijn bekend, dus ook je nauwkeurigheid, je pauze vóór een klik en je klikduur worden gemeten.
   - **Vrije opname** in de app: hij neemt op terwijl je je Mac gewoon gebruikt. Hij telt ook je klikken en de tikken van je scrollwiel (alleen meeluisteren, er wordt niets tegengehouden), zodat automatisch bewegen even vaak klikt en scrolt als jij.
   - **Opname via de terminal:**

     ```bash
     humanmouse record --seconds 120 --csv echt.csv
     ```

     Daarna leer je het profiel met:

     ```bash
     humanmouse learn echt.csv
     ```

2. **Meten.** Per beweging meet HumanMouse onder meer de bewegingstijd tegenover de moeilijkheid (Fitts), waar de topsnelheid valt, hoe ver de eerste slag te kort of te lang uitkomt, de kromming, het aantal correctieslagen, de meetfrequentie van je muis en je klikritme.
3. **Schatten.** HumanMouse begint met directe schattingen en simuleert dan precies dezelfde bewegingen (zelfde start, doel en grootte). Elke parameter wordt bijgesteld tot de nagebootste bewegingen, gemeten met exact dezelfde code, dezelfde statistieken hebben als die van jou.
4. **Vergelijken.** Je krijgt een tabel *jij tegenover nagebootst*, een Fitts-grafiek en dezelfde bewegingen naast elkaar getekend.
5. **Opslaan en samenvoegen.** *Bewaar in Mijn profiel* voegt de bewegingen toe aan je eerder opgeslagen bewegingen en leert het profiel opnieuw op alles samen. Meerdere kalibratierondes worden zo één profiel. Met *Begin opnieuw…* wis je alles. Alles staat in *~/Library/Application Support/humanmouse/*, los van de app: het blijft bij updates bewaard en wordt bij het openen vanzelf geladen.
6. **Testen.** Onder *Echt of nep* zie je steeds een echte beweging van jou en een nagebootste naast elkaar, in willekeurige volgorde. Gemiddeld rond 5 van de 10 goed betekent dat je ze niet uit elkaar houdt.
7. **Bewaren of delen.** *Exporteer opname…* bewaart je ruwe bewegingen als JSON (bij kalibratie met de echte doelen). Via *Importeer…* analyseer je er later een of meer tegelijk, of in de terminal met `humanmouse learn ronde1.json ronde2.json`.

### Trainingsmap

Heb je goede opnames geëxporteerd, zet ze dan in de trainingsmap: *Analyse › Mijn profiel › Open map* (*~/Library/Application Support/humanmouse/training/*). HumanMouse leest alle `.json`- en `.csv`-bestanden daarin bij het openen en leert *Mijn profiel* eruit, samen met de bewegingen die je in de app hebt bewaard. Dubbele bewegingen tellen één keer. Zet je er een bestand bij of haal je er een weg, dan wordt het profiel opnieuw geleerd zodra je terug bent in de app. Is de map leeg, dan telt alleen wat je in de app bewaart. Er worden hooguit 1600 bewegingen gebruikt; bij meer gaan de bestanden uit de map voor. Gebruik exports van *Opname*, niet van *Profiel*: in een profiel zitten geen bewegingen.

### Hoe *Mijn profiel* beweegt

Met *Bewaar in Mijn profiel* bewaart HumanMouse ook je bewegingen zelf (naast eerdere, dus vaker kalibreren geeft een rijkere bibliotheek), tot de laatste 1600. Vanaf 12 bruikbare bewegingen worden nieuwe bewegingen daaruit opgebouwd:

1. **Bibliotheek van je eigen bewegingen.** Voor elke nieuwe beweging kiest HumanMouse opgenomen bewegingen met een vergelijkbare afstand, richting en doelgrootte. Hij draait en rekt ze naar het nieuwe begin- en eindpunt, mengt er een tweede doorheen, varieert het tempo en landt binnen het doel zoals jij dat deed. Jouw eigenaardigheden blijven zo behouden, en geen twee bewegingen zijn gelijk.
2. **Virtuele hand met terugkoppeling.** Waar niets vergelijkbaars is opgenomen (bijvoorbeeld een veel langere afstand), en voor een laatste correctie, stuurt een gesimuleerde hand de cursor naar het doel. De eerste slag is blind en net te hard of te zacht. Daarna ziet de hand met ongeveer 90 ms vertraging waar de cursor is, en stuurt bij. Doorschieten en terugveren ontstaan daardoor vanzelf, zonder boogjes per correctie.

In *Analyse* zie je de vergelijking met deze nagebootste bewegingen. Elke beweging wordt daar nagebootst zonder zijn eigen opname, dus het is een eerlijke test. Met de keuze *Alleen het model* vergelijk je met het oude, parametrische model, dat de andere profielen gebruiken.

Daarna gebruik je het profiel zo:

```bash
humanmouse demo --profile mine
```

## Structuur

```
Sources/HumanMotion/      puur bewegingsmodel (portable, getest)
  TrajectoryPlanner.swift   Fitts, submovements, minimum-jerk, curvatuur
  MotorNoise.swift          tremor, drift, signaalafhankelijke ruis
  MotionSession.swift       sampling op de rapportagefrequentie, hover, kliktiming
  HumanProfile.swift        alle parameters en presets
  MotionLearning.swift      meten, profiel schatten, vergelijken
  TrialRecording.swift      opnames bewaren en laden (JSON)
  MotionLibrary.swift       bewegingen opbouwen uit je eigen opnames
  FeedbackHand.swift        virtuele hand met optimale terugkoppeling (LQR, visuele vertraging)
  DensePath.swift           gedeeld padformaat
  PointerRules.swift        wanneer iets een echte beweging is
  TrainingData.swift        trainingsmap en bewaarde bewegingen samen
  MacMouseDriver.swift      CGEvent-driver en recorder (alleen macOS)
  EventTap.swift            meeluisteren met muisgebeurtenissen (alleen macOS)
  ScrollReverser.swift      muiswiel omkeren (alleen macOS)
Sources/humanmouse/       CLI
App/                      SwiftUI-app (make app)
Tests/HumanMotionTests/   unit tests
```

## Bedoeld gebruik

Demo's en schermopnames, UI-tests, toegankelijkheidsonderzoek en onderzoek naar menselijke motoriek. Gebruik het niet om de voorwaarden van games of websites te omzeilen.
