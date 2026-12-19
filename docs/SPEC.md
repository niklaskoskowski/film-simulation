# iOS-App-Spezifikation: Physikalische Filmsimulation

## Zweck dieses Dokuments

Dieses Markdown ist eine Bauanleitung für Claude. Ziel ist eine eigene native iOS-App, die das im Referenzvideo gezeigte Konzept umsetzt: eine iPhone-Kamera und digitale Dunkelkammer, bei der der Filmlook nicht als klassischer Filter oder Grain-Overlay entsteht, sondern aus einer physikalisch motivierten Simulation von Filmemulsion, Farbwolken, Halation, Entwicklung und Scan.

Referenz:

- Instagram-Reel: https://www.instagram.com/reel/Dg8aufiKHxl/
- Im Video gezeigte App: AaronFilm von Aaron Rasmussen / Aanalog
- App Store: https://apps.apple.com/us/app/aaronfilm/id6834455803

Wichtig: Baue eine eigene App mit eigenem Namen, eigener UI und eigenen Parametern. Übernimm keine Marken, Texte, Assets oder Code der Referenz-App. Die Referenz dient nur als Funktions- und Konzeptvorlage.

## Arbeitsanweisung an Claude

Arbeite in kleinen, überprüfbaren Schritten. Erstelle zuerst ein lauffähiges Xcode-Projekt mit SwiftUI, Swift Concurrency, AVFoundation, Core Image und Metal. Keine externen Dependencies, solange sie nicht zwingend nötig sind. Trenne UI, Kamera, Bildpipeline, Persistenz und Simulation sauber. Schreibe Tests für die mathematischen Kernfunktionen und dokumentiere jede Näherung, die statt einer echten physikalischen Simulation verwendet wird.

Beginne nicht mit der vollständigen 14,7-Milliarden-Kristall-Simulation. Baue zuerst einen schnellen, tile-basierten Metal-Prototyp, der denselben visuellen Effekt über stochastische Farbwolken, schichtabhängige Streuung und Halation erzeugt. Die Architektur muss später eine feinere Simulation erlauben.

## Produktidee

Die App ist Kamera und Dunkelkammer in einem:

1. Foto als RAW oder Apple ProRAW aufnehmen oder importieren.
2. Bild in eine Entwicklungs-Warteschlange legen.
3. Auf dem Gerät lokal „entwickeln“: Belichtung der Emulsion, Korn-/Farbwolkenbildung, Halation, Negativ, Scan.
4. Ergebnis auf einem Leuchttisch ansehen, exportieren oder erneut mit anderen Einstellungen entwickeln.
5. Im Grain Microscope extrem in das Bild zoomen und die simulierte Kornstruktur als RGB-Farbwolken, Schichten, Negativ oder 3D-/Seitenansicht untersuchen.

Kernversprechen:

- Kein Preset-Filter und kein nachträgliches Noise-Overlay.
- Korn und Halation entstehen aus demselben Simulationsmodell.
- Verarbeitung vollständig lokal auf dem iPhone.
- Keine Cloud, kein Account, kein Tracking, kein KI-Training mit Nutzerfotos.
- Langsame Entwicklung ist Teil des Produkts, muss aber transparent, pausierbar und fortsetzbar sein.

## Beobachtetes Referenzkonzept

Das Video zeigt bzw. beschreibt:

- Ein iPhone wird scherzhaft unter Wasser gekühlt, weil die Verarbeitung das Gerät stark erwärmt.
- Die App besitzt eine Temperaturanzeige und eine Entwicklungs-Warteschlange.
- Beispielanzeige: 5 Frames zu entwickeln, 4 wartend, geschätzte Queue-Zeit ca. 2:25 Minuten.
- Ein Foto braucht laut Caption über 30 Sekunden, wenn das iPhone nicht überhitzt ist.
- Statistik im Video: durchschnittliche vollständige Entwicklung ca. 35,7 s bei thermischem Zustand „Nominal“, 41,2 s bei „Fair“, 59,7 s bei „Serious“.
- Ausgangspunkt ist Bayer-RAW, damit individuelle Pixelinformationen ohne Apples Computational Photography genutzt werden können.
- Simuliert werden laut Video 14,7 Milliarden Silberhalogenidkristalle eines 35-mm-Filmstücks.
- Sichtbar sind nach der Entwicklung nicht die Kristalle selbst, sondern Farbwolken („dye clouds“).
- Filmstocks im Video:
  - `Liminal 640T`: tungstenbalancierter Farbfilm, starke warme/orange-rote Halation um helle Lichter, inspiriert von CineStill bzw. Kodak Vision3 ohne Remjet.
  - `Impossible 640T`: fiktiver Film mit invertierter Physik, blaue Wellenlängen verhalten sich wie längere Wellen; Ergebnis ist blaue/cyanfarbene Halation.
  - `Technoir BW`: harter Schwarzweißfilm mit starkem Korn und tiefen Schatten.
