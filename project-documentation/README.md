# Projektdokumentation

Hier dokumentieren wir das Projekt selbst: wie es verläuft und was wir warum entschieden haben.
Wie der Code funktioniert, steht in [`../docs/`](../docs/).

| Ordner | Frage | Beispiel |
|---|---|---|
| `project-documentation/` | Was haben wir gemacht und warum? | Verlauf, Entscheidungen, Versuche, Notizen |
| `docs/` | Wie funktioniert es heute? | Architektur, Konventionen, Spickzettel, Drehbücher |

## Inhalt

- [`verlauf.md`](verlauf.md): was wann passiert ist, neueste Einträge oben
- [`versuche.md`](versuche.md): was wir ausprobiert haben und was nicht zum gezeigten Stand gehört
- [`entscheidungen/`](entscheidungen/): ein Dokument pro Entscheidung, nummeriert
- [`notizen/`](notizen/): längere Notizen und Pläne von früher, als Begründung aufbewahrt

### Notizen

| Notiz | Inhalt | Stand |
|---|---|---|
| [`smpl-avatar.md`](notizen/smpl-avatar.md) | Warum die Brush-Splats unscharf sind, der Weg zu SMPL-X | 02.12.2026 |
| [`stereo-tracking.md`](notizen/stereo-tracking.md) | Zwei-Kamera-Tracking, Rektifizierung, Tiefenfehler | 27.11.2026, in Teilen veraltet |
| [`genai-verfeinerung.md`](notizen/genai-verfeinerung.md) | Avatar mit generativer KI verfeinern, Recherche | 26.11.2026 |
| [`app-anforderungen.md`](notizen/app-anforderungen.md) | Anforderungen an die Mac- und iPhone-App | 19.11.2026, in Teilen veraltet |
| [`projektstruktur.md`](notizen/projektstruktur.md) | Plan für den Neuaufbau des Repos | 25.11.2026, umgesetzt |

### Entscheidungen

| Nr. | Entscheidung | Status | Datum |
|---|---|---|---|
| [0001](entscheidungen/0001-typescript-fuer-web.md) | Web-Teil in TypeScript mit Vite | angenommen | 25.11.2026 |
| [0002](entscheidungen/0002-python-als-paket-mit-uv.md) | Python als ein Paket in einem uv-Workspace | angenommen | 25.11.2026 |
| [0003](entscheidungen/0003-datenformate-als-vertraege.md) | Datenformate als JSON-Schema in `contracts/` | angenommen | 25.11.2026 |
| [0004](entscheidungen/0004-server-mit-fastapi.md) | Server mit FastAPI statt Standardbibliothek | angenommen | 25.11.2026 |
| [0005](entscheidungen/0005-sprache-im-code.md) | Bezeichner Englisch, Kommentare und Doku Deutsch | angenommen | 25.11.2026 |
| [0006](entscheidungen/0006-umbau-auf-einem-branch.md) | Umbau auf einem Branch, ohne `legacy/` | angenommen | 25.11.2026 |
| [0007](entscheidungen/0007-avatar-weg.md) | Avatar-Weg: SMPL-X mit ExAvatar | offen | 20.11.2026 |
| [0008](entscheidungen/0008-gpu-runner-pod-do.md) | GPU-Aufgaben mit pod-do auf RunPod | angenommen | 26.11.2026 |
| [0009](entscheidungen/0009-genai-verfeinerung.md) | Avatar offline mit generativer KI verfeinern | offen | 26.11.2026 |
| [0010](entscheidungen/0010-rektifizierung-als-messwerkzeug.md) | Rektifizierung als Messwerkzeug, kein dichtes Stereo | angenommen, Werkzeug entfernt mit 0016 | 27.11.2026 |
| [0011](entscheidungen/0011-hoehe-der-huefte-aus-dem-bild.md) | Höhe der Hüfte aus dem Kamerabild, Beine per IK | angenommen | 28.11.2026 |
| [0012](entscheidungen/0012-tracking-in-der-mac-app.md) | Live-Tracking in der Mac-App, Chrome nur noch für die Bühne | angenommen, in Teilen ersetzt durch 0013 und 0016 | 28.11.2026 |
| [0013](entscheidungen/0013-mediapipe-auf-ausschnitt-in-der-app.md) | Körper in der Mac-App mit MediaPipe auf einem Ausschnitt | angenommen, Umschalter entfernt mit 0016 | 30.11.2026 |
| [0014](entscheidungen/0014-koerperregeln-nach-dem-avatar.md) | Körperregeln mit Knochenlängen vom Avatar | angenommen | 30.11.2026 |
| [0015](entscheidungen/0015-gelernter-posen-prior.md) | Gelernter Posen-Prior aus der CMU-Bewegungsdatenbank | angenommen | 30.11.2026 |
| [0016](entscheidungen/0016-ein-weg-statt-zwei.md) | Ein Weg statt zwei: Aufnahme und Tracking nur noch in der Mac-App | angenommen | 03.12.2026 |
| [0017](entscheidungen/0017-gvhmr-live-ueber-den-pod.md) | Körper live mit GVHMR auf dem Pod, mit kurzer Verzögerung | angenommen | 04.12.2026 |
| [0018](entscheidungen/0018-regeln-fuer-die-haende.md) | Regeln für die Hände wie für den Körper | angenommen | 04.12.2026 |
| [0019](entscheidungen/0019-easymocap-live-zwei-kameras.md) | Körper live mit EasyMocap aus zwei Kameras, auf dem Mac | Versuch, Code entfernt am 17.12.2026 | 04.12.2026 |
| [0020](entscheidungen/0020-gelenkwinkel-von-gvhmr.md) | Gelenkwinkel von GVHMR direkt auf den Avatar | angenommen | 14.12.2026 |
| [0021](entscheidungen/0021-finger-mit-wilor.md) | Finger als MANO-Winkel aus WiLoR | angenommen | 14.12.2026 |

## Eine Entscheidung festhalten

1. [`entscheidungen/vorlage.md`](entscheidungen/vorlage.md) kopieren, nächste freie Nummer vergeben:
   `entscheidungen/0022-kurzer-titel.md`
2. Ausfüllen, Status `offen`, solange wir noch nicht entschieden haben
3. In die Tabelle oben eintragen
4. Ändert sich eine Entscheidung später, das alte Dokument nicht umschreiben: Status auf
   `ersetzt durch 00xx` setzen und ein neues anlegen

Festhalten lohnt sich bei allem, was man später nicht mehr aus dem Code ablesen kann: warum diese
Bibliothek, warum nicht die andere, welche Annahme dahintersteckt.

## Verlauf nachführen

Nach einem Meilenstein, einem Versuch oder einem Treffen einen kurzen Eintrag oben in
[`verlauf.md`](verlauf.md): Datum, was passiert ist, Links auf Commits, PRs oder Entscheidungen.
Auch Versuche, die nicht geklappt haben, gehören hinein.
