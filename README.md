# humanmouse

Een native macOS-programma (Swift) dat muisbewegingen genereert die eruitzien als die van een echt mens. Werkt op **Intel-Macs en Apple Silicon** (universal binary).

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

**Opties:** `--width` (doelgrootte in punten, standaard 24), `--profile standard|relaxed|precise|fast`, `--speed 1.3`, `--rate 500` (Hz), `--hand left`, `--seed 42`, `--no-guard`.

**Veiligheid:** zodra je zelf de muis beweegt, stopt het afspelen. Ctrl-C laat ook altijd een ingedrukte knop los.

## Vergelijken met je eigen hand

Hiermee controleer je of het echt overtuigend is.

1. Neem je eigen bewegingen op:

   ```bash
   humanmouse record --seconds 10 --csv echt.csv --svg echt.svg
   ```

2. Genereer een vergelijkbare beweging:

   ```bash
   humanmouse simulate 120 620 1100 180 --runs 8 --svg nep.svg --csv nep.csv
   ```

3. Vergelijk de kinematica:

   ```bash
   humanmouse stats echt.csv nep.csv
   ```

De SVG toont links de baan (één punt per muisrapport, dus grotere afstand tussen punten betekent sneller) en rechts het snelheidsprofiel. `stats` geeft duur, rechtheid, topsnelheid, het moment van de topsnelheid en het aantal submovements.

Past het niet bij jouw stijl? Alle parameters staan met uitleg in [`HumanProfile.swift`](Sources/HumanMotion/HumanProfile.swift).

## Structuur

```
Sources/HumanMotion/      puur bewegingsmodel (portable, getest)
  TrajectoryPlanner.swift   Fitts, submovements, minimum-jerk, curvatuur
  MotorNoise.swift          tremor, drift, signaalafhankelijke ruis
  MotionSession.swift       sampling op de rapportagefrequentie, hover, kliktiming
  HumanProfile.swift        alle parameters en presets
Sources/humanmouse/       CLI + macOS CGEvent-driver
Tests/HumanMotionTests/   unit tests
```

## Bedoeld gebruik

Demo's en schermopnames, UI-tests, toegankelijkheidsonderzoek en onderzoek naar menselijke motoriek. Gebruik het niet om de voorwaarden van games of websites te omzeilen.