- Grain Microscope mit Umschaltung `Photo` / `Grain`, Pinch-Zoom bis in den Bereich mehrerer hundert Prozent bzw. ca. 941×, Maßstab ca. 10 µm, Miniatur „Full Frame“ mit Positionsanzeige, Plus/Minus-Buttons.
- Dye-Clouds-Menü mit `3D`, `Top`, `Side`, `Orbit`, `All layers`, `Red`, `Green`, `Blue`, `Show negative` und einer nicht vollständig lesbaren Option für unbelichtete Bereiche.
- Frame-Ansicht mit Filmstockname, Datum/Uhrzeit, `Exposure & scan`, `Grain microscope` und `Export`.
- Dunkle, analog-skeuomorphe Kamera-UI: blaugraue Panels, runder Auslöser, rundes Temperaturinstrument, technische/monospace Zahlen, Beschriftungen wie `ANALOG`, `DEVELOPMENT`, `CAMERA OFF`, `TAP ANY PANEL TO RETURN`.
- Beispielbilder: Tokio bei Nacht, Neon, In-N-Out-Schild, Skyline, Tageslicht mit japanischen Schildern, Hornisse vor heller Lampe, Pier/Strand, Flughafen-Gepäckausgabe, Schwarzweiß-Porträts.
- Datenschutz-/Preisaussage: Fotos bleiben auf dem Telefon, werden nicht für KI-Training genutzt, App ist kostenlos mit optionaler Pro-Version.

Zusätzlich aus der App-Store-Beschreibung der Referenz:

- Tap-to-focus/meter, Halten zum Sperren, EV-Regler.
- Manueller Modus mit ISO-Sperre und Verschlusszeit auf unterstützten Rückkameras.
- RAW-/ProRAW-Import aus Fotos oder Dateien.
- Original bleibt neben dem entwickelten Foto auf dem Leuchttisch.
- Weiter fotografieren, während Bilder entwickeln.
- Entwicklungsframe antippen für Fast Develop, Restzeit und Pause.
- Entwicklung wird nach Verlassen der App beim Zurückkehren fortgesetzt.
- Grain Microscope zeigt, wie sich die Kornstruktur von Lichtern zu Schatten verändert.
- Pro-Funktionen: Belichtungs- und Scan-Bearbeitung nach der Aufnahme, Original-RAW-Export, zusätzliche Filmstocks, maximale RAW-Aufnahme inkl. 48 MP ProRAW, 32-bit TIFF, neue Kopien aus gespeicherten Frames entwickeln.
- Weißabgleich 2000–7500 K, Presets Tungsten 3200 K und Daylight 5500 K.
- Camera Control auf unterstützten iPhones.
- iOS 18 oder neuer, iPhone-only als Ziel.

## Eigene Produktdefinition

Arbeitsname: `FilmPhysics` oder ein anderer eigener Name. Verwende im Code neutrale Namen und keine Referenzmarken.

### Zielplattform

- iPhone, iOS 18+
- Swift 6, SwiftUI
- AVFoundation für Kamera und RAW-Aufnahme
- Core Image für Basisoperationen
- Metal Compute für Simulation, Halation und Grain-Rendering
- PhotosUI / PhotoKit für Import und Export
- SwiftData oder Core Data für Metadaten; Bilddateien im App-Container
- Keine externen Pakete in Version 1

### Nicht-Ziele für Version 1

- Keine echte Simulation jedes einzelnen Silberhalogenidkristalls in Echtzeit.
- Keine Cloud-Verarbeitung.
- Keine Social-Funktionen.
- Keine Videoentwicklung.
- Kein Android- oder Web-Port.
- Kein Anspruch auf farbmetrisch exakte Nachbildung eines realen Films.

## Nutzerabläufe

### 1. Fotografieren

1. App öffnet direkt die Kamera.
2. Nutzer wählt Filmstock.
3. Nutzer tippt zum Fokussieren/Messen, hält zum Sperren oder stellt EV ein.
4. Optional manueller Modus: ISO sperren, Verschlusszeit wählen.
5. Auslöser nimmt RAW/ProRAW auf, falls unterstützt; sonst Fallback mit klarer Meldung.
6. Frame landet sofort in der Entwicklungs-Queue.
7. Kamera bleibt benutzbar, während im Hintergrund entwickelt wird.

