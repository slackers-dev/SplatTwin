# Splattwin-App für iPhone und Mac

Zwei native Apps: Sie steuern die Aufnahme für den Gaussian Splat, machen das iPhone zur Kamera und
rechnen das Live-Tracking für die Bühne. Die Anforderungen von damals:
[`../project-documentation/notizen/app-anforderungen.md`](../project-documentation/notizen/app-anforderungen.md).

- **Splattwin Kamera** (iPhone): stellt die Kamera bereit, führt aus, was der Mac verlangt, zeigt gross
  an und sagt an, was zu tun ist. Rechnet nichts.
- **Splattwin** (Mac): koppelt die Handys, zeigt die Livebilder, stellt jede Kamera ein, führt durch die
  Aufnahme, holt die Dateien ab, startet die Pipeline, rechnet das Live-Tracking und sendet die Punkte an
  die Bühne.

Alles läuft lokal: kein Konto, kein Internetdienst, kein App Store, auch die Körpererkennung rechnet ohne
Internet. Im Browser laufen nur Bühne, Regie und Viewer (Entscheidung 0016).

## Bauen und starten

Voraussetzung: Xcode 26. Für Pipeline und Seiten den Projektordner einrichten (`make setup`, siehe
[`../README.md`](../README.md)): die App startet `uv run splattwin process` und `splattwin serve`.

**Modell der Körpererkennung (Pflicht):** `data/models/PoseLandmarksHeavy.mlpackage` im Projektordner,
einmal erzeugen mit [`scripts/mediapipe-coreml`](../scripts/mediapipe-coreml/README.md) oder von einem
anderen Mac kopieren. Ohne das Modell starten weder Aufnahme noch Tracking; die App zeigt, was fehlt.

```sh
cd app
open Splattwin.xcodeproj
```

- **Mac:** Schema «Splattwin» wählen, ▶. Oder im Terminal:
  `xcodebuild -project Splattwin.xcodeproj -scheme Splattwin -derivedDataPath build build`
  und danach `open "build/Build/Products/Debug/Splattwin.app"`.
- **iPhone:** Handy per Kabel anschliessen, entsperren, «Diesem Computer vertrauen». Einmalig am Handy
  unter Einstellungen › Datenschutz & Sicherheit den Entwicklermodus einschalten. In Xcode das Schema
  «SplattwinKamera» und das Handy als Ziel wählen, ▶. Beim ersten Start am Handy Kamera und lokales Netz
  erlauben.

Auf einem anderen Rechner als dem von Benjamin: in `Local.xcconfig` das eigene Entwicklerteam und einen
eigenen Präfix eintragen. Nach dem Hinzufügen oder Löschen von Quelldateien `xcodegen generate` ausführen
(`brew install xcodegen`); das Projekt wird aus `project.yml` erzeugt.

## Benutzen

1. Am iPhone «Splattwin Kamera» öffnen. Oben rechts steht ein sechsstelliger Kopplungscode.
2. Am Mac «Splattwin» öffnen. Unter **Kameras** erscheint das Handy unter «Geräte im Netz»: Code
   eintragen, «Koppeln». Der Mac merkt sich den Code und verbindet beim nächsten Mal von selbst.
3. Kamera anklicken: rechts lassen sich Linse, Auflösung, Belichtung, Fokus, Weissabgleich und das
   Livebild einstellen. Doppelklick zeigt das Bild gross.
4. **Aufnahme:** Steht die Kamera an ihrem Platz, «Einrichten und sperren» drücken: Belichtung, Fokus und
   Weissabgleich pendeln sich ein und werden festgehalten. Im Bild prüfen, ob Helligkeit und Farben stimmen.
   Bei «Ansage» wählen, ob Mac, Handy oder beide sprechen, und mit «Testen» ausprobieren.
   Dann Name und Körpergrösse eintragen, «Aufnahme starten», den Ansagen folgen. **Körper:** aus dem Bild
   gehen, hineinkommen und zur Kamera A schauen, eine zügige, gleichmässige Drehung (etwa 20 s, Arme ruhig), danach 20 Sekunden frei bewegen.
   **Gesicht** (eigene Aufnahme, Umschalter oben): nah an die Kamera setzen, Kopf geführt zur einen Seite,
   zur anderen und zurück. Beim Start stellt die App die Handys selbst auf Hauptkamera, 4K und hochkant
   und sperrt Belichtung und Farben. Danach holt der Mac die Dateien und zeigt «Splat rechnen».
