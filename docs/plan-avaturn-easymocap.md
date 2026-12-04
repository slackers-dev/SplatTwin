# Plan: Avaturn-Avatar und EasyMocap ausprobieren

Auftrag an Fable, im Repo SplatTwin, Branch `feat/avaturn-easymocap` (existiert schon, auf dem Stand von
`main` vom 04.12.2026).

## Worum es geht

Wir probieren zwei neue Bausteine aus und vergleichen danach, was besser geht:

1. **Avatar:** ein Mesh-Avatar aus [Avaturn](https://avaturn.me) (GLB aus einem Selfie, Skelett
   kompatibel mit Mixamo, Typ T2 mit ARKit-Blendshapes) neben den bisherigen Splat-Avataren (LHM++,
   ExAvatar).
2. **Tracking:** [EasyMocap](https://github.com/zju3dv/EasyMocap) soll das bestehende Tracking der
   Mac-App ersetzen. Ein Kollege probiert parallel [GVHMR](https://zju3dv.github.io/gvhmr/) aus.
   Beide sollen sich auf derselben Bühne mit demselben Avatar vergleichen lassen.

Ziel dieses Plans ist ein **Vergleich**, kein fertiger Umbau. Was sich nicht bewährt, fliegt wieder raus.

## Zuerst lesen

- `CLAUDE.md` (Regeln, Befehle), `docs/architektur.md` (Datenfluss, Module, Abhängigkeitsregeln),
  `docs/konventionen.md` (Koordinaten, Einheiten, Sprache), `contracts/README.md`
- `project-documentation/entscheidungen/0007-avatar-weg.md` (SMPL-X-Weg, bisherige Avatare),
  `0012` bis `0016` (Tracking in der Mac-App)
- `web/src/avatar/retarget.ts`, `robot.ts`, `smplx-avatar.ts`, `splat-avatar.ts`, `presenter.ts`
- `web/src/live/protocol.ts` (Binärformat der Livebilder), `contracts/live-frame.schema.json`
- `pod-do.toml`, `scripts/pod-do/README.md` (GPU-Aufgaben auf RunPod)

## Was schon feststeht (geprüft am 04.12.2026)

- Der Roboter ist der **Mixamo X Bot** (`/models/Xbot.glb`). Der `Retargeter` sucht die Knochen mit
  Namen wie bei Mixamo (`retarget.ts:175` entfernt das Präfix `mixamorig`). Ein Avatar mit Mixamo-Skelett
  sollte sich deshalb mit wenig Aufwand direkt bewegen lassen. Pflichtknochen stehen in `REQUIRED`
  (`retarget.ts:29`).
- Ein Beispiel-Avatar von in3D (Vorgänger von Avaturn, gleiche Firma) hatte 52 Knochen
  `mixamorig:Hips` … mit Fingern, rund 10 000 Punkte, eine JPEG-Textur und keine Blendshapes. Ob
  Avaturn gleich aufgebaut ist (Knochennamen, Ruhepose T oder A, Massstab), ist **nicht geprüft**.
- Das Livebild trägt **Punkte, keine Gelenkdrehungen**: 33 Körperpunkte im Layout von MediaPipe, Hände,
  Höhe der Hüfte und `face` (Kopfdrehung als Quaternion plus `jaw` 0..1). Weitere Blendshapes gibt es
  nicht.
- Die Mac-App nimmt die Knochenlängen für ihre Körperregeln aus `rig.json` des gewählten Laufs
  (`BodyConstraints.swift`). Ohne `rig.json` lernt sie die Längen von der Person.
- **EasyMocap ist nur offline.** Die Maintainer schreiben in den Issues
  [#131](https://github.com/zju3dv/EasyMocap/issues/131) und
  [#280](https://github.com/zju3dv/EasyMocap/issues/280), dass es kein öffentliches Live-Mocap gibt. Die
  Anpassung optimiert alle Bilder einer Sequenz gemeinsam. Die Anleitung ist von 2021 (torch 1.4,
  `mediapipe==0.10.0`, Open3D 0.9) und für Linux mit CUDA. Lizenz seit 15.09.2026: «Project Registration
  License v1.0», für Studium frei. Das Projekt muss registriert werden, **das erledigt Kevin**.
- Ausgabe von EasyMocap pro Bild: `smpl/000000.json` mit `poses`, `shapes`, `Rh`, `Th` (bei SMPL-X auch
  `expression`). Achtung: Die ersten 3 Werte von `poses` sind 0, `Rh` ist **nicht** `global_orient` von
  SMPL-X.
- Die SMPL-X-Modelle liegen als ZIPs in `data/models/mpi/` (`models_smplx_v1_1.zip`). Videos gibt es
  in `data/videos/` (`kevatar_1.MOV`, eine Drehung vor einer Kamera).

## Regeln für diese Arbeit

- Alle Regeln aus `CLAUDE.md`: Abhängigkeiten der Module, Datenformate nur über `contracts/`, Sprache
  (Bezeichner Englisch, Kommentare Deutsch ohne Umlaute), Conventional Commits auf Deutsch, vor jedem
  Commit `make check`.
- **Keine Entscheidungsdokumente und kein Eintrag in `verlauf.md`**, bis Kevin es sagt. Befunde
  stattdessen in den Commit-Nachrichten und am Ende im Bericht festhalten.
- Nichts aus `data/` ins Repo (GLB, Videos, Modelle, Ergebnisse von EasyMocap).
- Den GVHMR-Teil des Kollegen nicht anfassen. Ein gemeinsames Format (Phase 3) nur vorschlagen.
- **Nicht pushen** und keinen PR öffnen, ohne Kevin zu fragen.
- **Bei Kevin nachfragen, bevor** du einen Pod für mehr als eine Stunde startest, einen bestehenden
  Vertrag in `contracts/` änderst oder etwas am Tracking der Mac-App umbaust.

## Phase 1: Avaturn-Avatar auf der Bühne

Voraussetzung: Kevin legt das GLB ab, z. B. unter `data/runs/avaturn-kevin/avatar.glb`. Fehlt es,
mit einem Ersatz-GLB mit Mixamo-Skelett arbeiten (der X Bot genügt zum Testen) und das melden.

1. Das GLB untersuchen (Skript in Python oder Node, ohne Abhängigkeit vom Repo): Knochennamen,
   Ruhepose, Höhe in Metern, Blendshapes (`jawOpen` und die übrigen ARKit-Namen), Zahl der Punkte,
   Grösse der Texturen. Das Ergebnis kommt in den Bericht.
2. Einen neuen Avatar-Typ «Mesh» in `web/src/avatar/` einbauen: Hat ein Lauf ein `avatar.glb`, lädt
   die Bühne dieses Mesh statt Roboter und Splat und bewegt es mit einem eigenen `Retargeter` (wie
   `cloneRobot`). Prüfen, ob der Retargeter mit der Ruhepose und den Proportionen von Avaturn richtig
   rechnet. Falls nicht, die Annahmen über den X Bot gezielt verallgemeinern statt einen zweiten
   Retargeter zu schreiben.
3. Gesicht: `face.q` dreht den Kopf (wie heute), `face.jaw` steuert den Blendshape `jawOpen`. Weitere
   Blendshapes gibt das Livebild heute nicht her. Was dafür nötig wäre, nur im Bericht skizzieren, nicht
   bauen.
4. `rig.json` für den Lauf aus den Gelenken des GLB schreiben (Format `contracts/run-rig.schema.json`),
   damit die Körperregeln der Mac-App die Proportionen des Avatars kennen. Falls das Schema dafür nicht
   passt: nachfragen.
5. Tests mit Vitest für das Laden und die Zuordnung der Knochen (ein kleines synthetisches Skelett
   genügt, kein echtes GLB im Repo).

Fertig, wenn `viewer.html?run=avaturn-kevin` und die Bühne `live.html` den Avatar zeigen, die Mac-App
ihn live bewegt (oder ein Testvideo über `--video`, siehe `app/README.md`), der Mund aufgeht und
`make check` grün ist.

## Phase 2: EasyMocap offline auf dem Pod

1. Eine pod-do-Umgebung `env.easymocap` und eine Aufgabe `task.easymocap` in `pod-do.toml`, nach dem
   Muster von LHM++ und ExAvatar (`scripts/pod-do/setup-easymocap.sh`). Neuere torch- und
   CUDA-Version wählen als in der Anleitung, die Karten aus `env.lhm` übernehmen. Probleme beim
   Einrichten und ihre Lösung im Setup-Skript kommentieren.
2. Als 2D-Erkennung zuerst MediaPipe (`easymocap/estimator/mediapipe_wrapper.py`, nimmt noch die alte
   API `mp.solutions`). Geht das nicht, YOLO plus HRNet. OpenPose nur als letzter Ausweg.
3. **Zuerst ein Video mit einer Kamera** (Demo `1v1p` bzw. `apps/demo/mocap.py`), damit der Vergleich
   mit GVHMR fair ist, das auch nur eine Kamera nimmt. Als Körpermodell SMPL-X, falls der Weg mit einer
   Kamera es kann, sonst SMPL und das im Bericht vermerken. Testvideo: eine kurze Aufnahme (10 bis 30 s)
   mit Bewegung von Armen und Beinen. Hat Kevin keine, ein Stück aus `data/videos/kevatar_1.MOV` nehmen.
4. Mehrere Kameras (zwei kalibrierte, gleichzeitig aufgenommene Videos mit `intri.yml` und `extri.yml`)
   nur dann, wenn Phase 3 mit einer Kamera läuft. Vorher klären, ob die Mac-App zwei Videos gleichzeitig
   aufnehmen kann, und Kevin fragen.
5. Ergebnis nach `data/mocap/easymocap/<name>/` herunterladen (über `download` in der Aufgabe).

Fertig, wenn `pod-do run easymocap <video>` ohne Handarbeit durchläuft und Parameter pro Bild liefert.
Kosten und Laufzeit gehören in den Bericht.

## Phase 3: Abspielen auf der Bühne und vergleichen

Ziel: Bewegung aus einer Datei auf der Bühne abspielen, genau so, als käme sie live aus der Mac-App.
Dafür braucht die Bühne keinen Umbau.

1. **Gemeinsames Format für Bewegungen** (Vorschlag für EasyMocap und GVHMR): SMPL-X-Parameter pro Bild
   im üblichen Aufbau (`global_orient`, `body_pose`, Hände, `betas`, `transl`, Bildrate). Der Konverter
   von EasyMocap rechnet `Rh` und `Th` korrekt um. Als neuen Vertrag `contracts/track-smplx.schema.json`
   mit Beispiel **vorschlagen**, aber erst nach Rücksprache mit Kevin anlegen, weil der Kollege
   dasselbe Format für GVHMR schreiben soll.
2. **Abspieler** (`splattwin play <track> --slot A`, ein neues Modul in Python): rechnet aus den
   SMPL-X-Parametern mit dem Paket `smplx` die Gelenke pro Bild, ordnet sie den 33 Körperpunkten von
   MediaPipe zu (Achsen und Ursprung wie im Livebild, siehe `docs/konventionen.md`), setzt die Höhe der
   Hüfte und schickt Livebilder im Takt der Bildrate an `/ws/send`. Das Binärformat in Python
   nachbauen und gegen die vorhandenen Testdaten prüfen (`app/Kit/Tests/fixtures-gen/live-frames.json`),
   so wie es `LiveProtocol.swift` tut. Das Paket mit `uv add --package splattwin smplx` hinzufügen.
3. **Vergleich auf der Bühne:** Die Bühne hat zwei Plätze, A und B. Dasselbe Video gleichzeitig zeigen,
   z. B. A mit EasyMocap aus der Datei und B mit der Mac-App (`--video`) oder später mit GVHMR. Beide mit
   demselben Avatar (Avaturn oder ExAvatar).
4. Was die Punkte nicht übertragen: Drehungen um die eigene Achse (Unterarm, Kopf) und die Finger.
   Danach beurteilen, ob sich ein Livebild mit Gelenkdrehungen lohnen würde (nur im Bericht, nicht
   bauen).

Fertig, wenn eine Bewegung von EasyMocap auf der Bühne neben dem Tracking der Mac-App läuft und Tests
für Konverter und Binärformat grün sind.

## Phase 4: Live, nur nach Freigabe

Nicht ohne Kevins Auftrag anfangen. Höchstens vorbereiten: Wie lange braucht eine Anpassung von SMPL-X
für ein einzelnes Bild, die beim letzten Bild weitermacht (wenige Schritte des Optimierers, Punkte aus
der Mac-App als Eingabe), auf einer GPU des Pods? Als kleines Messskript, Ergebnis in ms pro Bild in den
Bericht.

## Bericht am Ende

Kurz und auf Deutsch, für Kevin:

- Was läuft, mit Befehlen und Links zum Ausprobieren (`viewer.html?run=…`, `splattwin play …`)
- Befunde zum Avaturn-GLB (Skelett, Ruhepose, Blendshapes, Grösse) und wie es auf der Bühne aussieht
- EasyMocap: Einrichtung, Probleme, Laufzeit und Kosten pro Video, Qualität im Vergleich zur Mac-App
- Vorschlag für das gemeinsame Format mit GVHMR
- Offene Punkte und was als Entscheidung festzuhalten wäre (ohne die Dokumente zu schreiben)
- Liste der Commits auf dem Branch