### 2. Importieren

1. Nutzer importiert RAW, DNG, Apple ProRAW oder als Fallback JPEG/HEIF aus Fotos/Dateien.
2. App speichert Original unverändert.
3. Nutzer wählt Filmstock und Startparameter.
4. Frame wird in die Queue gelegt.

### 3. Entwickeln

1. Queue zeigt aktive und wartende Frames.
2. Jeder Frame zeigt Fortschritt, geschätzte Restzeit und thermischen Zustand.
3. Nutzer kann pausieren, fortsetzen, abbrechen oder Fast Develop aktivieren.
4. App kann geschlossen werden; beim Neustart wird die Queue aus persistierten Zuständen fortgesetzt.
5. Fertige Frames erscheinen auf dem Leuchttisch.

### 4. Ansehen und exportieren

1. Frame öffnen.
2. Vorher/Nachher oder Original/Entwickelt vergleichen.
3. `Exposure & Scan` öffnen, Parameter ändern und als neue Kopie entwickeln.
4. Grain Microscope öffnen.
5. JPEG, TIFF oder Original-RAW exportieren bzw. teilen.

### 5. Grain Microscope

1. Entwickeltes Foto öffnen.
2. Zwischen `Photo` und `Grain` umschalten.
3. Per Pinch und Pan extrem zoomen.
4. Farbwolken als RGB-Partikel/Schichten sehen.
5. Ansicht wählen: 3D, Top, Side, Orbit.
6. Layer filtern: alle, Rot, Grün, Blau.
7. Negativ anzeigen.
8. Maßstab, Zoomfaktor und Full-Frame-Miniatur mit Positionsrechteck anzeigen.

## Screens und UI

### Kamera

- Vollbild-Sucher, dunkle analoge Bedienoberfläche.
- Oben: App-Name, Filmstock-Auswahl, Temperaturinstrument.
- Mitte: Fokus-/Belichtungsrechteck, optionales Raster, Histogramm optional.
- Unten: Thumbnail/Leuchttisch, großer runder Auslöser, Import-Button.
- EV-Regler als vertikales oder horizontales Rad.
- Anzeige von ISO, Verschlusszeit, EV, RAW-Status und Queue-Zähler.
- Klare Zustände für keine Berechtigung, keine RAW-Unterstützung, Kamera aus und Überhitzung.

### Development Queue

- Liste oder Panels der Frames mit Thumbnail, Filmstock, Status und Fortschritt.
- Zusammenfassung: `TO DEVELOP`, `WAITING`, `EST. QUEUE TIME`.
- Temperaturanzeige mit iOS-Thermal-State: Nominal, Fair, Serious, Critical.
- Aktionen: Pause, Resume, Cancel, Fast Develop.
- Hinweis, dass Entwicklung lokal läuft und bei App-Schließung fortgesetzt wird.

### Light Table / Leuchttisch

- Raster aller Frames.
- Status-Badges: Wartend, Entwickelt, Fertig, Fehler.
- Original und entwickelte Version bleiben verknüpft.
- Filter nach Filmstock und Status.
- Mehrfachauswahl für Export/Löschen erst in späterer Version.

### Frame Detail

- Großes Bild, Filmstock, Aufnahmedatum, Kamera-EXIF, Entwicklungsdauer, thermischer Verlauf.
- Buttons: `Exposure & Scan`, `Grain Microscope`, `Export`, `Develop Copy`, `Delete`.
- Vergleichsansicht Original/Entwickelt per Slider oder Halten.

### Exposure & Scan

Regler:

- Exposure / Push-Pull in EV
- Weißabgleich 2000–7500 K, Presets 3200 K und 5500 K
- Scan-Belichtung
- Scan-Kontrast
- Schwarzpunkt
- Weißpunkt
- Sättigung nur als Scan-Parameter, nicht als Filter
- Halation-Stärke nur, wenn sie als physikalischer Parameter des Filmstocks modelliert wird, z. B. Remjet-/Rückstreuungsfaktor
- Kornskala nur als Emulsionsparameter, nicht als Overlay-Stärke

Jede Änderung erzeugt eine neue Entwicklungsversion; das Original bleibt unverändert.

### Grain Microscope

