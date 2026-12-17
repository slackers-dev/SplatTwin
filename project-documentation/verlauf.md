# Verlauf

Neueste Einträge oben. Pro Eintrag: Datum, was passiert ist, Links.

## 17.12.2026: Präsentation gehalten, Repo für die Abgabe aufgeräumt

- Gezeigt haben wir: Avatare mit Brush, LHM++, ExAvatar und Avaturn, Tracking mit MediaPipe, GVHMR und
  WiLoR über eine Kamera, die Bühne im Browser. Die zweite Kamera und EasyMocap kamen nicht vor.
- Das README erzählt jetzt diesen Weg. Alles andere steht in [`versuche.md`](versuche.md): was es war,
  warum es nicht geblieben ist, wo man es findet.
- `docs/` beschreibt nur noch den heutigen Stand. Ältere Notizen und Pläne liegen in [`notizen/`](notizen/).
- Die zweite Kamera (Stereo-Kalibrierung, Triangulation, EKF) und EasyMocap sind aus dem Code entfernt:
  App, Tests, Vertrag `easymocap-stream`, `scripts/easymocap-live` und `scripts/vergleich-3kam`. Der Tracker
  rechnet mit einer Kamera dieselben Zahlen wie vorher (Vergleich mit den eingefrorenen Werten des
  Browser-Prototyps). Der letzte Stand mit beiden liegt im Git-Tag `versuche-stereo-easymocap`.
- Lokales `main` und GitHub waren auseinandergelaufen (lokal das Bühnenvideo, auf GitHub EasyMocap) und
  sind auf dem Branch `chore/abgabe-aufraeumen` zusammengeführt.

## 16.12.2026: Füsse rutschen nicht mehr

- Im Bühnenvideo glitten die Füsse hin und her, vor allem bei Beni: Die Hüfte stand still, die Beine
  folgten der rauschenden Messung. Jetzt bleibt ein aufgesetzter Fuss stehen, die Beine knicken per IK
  dorthin, nur echte Schritte gehen mit (`core/foot-plant.ts`). Weg der Füsse am Boden über 33 s: Beni
  14 und 11 m auf 5 und 5 m (er geht selbst 3,8 m), Kevin 7 und 7 m auf 1 und 1 m.
- Benis GVHMR-Aufnahme hatte die Hüfte das ganze Video 14 cm zu tief. `rendern --zuruecksetzen-b 16` holt
  «Position zurücksetzen» nach, ohne Pod. Neue Bühnenvideos mit Benis Avatar von Avaturn und von LHM++.
- Vergleich der Finger auf der Bühne (`--finger-a punkte|mano`, `--ansicht haende`): Handpunkte von Apple
  Vision gegen MANO-Winkel von WiLoR, aus derselben Live-Aufnahme. Mit MANO sind die Hände offen und
  locker, mit den Punkten oft steif. Neue Folie «Finger: Punkte gegen MANO-Winkel».

## 15.12.2026: Avatar steht still, Bühnenvideo synchron

- Die Bühne hält den Standort eines Presenters ruhig (`core/root-hold.ts`): Die Position aus der Kamera
  zittert vor allem in der Tiefe, die Avatare wankten vor und zurück, obwohl die Personen still standen.
  Beim Stehen schwankte der Standort im Mittel um 1 bis 8 cm, jetzt um 0 cm; echte Schritte gehen weiter mit.
- Bühnenvideo: `messen` bestimmt die Verzögerung Kamera bis Bühne aus den Armbewegungen (Beni 1,0 s,
  Kevin 0,9 s mit GVHMR), das Handyvideo daneben läuft um so viel später. Neue Ansicht `nah` als Standard.

## 15.12.2026: Vergleichsvideo mit einer Kamera, EasyMocap live mit einer Kamera

- Zwei Kameras fallen aus dem Umfang des Projekts. Der Vergleich läuft darum mit einer Kamera auf derselben
  echten Aufnahme: MediaPipe, GVHMR (Pod, live 0,53 s später), EasyMocap offline (lokal gerechnet) und neu
  EasyMocap live (`scripts/easymocap-live/livefit_mono.py`, gleitendes Fenster wie mono-smpl, SPIN pro Bild).