5. **Aufnahmen:** Pipeline starten, Fortschritt und Qualitätsbericht ansehen, Splat im Browser öffnen,
   `splat.ply`, `splat.json` und `rig.json` exportieren.
6. **Tracking:** live in der App, siehe [Live-Tracking in der App](#live-tracking-in-der-app).

Ohne Handy lässt sich alles mit «Hinzufügen › Videodatei als Kamera» oder «Testbild» ausprobieren.

**Per USB-Kabel statt WLAN:** iPhone mit dem Kabel an den Mac hängen (einmal «Vertrauen» bestätigen),
die App auf dem iPhone offen lassen. Der Mac findet das Handy über den USB-Dienst von macOS (usbmuxd) und
wechselt von selbst auf das Kabel. Die Kachel zeigt dann «· Kabel». Kabel abziehen: zurück ins WLAN.
Die Verbindung ist gleich verschlüsselt und steuert die Kamera gleich wie im WLAN, nur ohne Router dazwischen.
Auf dem Handy wartet die App dafür auf den Anschlüssen 48931 (Verbindung) und 48930 (Name), nur lokal
erreichbar (`USBLink.swift`).

## Live-Tracking in der App

Seit Entscheidung 0012 laufen Erkennung und Tracking in der Mac-App; Chrome zeigt nur noch die Bühne
(`live.html`). Ablauf pro Bild: Livebild (JPEG mit Aufnahmezeit auf der Mac-Uhr) → eine Erkennung pro
Kamera, parallel (`CameraPoseDetector`) → `LiveTracker` auf einer eigenen seriellen Warteschlange
(`LiveTrackingSession`) → Livebild Version 2 per WebSocket `/ws/send` an den Server (`LiveSender`). Die
Körpererkennung der Aufnahme benutzt denselben Detektor und pausiert, solange das Tracking läuft.

Bedienen, unter **Tracking**:

1. Kamera wählen (Webcam des Macs oder ein gekoppeltes Handy). Ein Kamerawechsel während des Trackings
   verbindet neu und beginnt die Erkennung von vorn.
2. «Tracking starten». Das Livebild zeigt die erkannten Punkte; unter «Status» stehen Bilder pro
   Sekunde, Rechenzeit, woher der Körper kommt und ob die Bühne verbunden ist (mit Anzahl Zuschauer).
3. «Bühne öffnen» öffnet `live.html` im Standardbrowser. Unter «Bühne» Platz A oder B, Name und Lauf
   (Splat aus `data/runs`, leer = Roboter) wählen und «An die Bühne senden» einschalten. Der Server wird
   bei Bedarf gestartet. Der Name wird getrimmt und auf 24 Zeichen gekürzt. Zur Wahl stehen nur Ordner,
   deren Name der Server annimmt (Buchstaben, Ziffern, `_`, `-`, höchstens 60 Zeichen). Unter «Aufnahmen»
   setzt «Als Avatar verwenden» den Lauf und wechselt ins Tracking.
   **Server auf einem anderen Rechner** (zweiter Presenter): bei «Server» die Presenter-Adresse eintragen
   (z. B. `present.splattwin.<domain>`, ohne `http` gilt HTTPS; im selben WLAN
   `http://present.<adresse>:8931`) und das Passwort des Platzes. Die App meldet sich an, sendet auf diesem
   Platz und startet keinen eigenen Server. Das Passwort wird nicht gespeichert. Der Lauf wird von Hand
   eingetragen und muss auf dem Rechner des Servers liegen. Leeres Feld = dieser Rechner.
4. **Kameradaten:** Die Handys liefern Brennweite und Bildmitte selbst. «Schachbrett …» misst zusätzlich
   die Verzeichnung über den Server auf diesem Rechner (`/api/chessboard`, `/api/calibrate`, auch wenn die
   Bühne woanders läuft): die Kamera filmt das Brett im Fenster (oder ein ausgedrucktes mit 10 × 7 Feldern)
   aus 20 verschiedenen Lagen. Das Ergebnis gilt pro
   Kamera und Seitenverhältnis und wird gespeichert.
5. «Position zurücksetzen»: die aktuelle Stelle wird die Mitte der Bühne, die aktuelle Hüfthöhe das Stehen.

**Körpererkennung:** Den Körper rechnet das Landmarkenmodell von MediaPipe auf einem Ausschnitt, der der
Person folgt (33 Punkte mit Füssen, Weltpunkte in jedem Bild; Entscheidung 0013). Apple Vision sucht die
Person nur, wenn sie verloren ist, und erkennt Hände und Gesicht. Apple Vision als ganze Körpererkennung
gibt es nicht mehr (verworfen mit Entscheidung 0016: 19 Punkte, keine Füsse, langsame Weltpunkte).

**Körperregeln** (immer an, Entscheidung 0014): Sprünge einzelner Gelenke werden verworfen, vertauschte
Arme und Beine zurückgetauscht, Knochen behalten ihre Länge, und Gelenke und Kopf bleiben in ihrem
Bewegungsbereich. Die Knochenlängen kommen vom Avatar, der unter «Lauf» gewählt ist (`rig.json`). Ohne
Avatar (Roboter) misst die App sie an der Person. Unter «Status» steht, wie oft jede Regel pro Sekunde
eingreift.

**Menschliche Posen (Prior)** (Einstellungen, Entscheidung 0015): Ein aus der CMU-Bewegungsdatenbank
gelerntes Modell ergänzt verdeckte oder unsichere Glieder aus dem Rest des Körpers und holt einzelne
unmögliche Glieder zurück. Höher heisst natürlicher, aber träger bei ungewöhnlichen Posen. Die App für
den Gebrauch als Release bauen, in Debug rechnet der Prior etwa 20 ms statt 0,1 ms:
`xcodebuild -project Splattwin.xcodeproj -scheme Splattwin -configuration Release -derivedDataPath build build`.

**Körper von GVHMR, Finger von WiLoR (Pod)** (Einstellungen, «Körper», Entscheidungen 0017, 0020, 0021):
Statt MediaPipe rechnet GVHMR den Körper auf dem Pod, genauer und ruhiger, aber um die Verzögerung später
(Standard 10 Bilder, etwa 330 ms, dazu Netzwerk). Die App schickt pro Bild einen Ausschnitt der Person
und beider Hände (`GvhmrClient`), hält das Bild zurück, bis der Körper dieses Bildes zurückkommt, und setzt
ihn mit Händen, Gesicht und Position aus der eigenen Erkennung zusammen (`LiveTrackingSession.pushRemote`).
Zurück kommen neben den Punkten die Gelenkwinkel von SMPL-X und, wenn WiLoR auf dem Pod läuft, die
Fingerwinkel von MANO. Sie gehen im Livebild mit (`rot`, `handRot`), und die Bühne dreht die Knochen damit
direkt. Kommt 1 s nichts vom Pod (Einlauf, Verbindung weg), nimmt die App wieder MediaPipe ohne
Verzögerung. Unter «Status» steht, woher der Körper gerade kommt. Vorher Server und Tunnel starten
(`scripts/pod-do/README.md`, Abschnitt «GVHMR live»); leeres Feld «Server» heisst `ws://127.0.0.1:8765`.
Test ohne Kamera: `SPLATTWIN_GVHMR_TEST=1 swift test --filter GvhmrLiveTests` in `Kit`.

**Kameras beim Start des Trackings:** iPhones gehen auf Ultraweitwinkel 0,5×, die Mac-Kamera auf 4:3
(1760 × 1328, mehr Bildhöhe als 16:9), das Livebild auf 960 Pixel. So passt der ganze Körper ins Bild.

Einstellungen (Filter, Glättung, Finger, Gesicht, Hüfthöhe, nur Oberkörper, im Raum bewegen, spiegeln)
werden gemerkt (UserDefaults, Schlüssel `tracking.*`).
Code: `Kit/Sources/SplattwinKit/Tracking/` (Tracker, Sitzung, Ablage, Schachbrett), `Mac/TrackingModel.swift`
und `Mac/TrackingView.swift`. Während einer Aufnahme lässt sich das Tracking nicht starten und umgekehrt.

### Versuche: zweite Kamera und EasyMocap

Nicht Teil des gezeigten Wegs, siehe
[`../project-documentation/versuche.md`](../project-documentation/versuche.md). In der App stehen beide
unter «Tracking» im zugeklappten Kasten «Versuche: zweite Kamera, EasyMocap».

**Zweite Kamera (Stereo):** Im Kasten eine Kamera B wählen (wählt man als Kamera die, die gerade B ist,
fällt B weg). Abstand der Kameras mit dem Messband eintragen, «Stereo kalibrieren (12 s)» drücken und sich
12 Sekunden bewegen, sodass beide Kameras die Person ganz sehen. Der Tracker trianguliert dann die Gelenke
aus beiden Bildern. Die Kalibrierung wird gespeichert und beim nächsten Start wieder verwendet, solange
dieselben Kameras mit denselben Kameradaten (Linse, Format, Ausrichtung) dastehen; sonst meldet die App,
dass neu kalibriert werden muss. Unter «Status» steht dann der Modus (Stereo oder eine Kamera) und wie viel
älter Bild B ist.

**Körper von EasyMocap** (Entscheidung 0019): Mit Kamera B und
Stereo-Kalibrierung passt ein Server auf diesem Mac das Körpermodell SMPL an die Punkte beider Kameras an,
etwa 10 ms pro Bild, mit 3 Bildern (100 ms) Verzögerung. Die App rechnet B auf die Aufnahmezeit von A um
(`LiveTrackingSession.easymocapRequest`) und setzt den Körper wie bei GVHMR zusammen (`pushRemote`). Ohne
Kalibrierung oder ohne Bilder von B bleibt sie bei MediaPipe, der Grund steht unter «Status». Einmal
`make easymocap-setup`; bei leerem Feld «Server» startet die App `scripts/easymocap-live/server.py` selbst.
Test ohne Kamera (Server läuft, Daten aus `scripts/easymocap-live/fixture.py`):
`SPLATTWIN_EASYMOCAP_TEST=1 swift test --filter EasymocapLiveTests` in `Kit`.

## Aufbau

```
app/
  Kit/        Gemeinsamer Code (Swift-Paket) für beide Apps, mit Tests
    Models.swift        Einstellungen, Zustand, Nachrichten
    Wire.swift          Pakete auf der Leitung, Verschlüsselung, Uhrenabgleich
    CameraSource.swift  Kamera: Linse wählen, alles Automatische sperren, Kameradaten pro Bild
    Frames.swift        Livebild als JPEG, Aufnahme als HEVC, Testbild, Videodatei als Kamera
    CameraNode.swift    Kameraseite: Befehle ausführen, senden, aufnehmen, Dateien herausgeben
    RemoteCamera.swift  Mac-Seite: Geräte finden, verbinden, fernsteuern, Dateien abholen
    USBLink.swift       Verbindung über das Kabel
    Flow.swift          Geführter Ablauf als Zustandsmaschine
    CaptureStore.swift  Metadatei, Ablage, Pipeline starten, Qualitätsbericht
    Detection/          Erkennung pro Kamera (MediaPipe als CoreML, Vision für Hände und Gesicht),
                        Beobachtung für die geführte Aufnahme
    Tracking/           Tracker, Filter, Körperregeln, Prior, Live-Sitzung, Ablage (und Stereo, ein Versuch)
    Live/               Livebild Version 2, Sender an den Server (/ws/send) mit Presenter-Login,
                        Körper vom Server (GVHMR, als Versuch EasyMocap), Gelenk- und Fingerwinkel
  iOS/        iPhone-App
  Mac/        Mac-App
    SplattwinApp.swift    Fenster und Seitenleiste
    AppModel.swift        Zustand der App, Körpererkennung der Aufnahme an- und abhängen
    AppModel+Cameras      Kameras hinzufügen, einstellen, Aufbauten
    AppModel+Capture      Aufnahme: einrichten, Ablauf, Ansagen, Dateien holen
    AppModel+Library      Aufnahmen, Pipeline, Export
    AppModel+Launch       Startargumente für Tests ohne Kamera
    LocalServer.swift     startet und beendet «splattwin serve» auf diesem Rechner
    CapturePose.swift     Körpererkennung der Aufnahme: ein Detektor pro Kamera
    TrackingModel.swift   Zustand des Live-Trackings
    *View.swift           die vier Seiten: Kameras, Aufnahme, Aufnahmen, Tracking
```

Der Tracker ist aus dem TypeScript des früheren Browser-Prototyps portiert (Git-Tag `browser-prototyp`).
Die Brücke zum Browser (`WebBridge`, Port 8932) und die Webansicht `pose.html` gibt es nicht mehr.

**Verbindung.** Das Handy bietet im lokalen Netz einen Dienst an (Bonjour, `_splattwin._tcp`), der Mac
findet ihn. Die Verbindung ist mit TLS verschlüsselt; der Schlüssel entsteht aus dem Kopplungscode. Ohne
Code kommt keine Verbindung zustande. Livebild und Steuerung teilen sich eine Verbindung, Dateien
laufen über eine zweite, damit das Livebild beim Übertragen nicht stockt.

**Livebild.** Jedes Bild ist ein eigenes JPEG mit Aufnahmezeit, Bildnummer und Kameradaten. Kommt die
Leitung nicht nach, werden Bilder verworfen statt gestaut, damit die Verzögerung nicht wächst. JPEG statt
eines Videocodecs, weil ein verlorenes Bild so keine Folgen für die nächsten hat und jedes Bild für sich
lesbar ist. Preis: etwa 15 bis 25 Mbit/s bei 1280 Pixeln und 30 Bildern.

**Uhren.** Der Mac misst wie bei NTP laufend den Abstand zur Uhr jedes Geräts und nimmt die Messung mit
der kürzesten Laufzeit. Damit starten alle Kameras auf dasselbe Signal, und jedes Livebild und jedes
aufgenommene Bild hat eine Zeit auf der Uhr des Macs.

**Aufnahme.** Auf dem Gerät als HEVC mit etwa 60 Mbit/s bei 4K, Rec. 709, ohne Ton. Daneben eine Datei
`<name>_<kamera>.frames.json` mit der Zeit jedes Bildes, den Kameradaten pro Bild, allen Einstellungen
und der Schwerkraftrichtung. Auf dem Mac landet alles in `data/captures/`, die Metadatei
`<name>.json` folgt dem Vertrag `contracts/capture.schema.json` und hat zusätzlich einen Teil `app`.

**Körpererkennung der Aufnahme.** Dieselbe native Erkennung wie im Tracking (`CameraPoseDetector`);
`PoseObservation(frame:)` leitet daraus ab, ob die Person da ist, gut im Bild steht und wohin sie schaut,
und der Ablauf zählt damit die Drehung. Sie rechnet nur, solange die Seite «Aufnahme» offen ist oder eine
Aufnahme läuft. Die Person sollte im Livebild etwa 300 Pixel hoch sein; steht sie weit weg, unter
«Kameras» die längere Seite des Livebilds grösser stellen. Bis Entscheidung 0016 lief dafür MediaPipe in
einer unsichtbaren Webansicht (verworfen: zweite Erkennung neben der nativen, Brücke, Internet beim
Start). Apples eigene Körpererkennung zählte am Video `scan-2101` 0° statt 355° und wurde schon früher
verworfen.

## Tests

```sh
cd app/Kit && swift test
```

Rund 200 Tests: Pakete, Uhrenabgleich, Kopplung mit falschem Code, Livebild, Aufnahme und
Dateiübertragung über die echte verschlüsselte Verbindung (Kameraseite und Mac-Seite im selben Prozess),
Wiederverbinden, der geführte Ablauf mit nachgestellten Beobachtungen, Metadatei, Qualitätsbericht;
Filter, Stereo und Tracker gegen eingefrorene Zahlen des Browser-Prototyps
(`Kit/Tests/fixtures-gen/README.md`), Erkennung, gezählte Drehung, Körperregeln und Prior auf Testvideos.
Tests mit Videos oder dem Modell werden übersprungen, wenn die Dateien fehlen.

Der Presenter-Login gegen einen echten Server läuft nur auf Wunsch:

```sh
SPLATTWIN_PW_B=geheim uv run splattwin serve 8941 &     # im Projektordner
cd app/Kit && SPLATTWIN_PRESENTER_TEST=1 swift test --filter testPresenterLoginThroughRunningServer
```

Ganzer Durchlauf der Mac-App ohne Kamera, mit einem Video als Kamera:

```sh
build/Build/Products/Debug/Splattwin.app/Contents/MacOS/Splattwin \
  --video <video einer Drehung> --auto --stumm --name apptest
```

Schalter: `--video <Datei>` (Video als Kamera), `--testbild`, `--mac-kamera` (Kamera des Macs gleich
hinzufügen, wie der Knopf unter «Kameras»), `--auto` (Aufnahme von selbst starten und
danach beenden), `--stumm` (keine Ansagen), `--name <Name>`, `--ohne-bewegung` (ohne den freien Teil),
`--nur-gesicht`, `--pose-log <Datei>` (jede Beobachtung von Kamera A in eine Datei).

## Avatar als Modell (z. B. Avaturn)

Ein Modell mit Mixamo-Skelett (Knochen `Hips`, `Spine`, `LeftArm`, … wie bei Avaturn oder Mixamo) als
`data/runs/<name>/avatar.glb` ablegen. Der Ordner erscheint in der App unter Tracking, «Lauf». Wählt man
ihn, steht auf der Bühne dieses Modell statt Roboter oder Splat und bewegt sich mit demselben Retargeting
(`web/src/avatar/presenter.ts`). Exporte von Avaturn ohne Outfit haben nur Kopf, Arme und Füsse: Der
Körper ist dort ausgeschnitten, wo sonst Kleider sitzen.