- Vollbild-Canvas mit Metal-Rendering.
- Segmented Control `Photo` / `Grain`.
- Menü `Dye Clouds`: 3D, Top, Side, Orbit, All layers, Red, Green, Blue, Show negative, Show unexposed.
- Legende für Rot/Grün/Blau mit Partikelgröße in µm.
- Zoomfaktor, Maßstabsbalken, Full-Frame-Miniatur, Plus/Minus.
- Beim Zoomen darf das Bild nicht einfach pixelig skaliert werden; die Kornstruktur muss prozedural bzw. aus gespeicherten Simulationsdaten neu gerendert werden.

### Statistik

- Anzahl Fotos, abgeschlossene Versuche, aktive Entwicklungszeit.
- Zeit pro thermischem Zustand.
- Durchschnittliche vollständige Entwicklungszeit pro thermischem Zustand.
- Nur abgeschlossene, ununterbrochene Versuche in den Durchschnitt aufnehmen.
- Gemischte thermische Zustände anteilig aufteilen.
- Hinweis: iOS liefert Thermal-Kategorien, keine Gradzahlen.

### Einstellungen

- Standard-Filmstock
- Weißabgleich
- RAW-/ProRAW-Auflösung
- Fast-Develop-Verhalten
- Speicherverwaltung
- Datenschutztext: lokale Verarbeitung, keine Uploads, kein Tracking
- Optional Pro-Upgrade, falls Monetarisierung gewünscht

## Bildpipeline

Die Pipeline muss als Kette physikalisch motivierter Stufen modelliert werden. Jede Stufe bekommt eigene Parameter, Tests und Debug-Ausgaben.

### Stufe 0: Eingabe normalisieren

- RAW/DNG/ProRAW dekodieren.
- Schwarzpegel, Weißpegel, Bayer-Muster, Farbmatrix, Weißabgleich und EXIF lesen.
- Lineare Szene-RGB-Werte erzeugen; keine Apples Computational-Photography-Ergebnisse verwenden, wenn RAW verfügbar ist.
- Bei JPEG/HEIF: sRGB linearisieren und als „nicht-lineare Quelle“ markieren.
- Orientierung, Crop und Seitenverhältnis festlegen.
- Optional auf Arbeitsauflösung begrenzen, aber Originalauflösung für Export erhalten.

### Stufe 1: Spektrale Näherung

Echte Spektren liegen nicht vor. Approximiere die Szene mit drei Farbkanälen und einer filmstockspezifischen Sensitivitätsmatrix:

```text
exposureRGB = sensitivityMatrix(stock) * sceneLinearRGB
```

Parameter pro Filmstock:

- Rot-/Grün-/Blau-Sensitivität
- Farbtemperatur-Balance
- Cross-Talk zwischen Schichten
- Überbelichtungs-Schulter
- Unterbelichtungs-Zehe

### Stufe 2: Emulsionsschichten

Modelliere mindestens drei Schichten:

- Blauempfindliche Schicht oben
- Grünempfindliche Schicht in der Mitte
- Rotempfindliche Schicht unten

Jede Schicht besitzt:

- Dicke und Tiefe
- Kristallgrößenverteilung
- Empfindlichkeit
- Entwicklungsrate
- Farbwolkenfarbe
- Streuungs-/Halationsparameter
- maximale Dichte

Für Schwarzweiß: eine oder mehrere monochrome Schichten mit Silberdichte statt Farbwolken.

### Stufe 3: Stochastische Belichtung und Entwicklung

Ziel: Korn entsteht aus Zufallsprozessen, nicht aus einem Overlay.

Pragmatischer Ansatz für Version 1:

- Erzeuge pro Tile eine deterministische Zufallsverteilung mit Seed aus Frame-ID + Filmstock + Parametern.
- Verwende Blue-Noise- oder Poisson-Disk-ähnliche Punktverteilung für Kristall-/Wolkenzentren.
- Jeder Punkt besitzt Position, Radius, Schicht, Schwelle und Entwicklungsstärke.
- Wahrscheinlichkeit der Entwicklung hängt von lokaler Belichtung, Schichtempfindlichkeit und Kristallgröße ab.
- Entwickelte Punkte erzeugen Farbwolken mit weichem radialem Profil.
- Dichte wird akkumuliert, nicht einfach additiv über das Bild gelegt.
- In Lichtern sättigt die Dichte; in Schatten bleiben einzelne Wolken sichtbar.
- Gleicher Seed + gleiche Parameter müssen dasselbe Ergebnis liefern.

Spätere Ausbaustufe:

- Mehrere Kristallgrößenklassen pro Schicht.
- Räumliche Clusterbildung.
- Entwicklungsdiffusion zwischen benachbarten Punkten.
- Getrennte Simulation von latentem Bild, Entwicklung, Bleichen/Fixieren und Farbwolkenbildung.

### Stufe 4: Halation und Streuung

Halation entsteht, wenn starkes Licht durch die Emulsion läuft, an der Rückseite reflektiert wird und benachbarte Bereiche erneut belichtet.

Modell:

- Berechne pro Schicht eine Überbelichtungsmaske oberhalb eines Schwellenwerts.
- Falte diese Maske mit einer mehrskaligen PSF, z. B. Summe aus mehreren Gauß-Kernen.
- Gewichte die PSF farbabhängig: lange Wellenlängen streuen/reflektieren stärker bei normalem Film; beim Impossible-Stock umgekehrt.
- Addiere die Rückbelichtung vor der stochastischen Entwicklung, nicht als Glow nach dem fertigen Bild.
- Parameter: Remjet-Faktor, Rückreflexion, Streuradius, Schichtabstand, Schwelle, Farbgewichte.

Wichtig: Halation darf nicht nur ein Bloom-Filter auf dem Endergebnis sein. Sie muss die lokale Belichtung und damit Korn/Dichte beeinflussen.

### Stufe 5: Negativ

- Aus entwickelten Farbwolken entsteht ein Farbnegativ mit orangefarbener Maske bei Farbfilm.
- Dichte pro Kanal berechnen: `density = -log10(transmission)`.
- Charakteristische Kurve pro Schicht anwenden: Zehe, linearer Bereich, Schulter.
- Optional Negativansicht im Grain Microscope und als Debug-Export.

### Stufe 6: Scan

- Negativ invertieren.
- Orange-Maske herausrechnen.
- Weißabgleich, Scan-Belichtung, Kontrast, Schwarz-/Weißpunkt anwenden.
- Farbraum für Export: Display P3 oder sRGB; TIFF optional 16-bit oder 32-bit Float.
- Keine zusätzliche Schärfung, kein zusätzliches Grain, kein Vignetten-Filter in der Standardpipeline.

## Filmstock-Parameter

Definiere Filmstocks als Daten, nicht als hartcodierte UI-Logik.

```swift
struct FilmStock: Codable, Identifiable {
    let id: String
    let name: String
    let type: FilmType // color, blackAndWhite
    let colorTemperatureKelvin: Double
    let sensitivityMatrix: Matrix3x3
    let layers: [EmulsionLayer]
    let characteristicCurve: CharacteristicCurve
    let halation: HalationParameters
    let negativeMaskRGB: SIMD3<Float>
    let scanDefaults: ScanParameters
}
```

### Stock A: Warm Tungsten 640T

Eigener Name, Konzept ähnlich Liminal:

- Tungstenbalance 3200 K
- Starke orange-rote Halation
- Warme Lichter, teal-grüne Schatten
- Sichtbares, unregelmäßiges Korn
- Hohe Empfindlichkeit, weiche Schulter in Lichtern
- Nacht- und Neonmotive als Referenz

### Stock B: Impossible 640T

- Invertierte Wellenlängen-Logik
- Blaue/cyanfarbene Halation
- Kalte Stadtlichter, science-fiction-artige Farbverschiebung
- Gleiche Kornstruktur, aber vertauschte Farb-/Streuparameter

### Stock C: Technoir BW

- Schwarzweiß
- Harter Kontrast, tiefe Schatten
- Grobes, silbernes Korn
- Halation neutral bis leicht warm
- Keine Farbwolken, sondern Silberdichte

## Performance-Strategie

Die Referenz ist bewusst langsam. Die eigene App sollte den Look erreichen, ohne das Gerät unnötig zu kochen.

- Tile-basierte Metal-Compute-Pipeline, z. B. 512×512 oder 1024×1024 Tiles mit Overlap für Halation.
- Zwischenbilder als Float16-Texturen.
- Fortschritt pro Tile speichern, damit Entwicklung fortgesetzt werden kann.
- Queue seriell abarbeiten; parallele Entwicklung nur, wenn Thermal-State und Speicher es erlauben.
- Fast Develop: niedrigere Simulationsdichte oder größere Tiles für Vorschau, danach optional volle Qualität.
- Vorschau in niedriger Auflösung, Export in voller Auflösung.
- Thermal-State überwachen und bei `serious`/`critical` automatisch pausieren oder Qualität reduzieren.
- Speicherlimits prüfen; große ProRAW-Dateien nicht mehrfach vollständig im RAM halten.
- Deterministische Seeds für reproduzierbare Ergebnisse.