- Video mit Ansicht von vorne und von der Seite, Teil «wie live» und Vor- und Nachteilen:
  `scripts/gvhmr-stream/varianten_video.py`, Ergebnis `data/vergleich/varianten.mp4`.
- Tiefe zittert (mm/Bild²): MediaPipe 13,6, GVHMR 3,2, EasyMocap offline 1,7, EasyMocap live 4,5. Knie im
  Mittel bei allen 29 bis 31° gebeugt. EasyMocap live etwa 0,14 s später, auf dem Mac ohne Pod.
- EasyMocap live mit einer Kamera ist nur simuliert, noch nicht in Server und App.
- Video umgebaut: Live-Varianten (MediaPipe, GVHMR live, EasyMocap live) über dem Kamerabild und von vorne
  und von der Seite, darunter GVHMR offline und EasyMocap offline als Bestwert. Live kostet wenig: GVHMR live
  15 mm neben GVHMR offline, EasyMocap live 34 mm neben EasyMocap offline. Die beiden Offline-Ergebnisse liegen
  aber 10 cm auseinander (Schultern bis Knöchel, relativ zur Hüfte): Mit einer Kamera bleibt offen, welches stimmt.
- Video in einer Reihe: Kamerabild mit den Live-Varianten, daneben Live von der Seite, rechts GVHMR offline und
  EasyMocap offline als 3D-Figuren (SMPL-Netz), um die der Blick kreist. GVHMR sass im Bild 13 cm zu tief: SMPL-X
  dreht um sein eigenes Becken, das anders liegt als das von SMPL. Jetzt wird das Becken von SMPL-X verwendet.
- Danach nochmals umgebaut: drei gleich grosse Felder, alle Varianten auf demselben Bild ohne Verzögerung.
  Die Seitenansicht hat den Massstab des Kamerabilds, die Offline-Figuren liegen halbtransparent über dem Video.

## 15.12.2026: Vergleich mit drei Kameras vorbereitet

- `scripts/vergleich-3kam`: misst MediaPipe (eine und zwei Kameras), EasyMocap (zwei Kameras) und GVHMR
  (eine Kamera) an einer echten Aufnahme. Kamera C rechnet bei keinem Verfahren mit und dient als Prüfstein:
  Fehler in der Sicht von C, dazu 3D, Knie- und Ellbogenwinkel, Rumpf, Zittern und Rechenzeit.
- Zeitabgleich über einen Klatscher, Kalibrierung mit einem ChArUco-Brett. Linse und Lage von B und C werden
  an einer Punktwolke aus A gemeinsam angepasst (bei gerenderten Brettern 7 mm statt 70 mm daneben).
- Geprüft mit künstlichen Daten. Die echte Aufnahme fehlt noch, die Anleitung steht in der README.

## 14.12.2026: Bühnenvideo aus Handyvideos

- [`scripts/buehne-video`](../scripts/buehne-video/README.md): Ein Handyvideo läuft als Kamera durch die
  App-Logik (Test `BuehneAufnahme`), die Livebilder gehen unverändert auf die Bühne, die Bild für Bild
  gefilmt wird. Für die Präsentation ohne Live-Verbindung, mit Beni auf Platz A und Kevin auf Platz B.
- Erster Durchgang nur mit MediaPipe, ohne Pod: 30 Bilder pro Sekunde, Erkennung 25 bis 28 ms pro Bild.
  Kevins Avatar (Avaturn) steht als Lauf `kevin-avaturn` mit `avatar.glb`; Gelenk- und Fingerwinkel
  bewegen ihn wie den Roboter. Zuschauer im Netz dürfen `avatar.glb` jetzt auch laden.

## 14.12.2026: Finger live über den GVHMR-Server

- Die App schickt jedes zweite Bild beide Hände als Ausschnitt mit, der GVHMR-Server rechnet sie mit WiLoR
  in einem eigenen Prozess und schickt die Fingerwinkel mit dem Körper zurück
  ([Entscheidung 0021](entscheidungen/0021-finger-mit-wilor.md)).
- Testvideo über den Pod: 530 ms von Bild bis Antwort (ohne Finger 515 ms), 94 % der Bilder beantwortet.
  Die Grenze war der Upload zum Pod (0,9 MB/s), nicht die GPU.

