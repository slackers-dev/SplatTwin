# Technische Historie & Evolution von SplatTwin (Präsentationsgrundlage)

Dieses Dokument fasst die technische Entwicklung von **SplatTwin** zusammen – vom ersten Prototyp (ca. 20.11.2026) bis zum aktuellen Stand (04.12.2026 auf `main`, den offenen PRs #14/#15 sowie dem Experiment-Branch `feat/avaturn-easymocap`).

Die Geschichte lässt sich entlang von **zwei grossen technischen Säulen** erzählen – der **Avatar-Rekonstruktion (3D-Modell)** und dem **Live-Pose-Tracking** –, zusammengehalten durch die **Live-Bühne**. Bei beiden Säulen begannen wir mit einem klassischen, lokalen Ansatz, stiessen auf physikalische oder algorithmische Grenzen und arbeiteten uns schrittweise zu **SMPL-X- und Deep-Learning-Pipelines (auf RunPod + Apple Neural Engine)** vor.

---

## Überblick: Start vs. aktueller Stand

| Bereich | Start (Prototyp, ca. 20.11.2026) | Aktueller Stand (04.12.2026) |
|---|---|---|
| **Avatar-Erzeugung** | Starres 3D Gaussian Splatting (**COLMAP + Brush**) aus Dreh-Video, nachträglich an ein Mixamo-Roboter-Skelett gehängt | **ExAvatar** (Video → SMPL-X + 3DGS mit Kiefer/Gesicht), **LHM++** (Fotos → SMPL-X in Sekunden) & **Avaturn** (`avatar.glb`-Mesh) |
| **Skinning / Rigging** | Heuristische Zuordnung der Splats zu den Knochen des Mixamo X-Bot (`skin.bin`) | Echtes **SMPL-X-Skinning** im Browser (`SplatSkinning` in Spark) mit gelernten Körpergewichten & Kieferöffnung (`jawOpen`) |
| **Tracking-Plattform** | Im Browser (`tracking.html` in Chrome) per WebAssembly/WebGL | Nativ in der **Mac-App (Swift)** auf der Apple Neural Engine + optionaler **GPU-Pod-Stream** |
| **Körpererkennung** | MediaPipe im Browser + Zwei-Kamera-Stereo (EKF) | **Hybrid:** MediaPipe Heavy als **CoreML auf 256px-Folge-Ausschnitt** (~7 ms) **oder live GVHMR** (ViTPose + HMR2 + Transformer auf RunPod, ~17–29 ms) |
| **Pose-Korrektur** | Adaptiver One-Euro-Filter; Beine bei fehlender Sicht oft starr oder in der Luft | **Lochkamera-Hüfthöhe + 2-Bone-IK** (Hocke ohne sichtbare Beine), **anatomische Körper- & Handregeln** + **CMU-GMM Posen-Prior** (1,04 Mio. Posen) |

---

## 1. Evolution des Avatars (Vom starren Scan zum animierbaren SMPL-X-Splat)

Grundlagen und Messungen dazu stehen in [notizen-smpl-avatar.md](notizen-smpl-avatar.md) und [Entscheidung 0007](../project-documentation/entscheidungen/0007-avatar-weg.md).

### Phase 1: Klassisches 3DGS mit COLMAP & Brush + Roboter-Rigging
- **Technik:** Ein Video einer sich drehenden Person wird maskiert, **COLMAP** (Structure-from-Motion mit SIFT-Features) schätzt die Kameraposen rund um die Person, und **Brush** trainiert daraus einen statischen 3D Gaussian Splat (`.ply`). Danach werden die Gaussians in Körperteile zerlegt und an die Knochen des **Mixamo X-Bot Roboters** gebunden (`web/src/avatar/splat-avatar.ts`, Verformung über `SplatSkinning` in Spark).
- **Warum das nicht gereicht hat:**
  1. **Das Starrheits-Paradoxon:** COLMAP und Brush setzen eine *vollständig starre Szene* voraus. Dauert die Drehung 54–77 s (`scan-1101`, `scan-1222`), schwankt der Mensch unweigerlich und die Arme wandern (mittlere COLMAP-Track-Länge sinkt von 7,6 auf 5,7; nur 12 s in `IMG_0706` blieben scharf). Brush mittelt diese Bewegungen → der Splat wird **unscharf**.
  2. **Vorder-/Rückseiten-Verwechslung:** Bei einer Drehung aus der Ferne (`kevatar`, ca. 50 % Bildhöhe, einfarbiger Pulli, Schritte statt Drehstuhl) verwechselte COLMAP Vorder- und Rückseite – selbst mit `--focal 1.35` sprangen die geschätzten Kameras in drei Clustern um je ~170°, statt 360° zu umrunden.
  3. **Rigging-Artefakte:** Das nachträgliche Binden eines starren Splats an ein fremdes Roboter-Skelett führt zu Verzerrungen an den Gelenken; Finger und Gesicht bleiben starr.

### Phase 2: Feed-Forward SMPL-X aus wenigen Fotos (LHM++)
- **Technik:** **LHM++** nutzt ein grosses vortrainiertes Modell auf einer RunPod-GPU (gesteuert über `pod-do`, [Entscheidung 0008](../project-documentation/entscheidungen/0008-gpu-runner-pod-do.md)). Aus 8–13 unkalibrierten Fotos entsteht in **~1,3 s Inferenzzeit** (inkl. Pod-Setup ~5 Min, Kosten ~6 Rappen pro Avatar) ein Splat mit rund **160 000 Gaussians direkt in T-Pose auf dem Körpermodell SMPL-X**.
- **Eigenbau im Browser:** Weil LHM++ kein Web-Rig mitliefert, exportiert `lhm_export.py` die Skinning-Gewichte und `web/src/avatar/smplx-avatar.ts` verformt den Splat im Browser direkt über das SMPL-X-Skelett.
- **Grenze:** Sehr schnell und saubere Gelenke (`lhm-kevatar`, `lhm-beni`), aber Texturen und Gesicht sind ohne den neuronalen 2D-Refiner von LHM++ etwas weich.

### Phase 3: Deformierbares 3DGS-Training mit Pose-Optimierung (ExAvatar)
- **Technik:** **ExAvatar** (ECCV 2024, Meta) löst das Unschärfe-Problem an der Wurzel: Es fittet **SMPL-X (Körper, Hände, Gesicht/FLAME)** auf jedes Bild eines 60s-Videos (~1,5 h Fitting) und trainiert die Gaussians in kanonischer Pose, während es die Posen während des Trainings weiter optimiert (~6 h Training auf einer Nvidia L4).
- **Ergebnis:** ~167 000 Gaussians (`exavatar-beni`, `exavatar-kevatar`) mit deutlich schärferem Gesicht und scharfer Kleidung. Besonderheit: Rund **38 000 Gaussians sitzen am Kiefer und im Mundinnenraum** – sendet das Gesichts-Tracking `jawOpen`, öffnet sich beim Sprechen der Splat-Mund.

### Phase 4: Klassischer Mesh-Avatar als Vergleich (Avaturn `avatar.glb`)
- **Technik:** Aus einem Selfie generiertes texturiertes 3D-Mesh (im getesteten Export 28 315 Punkte, 52 Mixamo-Knochen, 13 Texturen bis 1024 × 1024, ~2,5 MB).
- **Einbindung:** Auf `feat/avaturn-easymocap` (`web/src/avatar/mesh-avatar.ts`, `uv run splattwin avatar`, inkl. `rig.json`-Export und `jawOpen`-Blendshape) sowie parallel in Benis PR #15 (`web/src/avatar/presenter.ts`) lässt sich ein Polygon-Avatar direkt neben den Splat-Avataren auf derselben Bühne testen.

---

## 2. Evolution des Live-Trackings (Vom Browser-Prototyp zu CoreML, Prior & Live-GVHMR)

### Schritt 1: Browser-Prototyp & Zwei-Kamera-Stereo (`browser-prototyp`)
Details und Messungen: [notizen-stereo-tracking.md](notizen-stereo-tracking.md) und [Entscheidung 0010](../project-documentation/entscheidungen/0010-rektifizierung-als-messwerkzeug.md).
- **Technik:** Chrome las Webcam und iPhone-Bridge aus, erkannte Körper/Hände/Gesicht mit **MediaPipe** (WASM/WebGL), kalibrierte die relative Kamerapose aus gemeinsamen Gelenkpunkten ohne Schachbrett und fusionierte beide Ansichten mit einem **Extended Kalman Filter (EKF)** plus **adaptivem One-Euro-Filter**.
- **Untersuchung Rektifizierung & dichtes Stereo:**
  - Eine Live-**Stereo-Rektifizierung** nach Fusiello ($H = K' R K^{-1}$) im WebGL-Shader mit Epipolarlinien wurde gebaut und die Frage aus der Vorlesung geprüft, ob sie oder **dichtes neuronales Stereo** (RAFT-Stereo, CREStereo, IGEV-Stereo, FoundationStereo) das Tracking verbessert.
  - **Erkenntnis:** Rektifizierung dreht jede Kamera nur virtuell um ihr Zentrum – es kommt keine Information hinzu. Der physikalische Tiefenfehler ($\sigma_Z = \frac{Z^2}{f \cdot b} \sigma_d$) bleibt unverändert. Dichtes Stereo misst zudem nur Kleideroberflächen statt Gelenkzentren und braucht synchronisierte Kameras.
- **Warum der Browser-Prototyp abgelöst wurde ([Entscheidungen 0012](../project-documentation/entscheidungen/0012-tracking-in-der-mac-app.md) & [0016](../project-documentation/entscheidungen/0016-ein-weg-statt-zwei.md)):**
  - Wurde das Tracking-Fenster von der Bühne verdeckt, drosselte Chrome MediaPipe von ~30 ms auf 400–900 ms pro Bild (nur ~2 fps auf der Bühne).
  - Zwei Web-Worker für Kamera A und B stritten sich um den GPU-Kontext (Abfall auf 16–20 fps).

### Schritt 2: Umzug in die Mac-App & das Apple-Vision-Dilemma ([Entscheidung 0013](../project-documentation/entscheidungen/0013-mediapipe-auf-ausschnitt-in-der-app.md))
- **Portierung:** Stereo-Kalibrierung, EKF und One-Euro-Filter wurden nach Swift (`SplattwinKit`) portiert und per Golden-Fixtures gegen den TypeScript-Code getestet.
- **Sackgasse Apple Vision 3D:** Der erste Versuch mit Apples nativer 3D-Pose scheiterte an der Genauigkeit und Laufzeit: nur 19 Punkte (keine Füsse), Auswertung auf dem gesamten 640px-Bild (auf 2–3 m Distanz bestehen Arme aus wenigen Pixeln) und 90–130 ms pro Bild für 3D-Weltpunkte (nur 8–10 fps).
- **Lösung (CoreML-ROI-Pipeline):** Konvertierung von **MediaPipe BlazePose Heavy nach CoreML** (`PoseLandmarksHeavy.mlpackage`):
  - Das Modell läuft auf einem **256×256-Ausschnitt (ROI)**, der der Person von Bild zu Bild über die Hilfspunkte 33/34 folgt (inkl. MediaPipe-Glättung). Apple Vision sucht die Person nur noch, wenn sie verloren geht, und liefert weiter Hände und Gesicht.
  - **Ergebnis:** 33 Punkte mit Füssen und 3D-Weltpunkten in jedem Bild in **~7 ms pro Bild** auf der Apple Neural Engine (Abweichung zum TFLite-Original ≤ 1,6 px im Ausschnitt bzw. ≤ 0,4 cm in der Welt).
  - **Kopf & Mund:** MediaPipe Face Landmarker auf einem vergrösserten Kopfausschnitt (~7 ms) liefert `face.q` und `face.jaw`.

### Schritt 3: Biomechanik, IK & Gelernter Posen-Prior
Da monokulare Weltpunkte von MediaPipe um 2–5 cm rauschen und keine Glied-Rotationen liefern, wurden vier Korrekturschichten entwickelt:
1. **Hüfthöhe aus dem Lochkamera-Modell + 2-Bone-IK ([Entscheidung 0011](../project-documentation/entscheidungen/0011-hoehe-der-huefte-aus-dem-bild.md)):**
   - Aus scheinbarer Rumpfgrösse und Bildposition berechnet die App über das Lochkamera-Modell die reale 3D-Hüfthöhe (funktioniert selbst am Laptop, wenn keine Beine sichtbar sind: Hocke 27–41 cm). Auf der Bühne beugt `Retargeter.standAt` die Beine per **analytischer Zwei-Knochen-IK**, sodass die Füsse auf dem Boden bleiben.
2. **Körperregeln mit Avatar-Knochenlängen ([Entscheidung 0014](../project-documentation/entscheidungen/0014-koerperregeln-nach-dem-avatar.md)):**
   - Vor dem Filter: Sprungsperre (max. Geschwindigkeit pro Gelenk, z. B. Hände 8 m/s) und Korrektur vertauschter Arme/Beine.
   - Nach dem Filter: Erzwingen fester Knochenlängen (aus der `rig.json` des gewählten Avatars!) und anatomischer Gelenkwinkel-Kegel (z. B. Ellbogen max. 150°, Knie max. 155°).
3. **Gelernter Posen-Prior aus CMU MoCap ([Entscheidung 0015](../project-documentation/entscheidungen/0015-gelernter-posen-prior.md)):**
   - **Gaussian Mixture Model (32 Komponenten, volle Kovarianzen)** über 27 Knochenrichtungen im Rumpfsystem, trainiert auf **1,04 Mio. Posen (2514 Aufnahmen) der CMU Motion Capture Database** (`pose-prior.json`, 204 KB).
   - Prüft in **0,1 ms pro Bild** (Release-Build) den **bedingten Mahalanobis-Abstand** jedes Glieds. Verdeckte oder unmögliche Glieder (73 % Trefferquote bei kaputten Posen) werden per **MAP-Schätzung** rekonstruiert; natürliche Posen bleiben im Median um 0,0° unverändert.
4. **3D-Handregeln & neutrale Hand (Entscheidung 0018, PR #15):**
   - Weil Apple Vision Hände nur in 2D liefert, schätzt `HandRules.swift` die **Tiefe aus der gelernten 3D-Fingerlänge**, legt unmögliche 2D-Knicke anatomisch zur Handfläche hin um und schiebt Hände aus Rumpf, Kopf und voneinander weg (1,5 cm Abstand). Fingergelenke ausserhalb der Grenzen sanken im Prüfstand (2521 Hände) von 16 888 auf 0. Standardmässig ist «Finger tracken» aus (locker gekrümmte neutrale Hand).

### Schritt 4: Der Sprung zu echtem 3D-SMPL-Tracking (EasyMocap vs. Live-GVHMR)
- **Grenze von MediaPipe + Regeln:** Punkte allein übertragen keine Drehung um die eigene Knochenachse (z. B. Unterarm-Rotation) und bleiben bei einer Kamera in der Tiefe ungenau.
- **Vergleichsversuch EasyMocap (Branch `feat/avaturn-easymocap`):**
  - Offline-Optimierung (MediaPipe Holistic 2D → SMPL-Fitting über alle Bilder auf RunPod, ~3,5 Min für 20 s Video).
  - *Erkenntnis:* Rein offline, mit einer Kamera nur SMPL (ohne SMPL-X-Hände) und in der Tiefe instabil (Knie dauerhaft ~30° gebeugt). Über das gemeinsame Format `contracts/track-smplx.schema.json` und `splattwin play` aber direkt auf der Bühne vergleichbar.
- **Durchbruch Live-GVHMR über den Pod (Entscheidung 0017, PR #12 & #13 auf `main`):**
  - **GVHMR** (SIGGRAPH Asia 2024) kombiniert **ViTPose** + **HMR2** + ein zeitliches Transformer-Netz zur direkten Schätzung von **SMPL-X-Posen**.
  - **Wie es echtzeitfähig wurde:**
    1. Das Netz schaut nur ca. ±60 Bilder weit. Mit einer künstlichen Verzögerung von nur **$D = 10$ Bildern (333 ms)** liegt die Abweichung zum vollen Offline-Ergebnis im Mittel bei nur **18 mm** (Ausrichtung 3,3°).
    2. Im Original brauchte GVHMR ~400 ms/Bild (fast nur CPU-Overhead und Offline-IK-Nachbearbeitung). Ohne Nachbearbeitung und mit **`torch.compile` (CUDA Graphs) + `fp16`** auf einem 120-Frame-Ringpuffer sank die GPU-Zeit auf **~17 ms/Bild (RTX 4090)** bzw. **28,7 ms/Bild (RTX A5000)**.
    3. *Kontrollversuch (`gvhmr-lift`):* Das GVHMR-Netz allein mit MediaPipe-Punkten ohne HMR2-Bildmerkmale verschlechtert den Knochenwinkel-Fehler von 2,1° auf 12,2° (MediaPipe roh: 18,4°) – die visuellen Bildmerkmale von HMR2 sind entscheidend.
  - **Heutige Hybrid-Architektur:** Die Mac-App streamt nur den 256px-Personenausschnitt per WebSocket durch einen SSH-Tunnel an den RunPod (`gvhmr_server.py`), erhält den stabilen Körper von GVHMR zurück und setzt ihn mit Händen, Gesicht und Höhe aus der eigenen Erkennung desselben Bildes zusammen (automatischer Fallback auf MediaPipe nach 1 s ohne Antwort).

---

## 3. Die Live-Bühne & Systemarchitektur

Die Präsentationsschicht verbindet die Teile latenz- und bandbreitensparend ([architektur.md](architektur.md), [README.md](../README.md)):
- **Schlankes Binärprotokoll (`live-frame` v2):** Übertragen werden keine Videos, sondern pro Frame nur **110 bis 360 Bytes** (quantisierte Gelenke, Hüfthöhe, Kopf-Quaternion, `jawOpen`) über `/ws/send` → FastAPI → `/ws/stage`.
- **Vorgerechnetes Skinning (`skin.bin`):** Beim Roboter-Weg berechnet die Bühne die Zuordnung der Kleckse zum Skelett einmalig und speichert sie als **460 KB `skin.bin`** (statt 2,7 MB PLY), sodass Zuschauer-Handys direkt rendern können.
- **Adaptiver Jitter-Puffer & Rumpf-Schutz:** Ein kleiner Puffer (60–250 ms) spielt Bilder im Takt des Senders ab; springt die Rumpf-Erkennung beim Umdrehen plötzlich (Links/Rechts-Verwechslung), verhindert ein Sprung-Check (`web/src/core/blend.ts`) das Umklappen des Avatars.
- **Zwei-Presenter-Setup:** Zwei Presenter können sich von getrennten Macs über die Presenter-Adresse (`present.`) anmelden, gleichzeitig auf Platz A (links, mint) und Platz B (rechts, blau) auftreten und gemeinsam PDF-Folien über `control.html` steuern.

---

## Kernaussagen für die Abschlussfolie («Lessons Learned»)

1. **Avatar-Rekonstruktion:** Klassisches starres SfM + 3DGS (COLMAP + Brush) verzeiht keine Mikrobewegungen von Menschen. Erst **SMPL-X-gebundene Verfahren** – **LHM++** (schnell aus wenigen Fotos) und **ExAvatar** (hochaufgelöst aus Video inkl. Kiefer/Mund) – liefern sauber animierbare Avatare.
2. **Live-Tracking:** Klassische Stereo-Rektifizierung überwindet bei kleinem Kameraabstand die physikalische Tiefenunschärfe nicht. Erst die Kombination aus **lokaler CoreML-Erkennung + Biomechanik/CMU-GMM-Prior** bzw. **Streaming eines visuellen 3D-Transformers (GVHMR mit 333 ms Lookahead)** liefert ruhige, anatomisch plausible Live-Bewegungen.