Zielwerte für Version 1:

- Vorschau-Entwicklung: unter 5 Sekunden auf aktuellem iPhone.
- Volle Entwicklung: 10–40 Sekunden sind akzeptabel, wenn Fortschritt und Queue transparent sind.
- Kein Absturz bei App-Wechsel, Sperrbildschirm oder Neustart während der Queue.
- Keine dauerhafte Überhitzung ohne Warnung/Pause.

## Datenmodell

```swift
struct FrameRecord: Identifiable, Codable {
    let id: UUID
    var createdAt: Date
    var sourceType: SourceType // cameraRAW, importedRAW, importedJPEG
    var originalFileName: String
    var thumbnailFileName: String?
    var filmStockID: String
    var status: DevelopmentStatus
    var parameters: DevelopmentParameters
    var versions: [DevelopmentVersion]
    var exif: EXIFSummary?
    var thermalSamples: [ThermalSample]
}

struct DevelopmentVersion: Identifiable, Codable {
    let id: UUID
    var createdAt: Date
    var parameters: DevelopmentParameters
    var outputFileName: String?
    var negativeFileName: String?
    var grainDataFileName: String?
    var durationSeconds: Double?
    var status: DevelopmentStatus
}
```

Dateien:

- `Originals/<frame-id>.dng`
- `Thumbnails/<frame-id>.jpg`
- `Developed/<frame-id>-<version-id>.jpg`
- `Negatives/<frame-id>-<version-id>.tiff` optional
- `GrainData/<frame-id>-<version-id>.bin` optional für Microscope
- `QueueState.json` oder SwiftData für fortsetzbare Jobs

## Grain Microscope im Detail

Das Microscope ist kein einfacher Bildzoom. Es rendert die Simulationsstruktur.

Anforderungen:

- Photo-Modus zeigt das entwickelte Bild.
- Grain-Modus zeigt Farbwolken als Partikel/Wolken.
- Zoom von 1× bis mindestens 500×, Ziel 1000×.
- Pan mit einem Finger, Pinch mit zwei Fingern.
- Maßstab in µm, basierend auf angenommener Filmfläche 36×24 mm.
- Legende mit durchschnittlicher Wolken-/Kristallgröße pro Farbe.
- Full-Frame-Miniatur mit aktuellem Ausschnitt.
- Layer-Filter Rot/Grün/Blau.
- Side-Ansicht zeigt Schichtquerschnitt: Blau oben, Grün Mitte, Rot unten.
- Top-Ansicht zeigt Projektion von oben.
- 3D/Orbit zeigt Wolken als Punkte/Sprites im Raum; einfache Metal- oder SceneKit-Darstellung genügt.
- Show Negative invertiert die Darstellung in Negativfarben.
- Show Unexposed zeigt nicht entwickelte Kristalle als blasse Punkte.

Implementierung:

- Speichere pro entwickeltem Frame entweder kompakte Partikeldaten oder generiere Partikel deterministisch aus Seed + Parametern + Dichtekarte neu.
- Für große Bilder nur sichtbaren Ausschnitt generieren.
- Partikel als instanced Sprites in Metal rendern.
- Farbwolken mit weichem Alpha-Profil, nicht als harte Pixel.

## Fehler- und Sonderfälle

- Keine Kamera-Berechtigung: Erklärung und Link zu Einstellungen.
- Keine Foto-Berechtigung: Import über Dateiauswahl ermöglichen.
- Gerät unterstützt kein RAW: Import bleibt verfügbar; Kamera-Fallback klar kennzeichnen.
- Zu wenig Speicher: Queue pausieren, Meldung mit benötigtem Platz.
- Entwicklung unterbrochen: Job als fortsetzbar markieren.
- Beschädigte RAW-Datei: Fehler am Frame anzeigen, Original nicht löschen.
- Thermal-State Critical: Entwicklung pausieren und Nutzer informieren.
- Export fehlgeschlagen: Original und entwickelte Datei bleiben erhalten.

## Datenschutz und Produktregeln

- Alle Fotos bleiben lokal.
- Keine Analyse-SDKs.
- Kein Account.
- Keine Cloud-Synchronisation in Version 1.
- Keine Nutzung von Fotos für KI-Training.
- EXIF-Ortsdaten beim Teilen nur nach Nutzerentscheidung übernehmen.
- Datenschutztext in App und App-Store-Beschreibung klar formulieren.