## 14.12.2026: Finger als MANO-Winkel aus WiLoR

- [Entscheidung 0021](entscheidungen/0021-finger-mit-wilor.md): Die Finger nehmen denselben Weg wie die
  Körperwinkel. WiLoR schätzt die MANO-Winkel, die App schickt sie im Livebild mit (`handRot`).
- Offline über das Testvideo: 820 von 900 Bildern mit Hand, 62 ms pro Bild auf einer RTX 4090. Im
  Vergleichsvideo sehen die Hände natürlicher aus als mit den Punkten von MediaPipe. Live noch offen.
- Ohne Detektor, mit Hand-Ausschnitten aus den Körperpunkten wie live: 31 ms pro Bild statt 62 ms, und die
  Seite der Hand stimmt auch von hinten.

## 14.12.2026: Gelenkwinkel von GVHMR direkt auf den Avatar

- [Entscheidung 0020](entscheidungen/0020-gelenkwinkel-von-gvhmr.md): Die App nimmt von GVHMR jetzt auch die
  SMPL-X-Winkel und schickt sie im Livebild mit (`rot`). Die Bühne dreht die Knochen damit direkt, auch um
  die Längsachse. Vorher gingen die Winkel verloren, weil nur Punkte ankamen.
- Offline mit `data/gvhmr/beni`: Die Drehung von Unterarm, Hand, Becken und Fuss wich vorher im Mittel 11°
  bis 33° von GVHMR ab, jetzt 0°. Das gilt auch für den LHM-Avatar in A-Pose, den Roboter und Avaturn.
- Vergleich auf der Bühne mit `live.html?winkel=0`. Offen: Test mit Kamera, Pod und Bühne.

## 04.12.2026: Körper live mit EasyMocap aus zwei Kameras

- [Entscheidung 0019](entscheidungen/0019-easymocap-live-zwei-kameras.md): dritte Wahl «Körper» in der
  Mac-App. Ein Server auf dem Mac (`scripts/easymocap-live`) passt SMPL an die triangulierten Punkte beider
  Kameras an, im gleitenden Fenster mit 3 Bildern Verzögerung. Ausgangspunkt war Kevins Versuch mit
  EasyMocap offline und einer Kamera (Branch `feat/avaturn-easymocap`).
- Eigenes Gauss-Newton statt LBFGS, gleiche Terme und Gewichte: 10 ms statt 91 ms pro Bild.
- Synthetisch (Bewegung aus GVHMR, zwei virtuelle Kameras, 5 px Rauschen): 19 mm statt 45 mm nur
  trianguliert, Zittern 7 statt 117 mm/Bild². Ganzer Weg der App mit Server: 297 von 300 Posen.
- Noch nicht mit echten Kameras getestet.

## 04.12.2026: Avatare von Avaturn auf der Bühne

- Modelle mit Mixamo-Skelett als `data/runs/<name>/avatar.glb`: Die Bühne stellt sie statt Roboter oder
  Splat auf den Platz und bewegt sie mit demselben Retargeting, die neutrale Hand inklusive.
- Drei Exporte von Avaturn geprüft (`avaturn-1` bis `-3`): 1 und 3 laufen, 2 ist ohne Outfit exportiert
  und zeigt nur Kopf, Arme und Füsse.

## 04.12.2026: Regeln für die Hände

- Hände kommen von Apple Vision nur in 2D. Neu: Tiefe der Finger aus ihrer gelernten Länge,
  Gelenkgrenzen und kein Durchdringen von Rumpf, Kopf und der anderen Hand (Entscheidung 0018).
- Prüfstand auf der Aufnahme von heute: Fingergelenke ausserhalb der Grenzen von 16 888 auf 668, Hand
  im Körper von 37 auf 2. Vergleichsvideo in `data/gvhmr/vergleich/haende.mp4`.
- Neutrale Hand als Grundhaltung: Die Hand folgt dem Unterarm, die Finger sind locker gekrümmt. Getrackte
  Finger nur auf Wunsch und nur bei sicherer Erkennung, dann 0 Gelenke ausserhalb der Grenzen.

## 04.12.2026: Nur das GVHMR-Netz mit den Punkten von MediaPipe

