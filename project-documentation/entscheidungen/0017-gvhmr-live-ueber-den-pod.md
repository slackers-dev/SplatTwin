# 0017: Körper live mit GVHMR auf dem Pod, mit kurzer Verzögerung

- **Status:** angenommen
- **Datum:** 04.12.2026
- **Beteiligt:** Beni, Claude

## Ausgangslage

Das Live-Tracking schätzt den Körper mit MediaPipe in der Mac-App (Entscheidungen 0012 bis 0015). Die
Gelenke liegen 2 bis 5 cm daneben, die Tiefe ist unsicher, und Körperregeln und Posen-Prior fangen nur
grobe Fehler ab. Drehungen der Glieder (z. B. der Unterarm) misst MediaPipe gar nicht.

[GVHMR](https://github.com/zju3dv/GVHMR) (SIGGRAPH Asia 2024) schätzt aus einem Video SMPL-X-Posen
(Körper, 21 Gelenke, ohne Hände und Gesicht), deutlich genauer und ruhiger. Es rechnet offline über das
ganze Video und braucht eine Nvidia-GPU. Das Netz schaut aber nur etwa ±60 Bilder weit. Gemessen am
04.12.2026 (PR #12, `data/gvhmr/beni/`, `data/gvhmr/tempo/`):

- **Genauigkeit live:** Jedes Bild sieht nur die Vergangenheit plus D Bilder. Mit D = 10 (333 ms) liegt
  es im Mittel 18 mm (p95 28 mm) neben dem vollen Offline-Ergebnis, die Ausrichtung des Körpers 3.3°.
  Mit D = 0 sind es 25 mm und deutlich mehr Zittern. Die ersten etwa 2.5 s liegen 10 bis 20 cm daneben.
- **Tempo:** So wie im Repo etwa 400 ms pro Bild, fast nur Overhead (460 ms CPU, 21 ms GPU). Die
  Nachbearbeitung (IK 256 ms, Fusskontakte 45 ms) geht nur mit einer Person und ist live nicht nötig.
  Mit `torch.compile` (CUDA Graphs) und fp16 auf einer RTX 4090: Netz 1.2 ms, ViTPose 3.4 ms,
  HMR2-Merkmale 7.4 ms; zusammen mit Dekodieren etwa 17 ms pro Bild, für zwei Personen etwa 21 ms.

## Entscheidung

Ein Streaming-Server mit GVHMR läuft auf dem Pod. Die Mac-App schickt ihm pro Bild nur den Ausschnitt
der Person und bekommt den Körper mit **10 Bildern (333 ms) Verzögerung** zurück. Die Mac-App bleibt
die Drehscheibe: Sie setzt den Körper von GVHMR mit Händen und Gesicht aus ihrer eigenen Erkennung zum
selben Bild zusammen und sendet das Livebild wie heute an die Bühne. **Bühne, Server und
`live-frame` bleiben unverändert.**

```
Mac-App: Kamera → MediaPipe (wie heute) ─┬─→ Ausschnitt 256 px (JPEG), Box, Brennweite, Zeit
                                         │      │ WebSocket über SSH-Tunnel (contracts/gvhmr-stream)
                                         │      ▼
                                         │   Pod: ViTPose + HMR2 (kompiliert, fp16) → Ringpuffer 120 Bilder
                                         │        → GVHMR-Netz (ohne Nachbearbeitung) → Bild t−10
                                         │        → SMPL-X → 17 Punkte wie MediaPipe (Avatar-Koordinaten)
                                         │      │
                                         ▼      ▼
                        Puffer nach Aufnahmezeit: Körper von GVHMR + Hände, Gesicht, Position, Höhe
                        aus der eigenen Erkennung desselben Bildes → Knochenlängen → LiveSender (wie heute)
```

Im Einzelnen:

- **Server:** `scripts/pod-do/gvhmr_server.py`, läuft in der GVHMR-Umgebung von poddo (Python 3.10,
  CUDA), nicht im Paket `splattwin`. Fenster fest 120 Bilder (am Anfang aufgefüllt), Batch fest, damit
  `torch.compile` mit CUDA Graphs greift. Kamera fest (keine Drehung), Nachbearbeitung aus. Ein Server
  für beide Plätze, je Verbindung ein eigener Puffer.
- **Verbindung:** WebSocket, binär, durch einen SSH-Tunnel zum Pod. poddo öffnet am Pod nur Port 22,
  der Tunnel braucht keinen offenen Port und ist verschlüsselt.
- **Format:** neuer Vertrag `contracts/gvhmr-stream` für Anfrage (Ausschnitt, Box, Brennweite, Zeit)
  und Antwort (Zeit des Bildes, 17 Punkte, dazu die SMPL-X-Parameter für später). Python und Swift
  schreiben ihn, das Web nicht.
- **Mac-App:** Wahl «Körper: MediaPipe | GVHMR (Pod)» in den Einstellungen des Trackings. MediaPipe
  läuft immer weiter: für den Ausschnitt, für Hände, Gesicht, Position und Höhe und als Rückfall. Kommt
  vom Pod länger als 1 s nichts, sendet die App wieder den Körper von MediaPipe, ohne Verzögerung.
- **Verzögerung:** Das ganze Livebild kommt 333 ms später auf der Bühne an, Hände und Gesicht passend
  dazu. Einstellbar (0 bis 30 Bilder), Standard 10.

## Betrachtete Alternativen

- **Bei MediaPipe bleiben:** keine Verzögerung, kein Pod, aber ungenauer, und Körperregeln und Prior
  brauchen weiter Pflege.
- **OnlineHMR (CVPR 2026):** von Haus aus live (KV-Cache), aber nur SMPL, ohne Lizenzdatei, laut Paper
  etwa 3 fps und auf 3DPW ungenauer als GVHMR (69.9 gegen 56.6 mm MPJPE).
- **GVHMR ohne Verzögerung (D = 0):** 25 statt 18 mm und fast doppelt so viel Zittern wie offline.
  Bleibt als Einstellung möglich.
- **SMPL-X-Drehungen direkt an die Bühne:** nutzt die Drehung der Glieder, die Punkte nicht tragen. Dafür
  bräuchte es ein neues Livebild-Format und eigene Arbeit in `smplx-avatar.ts`. Später, wenn der erste
  Schritt steht; der Pod schickt die Parameter darum schon mit.
- **Server direkt an die Bühne senden lassen:** spart einen Weg, aber der Pod müsste den Server erreichen
  (Tunnel, Login) und Hände und Gesicht kämen getrennt an.
- **Öffentlicher Port mit Token statt SSH-Tunnel:** nötig, wenn zwei Presenter von verschiedenen Laptops
  über das Internet senden. Verlangt eine Erweiterung von poddo (Ports). Erst, wenn es gebraucht wird.

## Folgen

- Der Pod läuft während einer Präsentation, etwa 0.89 $/h (RTX 4090). Ohne Pod geht alles wie heute.
- Jeder Laptop, der GVHMR nutzt, braucht den Tunnel, also heute den SSH-Schlüssel von poddo.
- Das Netzwerk zum Pod kommt zur Verzögerung dazu (geschätzt 50 bis 100 ms). Gesamt etwa 0.4 bis 0.5 s.
- Am Anfang einer Sitzung gibt es eine Einlaufzeit von etwa 3 s, bis der Puffer gefüllt ist.
- Die Box kommt aus MediaPipe statt aus YOLO wie beim Training von GVHMR, die Brennweite aus der
  Kamera. Beides muss im ersten Test geprüft werden.
- Vor dem Einbau in die App zu prüfen, mit dem Video aus PR #12: Wie stark ändern fp16 mit
  `torch.compile` und das Weglassen der Nachbearbeitung die Posen gegenüber der Simulation?

Reihenfolge:

1. Server auf dem Pod und ein Python-Client, der ein Video als Kamera abspielt: Genauigkeit gegen die
   Simulation, Rechenzeit, Verzögerung über den Tunnel.
2. Vertrag `gvhmr-stream`, Client in der Mac-App, Zusammensetzen mit Händen und Gesicht, Rückfall.
3. Test in der Mac-App mit `--video`, dann mit der Kamera auf der Bühne.

## Stand Schritt 1 (04.12.2026)

Server, Tunnel und Test-Client laufen (`scripts/pod-do/gvhmr_server.py`, `gvhmr_tunnel.py`,
`scripts/gvhmr-stream/client.py`). Test mit 40 s von `data/exavatar/beni/video.mp4`, abgespielt mit
27 Bildern pro Sekunde, Box aus MediaPipe, Pod mit **RTX A5000 in Montréal** (keine 4090 frei):

- Genauigkeit gegenüber der Simulation (D = 10, fp32, Box von YOLO, mit Nachbearbeitung): Gelenkwinkel
  im Mittel 4.2°, Ausrichtung 2.3° (p95 4.1°). fp16, `torch.compile`, Box aus MediaPipe und das Weglassen
  der Nachbearbeitung kosten also wenig.
- Rechenzeit pro Bild 28.7 ms (p95 29.8): JPEG 1.1, ViTPose 10.3, HMR2 12.6, Punkte 1.0, Netz 2.5,
  Dekodieren und SMPL-X auf der CPU 0.9. 95 % der Bilder bekommen eine Antwort.
- Verzögerung vom Senden bis zur Antwort im Median 534 ms (p95 634): 365 ms gewollt (10 Bilder bei
  27 fps), der Rest Rechnen, Warten und Netzwerk (Schweiz–Montréal etwa 100 ms hin und zurück).
- Gelernt: Für ein einzelnes Bild lohnt die GPU bei Dekodieren und SMPL-X nicht (zusammen 14 ms, auch
  kompiliert). Auf der CPU mit eigener Vorwärtskinematik unter 1 ms; die Punkte weichen höchstens
  1.3 mm vom ganzen Modell ab (Pose-Korrekturen fehlen).
- Offen: GPU und Region wählen (4090 in Europa wäre schneller und näher), poddo sucht heute die erste
  freie GPU in jeder Region.

## Stand Schritt 2 (04.12.2026)

Die Mac-App ist angebunden: `GvhmrClient` (Ausschnitt aus den Bildpunkten von MediaPipe, WebSocket,
neu verbinden), Puffer und Rückfall in `LiveTrackingSession` (`setGvhmr`, `pushGvhmr`), Wahl «Körper»,
Server und Verzögerung unter Tracking, Einstellungen, und unter «Status» die Quelle des Körpers. Test
`GvhmrLiveTests` mit 20 s des Videos durch Erkennung, Client und Sitzung gegen den Server auf dem Pod:
96 % der Bilder mit Person bekommen den Körper von GVHMR, 500 von 598 Livebildern kommen mit GVHMR,
die übrigen aus Einlauf und Bildern ohne Person mit MediaPipe. Offen ist Schritt 3, der Test mit
Kamera und Bühne.

## Hände und Kopf (04.12.2026)

GVHMR schätzt Nacken und Kopf mit, die Richtung des Kopfes (Nase, Ohren) kommt darum schon von GVHMR.
Finger, Mund und Mimik kommen weiter aus der Erkennung der App. Im Test mit der Webcam reicht das. Ein
eigenes Handmodell auf dem Pod (z. B. WiLoR, MANO, etwa 10 bis 15 ms mehr pro Bild) wird nicht verfolgt.

## Quellen

- PR #12 mit Simulation und Tempo-Messung, `scripts/pod-do/README.md`
- GVHMR: https://github.com/zju3dv/GVHMR, Paper: https://arxiv.org/abs/2409.06662
- OnlineHMR: https://arxiv.org/abs/2603.17355
- Verlauf 04.12.2026 in [`../verlauf.md`](../verlauf.md)