## Monetarisierung optional

Falls gewünscht, wie Referenz als Freemium:

Kostenlos:

- Unbegrenzte Aufnahmen
- RAW-Import
- Ein Farbfilmstock
- JPEG-Export
- Grain Microscope

Pro als Einmalkauf:

- Zusätzliche Filmstocks
- Exposure & Scan nach der Aufnahme
- Original-RAW-Export
- 48 MP ProRAW, falls unterstützt
- 32-bit TIFF
- Neue Kopien aus gespeicherten Frames

Kein Abo, wenn es zur Produktidee passen soll.

## Entwicklungsplan für Claude

### Phase 1: Projektgerüst und Import

- Xcode-Projekt mit SwiftUI anlegen.
- Ordnerstruktur: `App`, `Camera`, `Pipeline`, `Simulation`, `Models`, `Persistence`, `Views`, `Tests`.
- Foto-/Datei-Import für JPEG, HEIF, DNG, ProRAW.
- Leuchttisch mit Thumbnails.
- Frame-Detail mit Originalbild.
- Persistenz der Frame-Metadaten.

Abnahme: Ein importiertes Bild bleibt nach App-Neustart erhalten und kann geöffnet werden.

### Phase 2: Einfache Filmpipeline

- Lineare RGB-Daten erzeugen.
- Sensitivitätsmatrix, charakteristische Kurve, Negativ, Scan.
- Filmstock-Parameter als JSON oder Swift-Structs.
- Metal-Shader für Farbtransformation.
- Vorher/Nachher-Vergleich.

Abnahme: Ein importiertes Foto kann mit Warm Tungsten 640T entwickelt und als JPEG exportiert werden.

### Phase 3: Halation vor der Entwicklung

- Überbelichtungsmaske pro Kanal.
- Mehrskalige PSF-Blur-Pipeline in Metal.
- Farbabhängige Rückbelichtung.
- Parameter für normalen und invertierten Stock.

Abnahme: Neon-/Lampenmotive zeigen warme Halation bei Stock A und blaue Halation bei Stock B, ohne dass ein Glow-Filter auf das Endergebnis gelegt wird.

### Phase 4: Stochastisches Korn / Farbwolken

- Deterministischer Seed pro Frame und Version.
- Blue-Noise-/Poisson-Punktverteilung pro Tile.
- Entwicklungswahrscheinlichkeit aus lokaler Belichtung.
- Farbwolken-Akkumulation pro Schicht.
- Dichteberechnung und Negativbildung.

Abnahme: Korn verändert sich mit Belichtung und Schicht, ist in Schatten/Lichtern unterschiedlich und bei gleichem Seed reproduzierbar.

### Phase 5: Kamera und RAW

- AVFoundation-Kamera mit Vorschau.
- Tap-to-focus/meter, Lock, EV.
- RAW/ProRAW-Aufnahme, falls unterstützt.
- Manueller ISO-/Shutter-Modus, falls unterstützt.
- Aufgenommene Frames direkt in Queue legen.

Abnahme: Foto kann aufgenommen, entwickelt und exportiert werden, ohne die App zu verlassen.

### Phase 6: Queue, Thermal, Resume

- Persistierte Job-Queue.
- Fortschritt, Restzeit, Pause, Resume, Cancel, Fast Develop.
- Thermal-State-Anzeige und Statistik.
- Fortsetzung nach App-Neustart.

Abnahme: Drei Frames können in die Queue gelegt werden; nach Schließen und Öffnen der App wird die Entwicklung korrekt fortgesetzt.

### Phase 7: Grain Microscope

- Photo/Grain-Umschaltung.
- Pinch/Pan bis mindestens 500×.
- Partikel-Rendering aus Simulationsdaten oder deterministischer Regeneration.
- Layer-Filter, Negativ, Maßstab, Full-Frame-Miniatur.
- Top/Side/3D/Orbit als einfache Ansichten.

Abnahme: Beim Zoomen in eine Neonfläche werden RGB-Farbwolken sichtbar; Layer-Filter und Negativansicht funktionieren.

### Phase 8: Polish und Export

- Analoge dunkle UI verfeinern.
- Exposure & Scan mit neuer Entwicklungsversion.
- JPEG-, TIFF- und RAW-Export.
- Teilen über iOS Share Sheet.
- Datenschutz- und Hilfe-Texte.
- App-Icon und Launch Screen.