- Frage: Macht das kleine GVHMR-Netz (40.9 Mio. Parameter) die Posen von MediaPipe allein natürlicher,
  ohne die grossen Bildmodelle und damit ohne Pod? Aufgabe `gvhmr-lift`
  (`scripts/pod-do/gvhmr_lift_sim.py`), Ergebnis in `data/gvhmr/beni-lift/bericht_lift.md`.
- Gemessen gegen GVHMR offline, Fehler der Knochenrichtung (Ober- und Unterarm, Ober- und Unterschenkel)
  bei D = 10: Weltpunkte von MediaPipe roh 18.4° (p95 42°), Jitter 11 m/s², Knochenlängen schwanken um
  11 %. Netz mit MediaPipe-Punkten ohne Bildmerkmale 12.2° (p95 33°), Jitter 3.2. Netz mit
  MediaPipe-Punkten und HMR2-Merkmalen 3.9°, voll (ViTPose und HMR2) 2.1°.
- Ohne Bildmerkmale wird es ruhiger und hat feste Knochen, liegt aber weit hinter GVHMR mit HMR2. Die
  Merkmale tragen die meiste Genauigkeit, ViTPose kaum: MediaPipe-Punkte mit HMR2 sind fast so gut.
  Nullen als Merkmale sind deutlich besser als den Eingang wegzulassen (so wurde mit AMASS trainiert).
- Das Netz braucht auf der CPU des Pods 27 ms pro Fenster mit 8 Strängen (GPU 5.6 ms in fp32).
- Vorbehalt: Die Referenz ist GVHMR selbst, und MediaPipe misst Gelenke anders als SMPL-X. Verglichen
  wurden die rohen Weltpunkte, nicht die Ausgabe des Trackers mit Filter, Körperregeln und Prior.

## 04.12.2026: Körper live mit GVHMR auf dem Pod

- [Entscheidung 0017](entscheidungen/0017-gvhmr-live-ueber-den-pod.md): Die Mac-App schickt den
  Ausschnitt der Person an einen GVHMR-Server auf dem Pod (SSH-Tunnel, Vertrag `gvhmr-stream`) und setzt
  den Körper mit 10 Bildern Verzögerung mit Händen und Gesicht aus MediaPipe zusammen. Bühne und
  `live-frame` bleiben gleich.
- Server (`scripts/pod-do/gvhmr_server.py`, RTX A5000): 28.7 ms pro Bild, Verzögerung bis zur Antwort
  etwa 530 ms (Montréal). Abweichung zur Simulation: Gelenkwinkel 4.2°, Ausrichtung 2.3°. Dekodieren und
  SMPL-X für ein Bild laufen auf der CPU (unter 1 ms statt 14 ms auf der GPU).
- Mac-App: Wahl «Körper: MediaPipe | GVHMR (Pod)», Rückfall auf MediaPipe nach 1 s ohne Antwort. Test
  `GvhmrLiveTests` gegen den Pod: 500 von 598 Livebildern mit dem Körper von GVHMR.
- Offen: Test mit Kamera und Bühne, GPU und Region des Pods.

## 04.12.2026: GVHMR live simuliert