Abnahme: Vollständiger Ablauf von Aufnahme/Import bis Export ist stabil und verständlich.

## Tests

Unit-Tests:

- Sensitivitätsmatrix transformiert bekannte RGB-Werte korrekt.
- Charakteristische Kurve ist monoton und begrenzt.
- Halation-PSF ist normiert und farbabhängig.
- Gleicher Seed erzeugt gleiche Partikelverteilung.
- Höhere Belichtung erhöht Entwicklungswahrscheinlichkeit.
- Negativ- und Scan-Inversion sind konsistent.
- Queue-Zustände überleben Serialisierung/Deserialisierung.

Bildtests:

- Testbild mit schwarzem Hintergrund und weißem Punkt: Halation muss sichtbar sein.
- Graukeil: Korn/Dichte müssen von Schatten zu Lichtern plausibel variieren.
- Farbtafel: Tungsten-Stock muss warme Lichter und kühlere Schatten erzeugen.
- Impossible-Stock muss blaue Halation erzeugen.
- Schwarzweiß-Stock darf keine Farbreste zeigen.

Manuelle Tests:

- Nachtfoto mit Neon.
- Tageslichtfoto.
- Porträt mit Fensterlicht.
- Überbelichtete Lampe.
- Unterbelichteter Innenraum.
- Großes ProRAW importieren.
- Queue mit mehreren Frames, App schließen, wieder öffnen.
- Thermal-State während langer Entwicklung beobachten.

## Akzeptanzkriterien für Version 1

- Nutzer kann ein RAW/DNG importieren oder mit der Kamera aufnehmen.
- Mindestens ein Farbfilmstock und ein Schwarzweißstock sind verfügbar.
- Entwicklung läuft lokal und zeigt Fortschritt/Queue.
- Ergebnis zeigt Halation und Korn als Folge der Simulation, nicht als Overlay.
- Grain Microscope zeigt RGB-Farbwolken bei starkem Zoom.
- Export als JPEG funktioniert; Original bleibt erhalten.
- App stürzt bei Unterbrechung der Entwicklung nicht ab und kann Jobs fortsetzen.
- Keine Netzwerkzugriffe für Bildverarbeitung.

## Offene Entscheidungen

Vor dem Bauen klären oder mit sinnvollen Defaults starten:

- Eigener App-Name und visuelle Identität.
- Nur iPhone oder auch iPad/Mac Catalyst.
- Mindest-iOS-Version.
- Ob Pro-Monetarisierung in Version 1 enthalten ist.
- Ob Kamera oder Import der erste Schwerpunkt ist.
- Maximale Arbeitsauflösung für Entwicklung.
- Ob Grain-Daten gespeichert oder deterministisch regeneriert werden.
- Wie stark die Simulation physikalisch korrekt vs. visuell überzeugend sein muss.

Empfohlener Default: iPhone-only, iOS 18+, Import zuerst, dann Kamera, ein kostenloser Farbstock plus Schwarzweiß, keine Monetarisierung im ersten Prototyp.

## Start-Prompt für Claude

```text
Lies diese Spezifikation vollständig. Baue daraus eine native iOS-App in Swift/SwiftUI ohne externe Dependencies. Beginne mit Phase 1 und Phase 2: Projektgerüst, Import von JPEG/DNG/ProRAW, Leuchttisch, Frame-Detail, einfache lineare Bildpipeline mit Filmstock-Parametern, Negativ- und Scan-Stufe sowie JPEG-Export. Lege die Architektur so an, dass Halation, stochastische Farbwolken, Queue und Grain Microscope später ohne Rewrite ergänzt werden können. Erkläre vor dem Code kurz deine Dateistruktur und die wichtigsten Näherungen. Schreibe dann den Code vollständig und lauffähig, inklusive Tests für die mathematischen Kernfunktionen.
```

## Quellen und Hinweise

- Referenzvideo: https://www.instagram.com/reel/Dg8aufiKHxl/
- App Store der Referenz: https://apps.apple.com/us/app/aaronfilm/id6834455803
- PetaPixel-Artikel zur Referenz: https://petapixel.com/2026/12/15/this-film-loving-iphone-camera-app-simulates-14-7-billion-silver-halide-crystals/

Die technischen Details der Referenz-App sind nicht öffentlich vollständig dokumentiert. Alle Pipeline-Schritte in diesem Dokument sind daher eine eigene, physikalisch motivierte Rekonstruktion des gezeigten Konzepts, keine Behauptung über den internen Code der Referenz.