- [GVHMR](https://github.com/zju3dv/GVHMR) (SIGGRAPH Asia 2024) schätzt aus einem Video SMPL-X-Posen
  (nur Körper). Es rechnet offline, das Netz schaut aber nur etwa ±60 Bilder weit. Frage: Geht es live mit
  kurzer Verzögerung D? Neue poddo-Aufgabe `gvhmr` (siehe [`scripts/pod-do/README.md`](../scripts/pod-do/README.md)).
- Test mit `data/exavatar/beni/video.mp4` (60 s, RTX 4090), Abweichung vom vollen Offline-Ergebnis:
  D = 0: 25 mm, D = 5 (167 ms): 20 mm, D = 10 (333 ms): 18 mm, D = 15 (500 ms): 17 mm, D = 30: 14 mm.
  Ausrichtung des Körpers bei D = 10 im Mittel 3.3°. Die ersten etwa 2.5 s liegen bei allen D 10 bis 20 cm
  daneben (Einlaufzeit).
- Rechenzeit so wie im Repo: ViTPose 40 ms und HMR2-Merkmale 52 ms pro Bild, GVHMR mit Nachbearbeitung
  355 ms pro Fenster (offline 1.6 s für das ganze Video).
- Tempo-Messung (Aufgabe `gvhmr-tempo`, RTX 4090): Die Zeit ist fast nur Overhead. Ein voller Aufruf braucht
  460 ms CPU, aber nur 21 ms GPU. Davon IK 256 ms und Fusskontakte 45 ms (live nicht nötig), Netz 14.5 ms.
  Mit `torch.compile` (CUDA Graphs) und fp16: Netz 1.2 ms, ViTPose 3.4 ms, HMR2 7.4 ms pro Bild;
  für zwei Personen (Batch 2) 1.3, 5.4 und 9.6 ms. Zusammen mit Dekodieren (5 ms, noch nicht kompiliert)
  etwa 17 ms für eine und 21 ms für zwei Personen, also 30 fps in Reichweite. Noch nicht geprüft: ob
  die kompilierten fp16-Ergebnisse gleich genau sind wie fp32.
- OnlineHMR (CVPR 2026) als Alternative angesehen: nur SMPL, keine Lizenzdatei, laut Paper etwa 3 fps und
  ungenauer als GVHMR. Nicht weiter verfolgt.

## 03.12.2026: Aufgeräumt, ein Weg statt zwei

- Aufnahme und Live-Tracking laufen nur noch in der Mac-App, der Browser zeigt Bühne, Regie und Viewer.
  Begründung, Messungen und was offen ist: [Entscheidung 0016](entscheidungen/0016-ein-weg-statt-zwei.md).
- **Aufnahme:** Die Körpererkennung rechnet nativ statt in einer unsichtbaren Webansicht. Gezählte Drehung
  auf alten Aufnahmen wie damals im Browser (355°, −356°, 351° statt 355° am Videoende).
- **Entfernt:** `tracking.html`, `capture.html` samt Erkennung und Mathematik im Web, die Brücke der App
  zum Browser (Port 8932), `/api/capture`, Apple Vision als wählbare Körpererkennung. Der letzte Stand des
  Prototyps liegt im Git-Tag `browser-prototyp`.
- **Neu:** Im Tracking lässt sich die Adresse des Servers eintragen; mit dem Passwort des Platzes meldet
  sich die App als Presenter an. So trackt der zweite Presenter von seinem eigenen Mac.
- **App aufgeteilt:** `AppModel.swift` nach Themen, der Server auf diesem Rechner als `LocalServer`.
- **Sackgasse:** Auf der alten Aufnahme `scan-2101` sprang die gezählte Drehung. Ein Medianfilter gegen
  Ausreisser wurde ausprobiert und wieder verworfen, denn die Ursache liegt im Video: Die Kamera wechselt
  bei 26,5 s mitten in der Drehung die Linse. Die Aufnahme taugt darum nicht als Test.
- Noch nicht am echten Gerät geprüft: Aufnahme mit dem iPhone nach dem Umbau, Login von einem zweiten Mac.

## 02.12.2026: Avatare aus der Aufnahme kevatar

- Eigene Aufnahme (iPhone, 4K, HDR, Drehung aus der Ferne) mit drei Wegen gerechnet:
  - **LHM++:** 10 Standbilder, auf die Person zugeschnitten und auf 750 × 1250 verkleinert (mit 4K
    reicht der GPU-Speicher nicht). Guter Avatar, `data/runs/lhm-kevatar`.
  - **Brush:** gescheitert, COLMAP verwechselt Vorder- und Rückseite. Befunde in
    [`notizen/smpl-avatar.md`](notizen/smpl-avatar.md) Abschnitt 5.
  - **ExAvatar:** auf einer L4 über Nacht (Fitting etwa 1.5 h, danach Training), `data/runs/exavatar-kevatar`.
    Der angepasste SMPL-X-Körper ist 1.78 m gross (echt 1.77 m).
- `max_hours` für ExAvatar auf 12 h erhöht.
- [`docs/spickzettel.md`](../docs/spickzettel.md): alle Befehle zum Starten, Rechnen und Tracken.

## 30.11.2026: MediaPipe auf einem Ausschnitt in der Mac-App

- Der Körper wird in der Mac-App wieder mit MediaPipe (BlazePose heavy) erkannt, als CoreML-Modell auf
  einem Ausschnitt, der der Person folgt. Apple Vision sucht die Person nur, wenn sie verloren ist.
  33 Punkte mit Füssen, Weltpunkte in jedem Bild, etwa 7 ms pro Bild. Umschaltbar unter Tracking ›
  «Körpererkennung». Begründung in Entscheidung 0013, Modell erzeugen mit
  [`scripts/mediapipe-coreml`](../scripts/mediapipe-coreml/README.md).
- Glättung wie MediaPipe im Video-Modus nachgebaut (Ausschnitt, Bildpunkte, Weltpunkte). Ohne sie war
  das Skelett dreimal unruhiger als mit Vision, mit ihr halb so unruhig.
- Körperregeln (Entscheidung 0014): Sprungsperre und vertauschte Arme und Beine auf der Messung,
  Knochenlängen vom gewählten Avatar (`rig.json`) und Gelenkwinkel auf dem Skelett, Kopfdrehung begrenzt.
  Die App zeigt, wie oft jede Regel eingreift.
- Gelernter Posen-Prior (Entscheidung 0015) aus der CMU-Bewegungsdatenbank: ergänzt verdeckte Glieder
  und holt einzelne unmögliche Glieder zurück, lässt natürliche Posen in Ruhe. Regler «Menschliche Posen».
- Beim Start des Trackings stellt die App iPhones auf Ultraweitwinkel 0,5x und die Mac-Kamera auf 4:3
  (mehr Bildhöhe), Livebild 960 statt 640 Pixel. Behoben: Am Mac setzte die Sitzung ein geändertes
  Format beim Umstellen wieder zurück.
- Bühne: Arme ohne Messung hängen entspannt statt in der T-Pose des Modells, ein auftauchendes oder
  verschwindendes Gelenk blendet in etwa 0,25 s weich über. Die Hand dreht sich höchstens 50° gegenüber
  dem Unterarm (ihre Ausrichtung ist aus 2D-Fingerpunkten geschätzt). Die Hüfthöhe kommt nur noch, wenn
  die Hüfte gemessen ist. Vorher ging der Avatar am Schreibtisch bis −69 cm in die Hocke.

## 28.11.2026: In die Knie gehen, ExAvatar auf der Bühne

- Der Avatar folgt der Höhe der Hüfte: in die Knie gehen senkt ihn, die Beine knicken per IK ein, die
  Füsse bleiben auf dem Boden, auch wenn die Kamera die Beine nicht sieht (Laptop). Springen hebt ihn.
  Begründung und Messungen in Entscheidung 0011. Schalter «In die Knie gehen» auf der Tracking-Seite.
- Live-Format Version 2 mit der Höhe, damit auch die Bühne mitgeht.
- Behoben: Der Avatar verschwand auf der Tracking-Seite, wenn das Video mit einer hereinlaufenden Person
  begann. Der Nullpunkt kam vom ersten, halb erkannten Bild (15 m entfernt) und stellte den Avatar hinter
  die Kamera. Nullpunkt und Höhenbezug gelten jetzt erst, wenn die Messung ruhig ist (`core/settle.ts`).
- Zuschauer über das Internet dürfen jetzt `smplx.json` und `smplx_skin.bin` laden, sonst sahen sie
  statt des ExAvatars nichts Brauchbares.
- Geprüft mit dem eigenen Video (`tracking.html?run=exavatar-beni&src=/runs/_video/beni.mp4`) und auf
  der Bühne mit Live-Übertragung.
- Behoben: Auf der Bühne kippte der Avatar beim Wegdrehen um oder lag waagrecht in der Luft. Die Bühne
  blendet zwischen zwei Live-Bildern über; vertauscht die Erkennung links und rechts, fielen Schultern und
  Hüften im Zwischenbild auf einen Punkt. Springt der Rumpf, gilt jetzt direkt das neue Bild (`core/blend.ts`).
- Tracking-Seite: Schalter «Bühnenansicht» zeigt die echte Bühne als Vorschau im selben Fenster. Ein
  zweites Fenster mit der Bühne verdeckte die Tracking-Seite, Chrome drosselte sie samt MediaPipe
  (Erkennung 400 bis 900 ms statt 30 ms), auf der Bühne kamen nur 2 Bilder/s an. Mit dem Schalter etwa 25.
- Ein Takt aus einem Worker treibt das Tracking weiter, wenn Chrome die Animationsschleife drosselt; die
  Bühne zeigt einen Presenter erst nach 5 s ohne Bild als offline (vorher 2 s).
- Bühne spielt die Live-Bilder jetzt mit einem kleinen Puffer im Takt des Senders ab (60 bis 250 ms
  Verzögerung, je nach Schwankung der Laufzeit) statt ab Ankunft überzublenden. Unregelmässig ankommende
  Bilder liessen den Avatar sonst zucken.
- Kopf und Mund: MediaPipe Face Landmarker auf einem vergrösserten Kopfausschnitt (im ganzen Bild ist
  das Gesicht ab etwa 2 m zu klein). Der Kopf folgt der Drehung des Gesichtsmodells statt Nase und Ohren,
  der Kiefer des SMPL-X-Skeletts öffnet sich mit `jawOpen` (ExAvatar hat dafür rund 38 000 Kleckse am
  Kiefer, auch den Mundinnenraum). Von hinten bleibt es bei Nase und Ohren. Live-Format: 9 Bytes mehr.
  Schalter «Kopf und Mund (Gesichtsmodell)», kostet etwa 7 ms pro Bild.

## 27.11.2026: Rektifizierung und Genauigkeit des Zwei-Kamera-Trackings

Erkenntnisse und Messungen zusammengefasst in [`notizen/stereo-tracking.md`](notizen/stereo-tracking.md).

- Tracking-Seite: «Rektifizierte Ansicht und Genauigkeit» unter «Zweite Kamera». Zeigt beide Bilder
  rektifiziert mit Epipolarlinien, den Zeilenversatz gleicher Gelenke und die geschätzte Tiefengenauigkeit
  an der Hüfte samt nötigem Kameraabstand für ±2 cm. Begründung, warum kein dichtes neuronales Stereo:
  Entscheidung 0010
- Stereo-Status nennt jetzt auch den Winkel zwischen den Kameras und warnt, wenn eine fast hinter der
  anderen steht
- Ruhigeres Tracking: adaptiver One-Euro-Filter nach Kalman/EKF, Regler «Glättung» auf der Tracking-Seite
- Handy (Kamera B) mit dem genaueren Modell «heavy» und eigener Fingererkennung; sieht die Webcam eine
  Hand nicht, kommen die Finger vom Handy
- Erkennung von Kamera B in einem Hintergrund-Strang. Gemessen mit Testvideo (30 Bilder/s, Chrome ohne
  Fenster): Webcam 30 und Handy 27 bis 30 Bilder/s. Beide im Hintergrund nur 16 bis 20, weil sich zwei
  Stränge um die GPU streiten
## 27.11.2026: Eigenes Video, LHM-Avatar daraus, ExAvatar eingerichtet

- Neues Video (60 s, iPhone, feste Kamera, Drehung, Hände, Bewegung). Für ExAvatar nach SDR umgewandelt.
- LHM++ aus 13 Standbildern der Drehung: deutlich besser als die alte Aufnahme
  (`tracking.html?run=lhm-beni&src=/runs/_video/beni.mp4`).
- ExAvatar als pod-do-Umgebung und -Aufgabe (`setup-exavatar.sh`, `exavatar_modelle.sh`,
  `exavatar_export.py`). Umgebung eingerichtet und mit einem Probelauf geprüft. Ein eigener Export bringt
  den Avatar in dasselbe Format wie LHM++.
- Erster ExAvatar-Lauf auf einer L4: rund 9 h (Fitting 1.5 h, Training 6 h für 5 Epochen), etwa $7.
  Ergebnis 167 000 Gaussians, Gesicht und Kleidung deutlich schärfer als LHM++
  (`tracking.html?run=exavatar-beni&src=/runs/_video/beni.mp4`). Unterwegs behoben: libGLU für pyrender,
  Höchstdauer des Pods (jetzt 10 h), Importreihenfolge im Export. `snapshot_4.pth` liegt unter
  `data/exavatar/beni/avatar/`, ein neuer Export braucht kein neues Training.

## 26.11.2026: LHM++ auf RunPod, Werkzeug pod-do

- LHM++ als erster Test für den Avatar-Weg auf SMPL-X (Entscheidung 0007), gerechnet auf RunPod
- Eigenes Werkzeug [pod-do](https://github.com/slackers-dev/pod-do) für GPU-Aufgaben, auch für andere
  Projekte. Begründung in Entscheidung 0008. Aufgaben in `pod-do.toml`, Anleitung in
  [`scripts/pod-do/README.md`](../scripts/pod-do/README.md).
- Erster echter Lauf auf einer L4: LHM++ erzeugt aus den 8 Beispielbildern ein T-Pose-PLY (160 000
  Gaussians). Unterwegs behoben: PATH für nvcc in SSH-Sitzungen, Paketquellen, chumpy, flash-attn (ohne
  über 24 GB Speicher), fester Modellpfad.
- LHM-Avatare bewegen sich über ihr SMPL-X-Skelett statt über den Roboter: `lhm_export.py` schreibt auf
  dem Pod die Gewichte von LHM++ mit, `smplx-avatar.ts` verformt damit im Browser. Neuer Vertrag
  `run-smplx`. Getestet mit einer alten Drehaufnahme (`tracking.html?run=lhm-scan1232&src=...`).
- Recherche: Avatar mit generativer KI verfeinern. Vorschlag in Entscheidung 0009 (offen), Notizen in
  [`notizen/genai-verfeinerung.md`](notizen/genai-verfeinerung.md).
- pod-do kann die eingerichtete Umgebung als Docker-Image in einer Registry ablegen (`docker` in
  `pod-do.toml`, für LHM++ `ghcr.io/slackers-dev/splattwin-lhm`). Neue Pods starten dann direkt daraus.
  Braucht einen GitHub-Token mit `write:packages` (noch nicht eingerichtet).

## 26.11.2026: LHM++ geprüft

- Code von LHM++ ist offen und nimmt mehrere Fotos: als Alternative in Entscheidung
  [0007](entscheidungen/0007-avatar-weg.md) eingetragen
- LHM, LHM++ und ExAvatar liefern kein fertig geriggtes Modell: Skinning an SMPL-X in Spark und
  SMPL-X-Posen aus dem Tracking sind bei allen Wegen selbst zu bauen

## 25.11.2026: Neuaufbau, Bühne, Drehbücher

- Projektstruktur neu aufgebaut und nach `main` gemerged (PR #1). Begründung in
  [`notizen/projektstruktur.md`](notizen/projektstruktur.md), Entscheidungen 0001 bis 0006.
  - Web-Teil in TypeScript mit Vite, Vitest und ESLint, Mathematik in `web/src/core` mit Tests
  - Python als Paket `splattwin` mit einer CLI, Server auf FastAPI
  - Datenformate als JSON-Schema in `contracts/`
  - Makefile als gemeinsamer Einstieg, CI auf GitHub Actions
- Bühne mit zwei Presentern, Folien, Regie und Presenter-Login (`feat/buehne`)
- Drehbücher für Aufnahmen mit Brush und ExAvatar (PR #2):
  [`docs/drehbuch-brush.md`](../docs/drehbuch-brush.md),
  [`docs/drehbuch-exavatar.md`](../docs/drehbuch-exavatar.md)
- Recherche zu Splat-Bibliotheken: Spark bleibt der Renderer, LHM und HumanGS als mögliche
  Alternativen zu ExAvatar notiert (siehe Entscheidung 0007)
- Logo und App-Icons

## 20.11.2026: Erster Stand und Ursache der unscharfen Splats

- Erster Commit: Web-Viewer, Splat-Pipeline, Mac- und iPhone-App
- Live-Avatar mit Roboter-Overlay, Nur-Oberkörper-Modus und Live-Übertragung
- Neue App-Aufnahmen wurden unschärfer als das erste Handy-Video. Ursache: zu lange Drehung, die Person
  ist nicht starr. Regeln für starre Aufnahmen und Plan für den SMPL-Weg in
  [`notizen/smpl-avatar.md`](notizen/smpl-avatar.md)
- Aufnahme mahnt zu langsame Drehung an, Pipeline-Option `--focal` (noch nicht automatisch aktiv)
