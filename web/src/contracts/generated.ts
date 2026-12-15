// Erzeugt aus contracts/*.schema.json mit `npm run gen:contracts`. Nicht von Hand aendern.

/**
 * Metadatei einer Aufnahme: data/captures/<name>.json. Schreiben: die Mac-App. Lesen: splattwin process. Alle Zeiten in Sekunden im Video der Kamera a.
 */
export interface Capture {
  name: string;
  /**
   * Zeitmarken der Phasen. bgStart/bgEnd: leerer Raum, turnStart/turnEnd: Körperdrehung, faceStart/faceEnd: Gesichtsscan.
   */
  marks: {
    bgStart?: number;
    bgEnd?: number;
    turnStart?: number;
    turnEnd?: number;
    turnedDegrees?: number;
    faceStart?: number;
    faceEnd?: number;
    faceDegrees?: number;
    [k: string]: number | undefined;
  };
  /**
   * So viel später liegt ein Ereignis in Video b als in Video a.
   */
  offset: number;
  /**
   * Gespeicherte Videos je Kamera (a, b).
   */
  saved: {
    [k: string]: SavedVideo;
  };
  notes: string[];
  /**
   * Format des Browser-Rekorders (nur alte Aufnahmen aus dem Browser-Prototyp).
   */
  mime?: string;
  /**
   * Körpergrösse in Metern, legt den Massstab des Splats fest (nur Mac-App).
   */
  height?: number;
  /**
   * Nur beim Gesichtsscan als eigener Aufnahme: Name der Körper-Aufnahme, auf die der Kopf gehört.
   */
  body?: string;
  /**
   * Zusatzangaben der Mac-App (Kameras, Einstellungen), frei.
   */
  app?: {};
}
export interface SavedVideo {
  /**
   * Dateiname in data/captures/.
   */
  saved: string;
  width: number;
  height: number;
  seconds: number;
}

/**
 * Nachrichten zwischen Tracking (Mac-App, Test-Client scripts/easymocap-live/client.py) und dem EasyMocap-Server mit zwei Kameras (scripts/easymocap-live/server.py, Entscheidung 0019), WebSocket ws://<host>:8766/?delay=<bilder>. Alles als Text (JSON). Bildpunkte normiert und entzerrt (n = K^-1 * Pixel, wie CameraModel.normalize der App), darum Projektionsmatrizen ohne Kameradaten. Koordinaten der Antwort im System von Kamera A: Meter, x nach rechts im Bild, y nach unten, z von der Kamera weg (wie die Weltpunkte von MediaPipe).
 */
export type EasymocapStream = EasymocapRequest | EasymocapPose | EasymocapStatus;
/**
 * @minItems 3
 * @maxItems 3
 */
export type EasymocapXyz = [number, number, number];
/**
 * 17 Punkte in der Reihenfolge von BODY (web/src/live/protocol.ts): MediaPipe 0, 7, 8, 11, 12, 13, 14, 15, 16, 23, 24, 25, 26, 27, 28, 31, 32.
 *
 * @minItems 17
 * @maxItems 17
 */
export type EasymocapPoints17 = [
  EasymocapXyz,
  EasymocapXyz,
  EasymocapXyz,
  EasymocapXyz,
  EasymocapXyz,
  EasymocapXyz,
  EasymocapXyz,
  EasymocapXyz,
  EasymocapXyz,
  EasymocapXyz,
  EasymocapXyz,
  EasymocapXyz,
  EasymocapXyz,
  EasymocapXyz,
  EasymocapXyz,
  EasymocapXyz,
  EasymocapXyz
];

/**
 * Ein Bild aller Kameras zur selben Zeit, vom Tracking an den Server.
 */
export interface EasymocapRequest {
  /**
   * Aufnahmezeit von Kamera A beim Sender in ms (fortlaufende Uhr, nur Abstände zählen). Die Antwort trägt dieselbe Zahl.
   */
  t: number;
  /**
   * Pro Kamera (zuerst A) die 33 Körperpunkte von MediaPipe als [x, y, Sicherheit], x und y normiert und entzerrt. Sicherheit 0 = nicht sicher gesehen (ausserhalb des Bildes oder visibility unter 0.5). Andere Kameras als A auf die Aufnahmezeit von A umgerechnet.
   *
   * @minItems 2
   * @maxItems 4
   */
  views:
    | [
        [
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz
        ],
        [
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz
        ]
      ]
    | [
        [
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz
        ],
        [
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz
        ],
        [
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz
        ]
      ]
    | [
        [
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz
        ],
        [
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz
        ],
        [
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz
        ],
        [
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz,
          EasymocapXyz
        ]
      ];
  /**
   * Pro Kamera die Projektionsmatrix 3 x 4 zeilenweise für normierte Bildpunkte: A = [I | 0], B = [R | T] mit x_B = R x_A + T (StereoPose der App, T in Metern).
   *
   * @minItems 2
   * @maxItems 4
   */
  P:
    | [
        [number, number, number, number, number, number, number, number, number, number, number, number],
        [number, number, number, number, number, number, number, number, number, number, number, number]
      ]
    | [
        [number, number, number, number, number, number, number, number, number, number, number, number],
        [number, number, number, number, number, number, number, number, number, number, number, number],
        [number, number, number, number, number, number, number, number, number, number, number, number]
      ]
    | [
        [number, number, number, number, number, number, number, number, number, number, number, number],
        [number, number, number, number, number, number, number, number, number, number, number, number],
        [number, number, number, number, number, number, number, number, number, number, number, number],
        [number, number, number, number, number, number, number, number, number, number, number, number]
      ];
}
/**
 * Körper eines Bildes vom Server an das Tracking, delay Bilder nach dessen Anfrage. pts: die 17 Punkte des angepassten SMPL-Körpers, Ursprung Mitte der Hüfte. abs: dieselben Punkte im System von Kamera A (für die Vorschau und die Lage im Raum).
 */
export interface EasymocapPose {
  type: "pose";
  /**
   * t der Anfrage dieses Bildes.
   */
  t: number;
  pts: EasymocapPoints17;
  abs: EasymocapPoints17;
  smpl: EasymocapSmpl;
  /**
   * Triangulierte Punkte (BODY25) im neuesten Bild.
   */
  nTri?: number;
  /**
   * Mittlerer Abstand des Körpers zu den triangulierten Punkten dieses Bildes in Metern.
   */
  err?: number;
  /**
   * Rechenzeit des Servers für das letzte Bild in ms.
   */
  ms: number;
  /**
   * Aufteilung von ms nach Schritten (tri, shape, fit), zur Diagnose.
   */
  parts?: {
    [k: string]: number;
  };
}
/**
 * SMPL wie bei EasyMocap im System von Kamera A: poses (72, die ersten 3 sind 0), shapes (10), Rh (Drehung um den Ursprung, Achse-Winkel), Th (Verschiebung).
 */
export interface EasymocapSmpl {
  /**
   * @minItems 72
   * @maxItems 72
   */
  poses: [
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number
  ];
  /**
   * @minItems 10
   * @maxItems 10
   */
  shapes: [number, number, number, number, number, number, number, number, number, number];
  Rh: EasymocapXyz;
  Th: EasymocapXyz;
}
/**
 * Meldung des Servers: bereit (nach dem Verbinden), Einlaufen (Fenster noch kürzer als delay), verloren (zu wenige Punkte beider Kameras) oder Fehler.
 */
export interface EasymocapStatus {
  type: "status";
  state: "ready" | "warmup" | "lost" | "error";
  /**
   * t der Anfrage, zu der die Meldung gehört (bei warmup und lost).
   */
  t?: number;
  delay?: number;
  nTri?: number;
  message?: string;
}

/**
 * Nachrichten zwischen Tracking (Mac-App, Test-Client scripts/gvhmr-stream/) und dem GVHMR-Server auf dem Pod (scripts/pod-do/gvhmr_server.py, Entscheidung 0017), WebSocket ws://<host>:8765/?delay=<bilder>. Anfrage: binär, u32 Länge des Kopfs (Little Endian), Kopf als JSON (request), danach der Ausschnitt als JPEG (256 x 256, RGB), dahinter die Hand-Ausschnitte aus hands (je bytes lang, in dieser Reihenfolge). Antwort: Text, JSON (pose oder status). Koordinaten der Punkte wie die Weltpunkte von MediaPipe: Meter, Ursprung Mitte der Hüfte, x nach rechts im Bild, y nach unten, z von der Kamera weg.
 */
export type GvhmrStream = Request | Pose | Status;
/**
 * @minItems 3
 * @maxItems 3
 */
export type Xyz = [number, number, number];

/**
 * Kopf eines Bildes vom Tracking an den Server.
 */
export interface Request {
  /**
   * Aufnahmezeit beim Sender in ms (fortlaufende Uhr, nur Abstände zählen). Die Antwort trägt dieselbe Zahl.
   */
  t: number;
  /**
   * Quadrat des Ausschnitts im ganzen Bild [Mitte x, Mitte y, Seitenlänge] in Pixeln, wie bbx_xys von GVHMR.
   *
   * @minItems 3
   * @maxItems 3
   */
  box: [number, number, number];
  /**
   * Brennweite in Pixeln des ganzen Bildes, null = aus der Diagonale schätzen wie GVHMR.
   */
  f: number | null;
  /**
   * Breite und Höhe des ganzen Bildes in Pixeln.
   *
   * @minItems 2
   * @maxItems 2
   */
  size: [number, number];
  /**
   * Hand-Ausschnitte für die Finger (Entscheidung 0021), optional. Je Hand ein Quadrat doppelt so gross wie die Hand, 256 x 256 als JPEG, hinter dem Ausschnitt der Person.
   *
   * @maxItems 2
   */
  hands?:
    | []
    | [
        {
          /**
           * Hand der Person (nicht Bildseite).
           */
          side: "left" | "right";
          /**
           * Hand im ganzen Bild [Mitte x, Mitte y, Seitenlänge] in Pixeln; der Ausschnitt ist doppelt so gross.
           *
           * @minItems 3
           * @maxItems 3
           */
          box: [number, number, number];
          /**
           * Länge des JPEG in Bytes.
           */
          bytes: number;
        }
      ]
    | [
        {
          /**
           * Hand der Person (nicht Bildseite).
           */
          side: "left" | "right";
          /**
           * Hand im ganzen Bild [Mitte x, Mitte y, Seitenlänge] in Pixeln; der Ausschnitt ist doppelt so gross.
           *
           * @minItems 3
           * @maxItems 3
           */
          box: [number, number, number];
          /**
           * Länge des JPEG in Bytes.
           */
          bytes: number;
        },
        {
          /**
           * Hand der Person (nicht Bildseite).
           */
          side: "left" | "right";
          /**
           * Hand im ganzen Bild [Mitte x, Mitte y, Seitenlänge] in Pixeln; der Ausschnitt ist doppelt so gross.
           *
           * @minItems 3
           * @maxItems 3
           */
          box: [number, number, number];
          /**
           * Länge des JPEG in Bytes.
           */
          bytes: number;
        }
      ];
}
/**
 * Körper eines Bildes vom Server an das Tracking, delay Bilder nach dessen Anfrage.
 */
export interface Pose {
  type: "pose";
  /**
   * t der Anfrage dieses Bildes.
   */
  t: number;
  /**
   * 17 Punkte in der Reihenfolge von BODY (web/src/live/protocol.ts): MediaPipe 0, 7, 8, 11, 12, 13, 14, 15, 16, 23, 24, 25, 26, 27, 28, 31, 32.
   *
   * @minItems 17
   * @maxItems 17
   */
  pts: [Xyz, Xyz, Xyz, Xyz, Xyz, Xyz, Xyz, Xyz, Xyz, Xyz, Xyz, Xyz, Xyz, Xyz, Xyz, Xyz, Xyz];
  /**
   * Dieselben 17 Punkte ins ganze Bild projiziert, x und y 0..1 von oben links wie die Bildpunkte von MediaPipe (für die Vorschau der App).
   *
   * @minItems 17
   * @maxItems 17
   */
  img?: [
    [number, number],
    [number, number],
    [number, number],
    [number, number],
    [number, number],
    [number, number],
    [number, number],
    [number, number],
    [number, number],
    [number, number],
    [number, number],
    [number, number],
    [number, number],
    [number, number],
    [number, number],
    [number, number],
    [number, number]
  ];
  /**
   * SMPL-X im Kamerasystem (Achse-Winkel), für später (Drehungen direkt an die Bühne).
   */
  smplx: {
    /**
     * @minItems 3
     * @maxItems 3
     */
    global_orient: [number, number, number];
    /**
     * @minItems 63
     * @maxItems 63
     */
    body_pose: [
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number,
      number
    ];
    /**
     * @minItems 10
     * @maxItems 10
     */
    betas: [number, number, number, number, number, number, number, number, number, number];
    transl: Xyz;
  };
  /**
   * Finger desselben Bildes aus WiLoR (MANO, linke Hand zurückgespiegelt), nur wenn die Anfrage Hand-Ausschnitte hatte und der Server sie rechnen konnte.
   */
  mano?: {
    left?: {
      /**
       * Drehmatrix des Handgelenks im Kamerasystem (OpenCV), 9 Werte zeilenweise.
       *
       * @minItems 9
       * @maxItems 9
       */
      global_orient: [number, number, number, number, number, number, number, number, number];
      /**
       * 15 Fingergelenke lokal als Drehmatrizen, je 9 Werte zeilenweise, Reihenfolge von MANO.
       *
       * @minItems 135
       * @maxItems 135
       */
      hand_pose: [
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number
      ];
    } | null;
    right?: {
      /**
       * Drehmatrix des Handgelenks im Kamerasystem (OpenCV), 9 Werte zeilenweise.
       *
       * @minItems 9
       * @maxItems 9
       */
      global_orient: [number, number, number, number, number, number, number, number, number];
      /**
       * 15 Fingergelenke lokal als Drehmatrizen, je 9 Werte zeilenweise, Reihenfolge von MANO.
       *
       * @minItems 135
       * @maxItems 135
       */
      hand_pose: [
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number,
        number
      ];
    } | null;
  };
  /**
   * Rechenzeit des Servers für das letzte Bild in ms.
   */
  ms: number;
  /**
   * Aufteilung von ms nach Schritten (jpeg, vitpose, hmr2, punkte, netz, dekodieren, smplx, wilor), zur Diagnose.
   */
  parts?: {
    [k: string]: number;
  };
}
/**
 * Meldung des Servers: bereit (nach dem Verbinden), Einlaufen (Puffer noch kürzer als delay) oder Fehler.
 */
export interface Status {
  type: "status";
  state: "ready" | "warmup" | "error";
  delay?: number;
  message?: string;
}

/**
 * Kameradaten unabhängig von der Auflösung: fx und cx bezogen auf die Bildbreite, fy und cy auf die Bildhöhe. Schreiben: Schachbrett-Kalibrierung (Server) und App-Kameras (app-bridge). Lesen: Tracking.
 */
export interface Intrinsics {
  fx: number;
  fy: number;
  cx: number;
  cy: number;
  /**
   * OpenCV-Verzeichnung k1, k2, p1, p2, k3. App-Kameras: Nullen, das Bild ist bereits entzerrt.
   *
   * @minItems 5
   * @maxItems 5
   */
  dist: [number, number, number, number, number];
  /**
   * Auflösung, bei der gemessen wurde (Pixel).
   */
  width: number;
  height: number;
  /**
   * Horizontaler Öffnungswinkel in Grad.
   */
  fovX: number;
  /**
   * Vertikaler Öffnungswinkel in Grad.
   */
  fovY: number;
  /**
   * Rückprojektionsfehler in Pixeln (Schachbrett).
   */
  rms?: number;
  /**
   * Anzahl verwendeter Ansichten des Schachbretts.
   */
  views?: number;
  /**
   * App-Kameras: device (vom Gerät gemessen) oder fov (aus dem Öffnungswinkel).
   */
  source?: string;
  /**
   * App-Kameras: corrected, uncorrected oder unknown.
   */
  distortion?: string;
}

export type Hand = ([number, number, number] | null)[] | null;

/**
 * Ein Bild des Live-Trackings, nur Punkte und kein Video. Schreiben: Tracking-Seite, Lesen: Bühne und Regie. Übertragen wird es binär über WebSockets (/ws/send, /ws/stage), Format in web/src/live/protocol.ts; dieses Schema beschreibt das entpackte Bild. Name und Splat-Lauf des Presenters stehen in stage-meta. Koordinaten wie im Avatar (three.js, Meter, relativ zur Hüfte).
 */
export interface LiveFrame {
  /**
   * Zeitpunkt beim Sender in ms auf einer fortlaufenden Uhr des Senders (nur Abstände zählen).
   */
  t: number;
  /**
   * Nur Oberkörper: Hüfte und Beine stehen still.
   */
  upper: boolean;
  mirror: boolean;
  /**
   * Position des Avatars am Boden [x, z] in Metern.
   *
   * @minItems 2
   * @maxItems 2
   */
  pos: [number, number];
  /**
   * Höhe der Hüfte relativ zum aufrechten Stehen in Metern (in die Knie: negativ, Sprung: positiv), null wenn unbekannt oder ausgeschaltet. Der Avatar steht auf dieser Höhe, die Beine knicken ein.
   */
  height: number | null;
  /**
   * 33 Gelenke von MediaPipe Pose, null = unbekannt. Übertragen werden nur die 17, die der Avatar braucht.
   *
   * @minItems 33
   * @maxItems 33
   */
  pts: ([number, number, number] | null)[];
  hands: {
    Left: Hand;
    Right: Hand;
  };
  /**
   * Kopf und Mund aus dem Gesichtsmodell: Drehung des Kopfes als Quaternion [x, y, z, w] in den Achsen des Avatars (Blick in die Kamera = keine Drehung) und jaw = Mund offen 0..1. null ohne Gesicht (z. B. von hinten): Der Kopf folgt dann Nase und Ohren.
   */
  face: null | {
    /**
     * @minItems 4
     * @maxItems 4
     */
    q: [number, number, number, number];
    jaw: number;
  };
  /**
   * Gelenkwinkel des Körpers aus SMPL-X (nur mit GVHMR, Entscheidung 0020): Drehung der 22 Gelenke Becken bis Handgelenke in der Reihenfolge von SMPL-X, je als Quaternion [x, y, z, w] in den Achsen des Avatars gegenüber der Ruhehaltung von SMPL-X (Blick +z). Die Bühne dreht damit die Knochen direkt, auch um ihre Längsachse. Fehlt ohne GVHMR.
   *
   * @minItems 22
   * @maxItems 22
   */
  rot?: [number, number, number, number][];
  /**
   * Fingerwinkel aus MANO (WiLoR, Entscheidung 0021): je Hand 16 Drehungen, Handgelenk und 15 Fingerglieder in der Reihenfolge von SMPL-X (Zeige-, Mittel-, Klein-, Ringfinger, Daumen, je 3 Glieder), als Quaternion [x, y, z, w] in den Achsen des Avatars gegenüber der Ruhehaltung von SMPL-X (flache Hand). Hat Vorrang vor den Handpunkten. null = für diese Hand keine Winkel.
   */
  handRot?: {
    Left: null | [number, number, number, number][];
    Right: null | [number, number, number, number][];
  };
}

/**
 * @minItems 3
 * @maxItems 3
 */
export type Vec3 = [number, number, number];

/**
 * data/runs/<lauf>/rig.json: Gelenke der Person im Splat, in Weltkoordinaten (siehe run-splat). Schreiben: Pipeline (rig). Lesen: Splat-Avatar.
 */
export interface RunRig {
  joints: {
    [k: string]: Vec3;
  };
  /**
   * Woher jedes Gelenk stammt: aus mehreren Bildern trianguliert oder ersatzweise aus einem Bild.
   */
  source: {
    [k: string]: "trianguliert" | "ein Bild";
  };
}

/**
 * data/runs/<lauf>/smplx.json: SMPL-X-Skelett eines Avatars von LHM++, in Weltkoordinaten (siehe run-splat, Füsse bei y = 0). Die Gewichte stehen daneben in smplx_skin.bin: count x 4 Gelenk-Indizes (uint8), danach count x 4 Gewichte (uint8, 0 bis 255, Summe etwa 255), in der Reihenfolge der Kleckse in splat.ply. Schreiben: scripts/pod-do/lhm_zum_viewer.py. Lesen: Splat-Avatar.
 */
export interface RunSmplx {
  /**
   * Die 55 Gelenke von SMPL-X in der Haltung von splat.ply (Becken, Hüften, Wirbelsäule, Knie, ..., Hände).
   *
   * @minItems 55
   * @maxItems 55
   */
  joints: [
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number],
    [number, number, number]
  ];
  /**
   * Elterngelenk jedes Gelenks, -1 für das Becken.
   *
   * @minItems 55
   * @maxItems 55
   */
  parents: [
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number,
    number
  ];
  /**
   * Anzahl Kleckse in splat.ply und smplx_skin.bin.
   */
  count: number;
}

/**
 * data/runs/<lauf>/splat.json: bildet die Koordinaten von splat.ply (COLMAP) auf die Welt ab. Welt: Meter, y oben, Füsse bei y = 0, Person schaut nach +z. Schreiben: Pipeline (align). Lesen: Viewer, Avatar, Rig, merge-head.
 */
export interface RunSplat {
  /**
   * 4x4, zeilenweise: matrix[zeile][spalte].
   *
   * @minItems 4
   * @maxItems 4
   */
  matrix: [
    [number, number, number, number],
    [number, number, number, number],
    [number, number, number, number],
    [number, number, number, number]
  ];
  /**
   * Körpergrösse in Metern, aus der der Massstab folgt.
   */
  height: number;
}

/**
 * Name und Splat-Lauf eines Presenters auf der Bühne. Schreiben: Tracking-Seite (Text über /ws/send, nur bei Änderung). Lesen: Bühne und Regie (/ws/stage), damit sie den Splat schon vor dem ersten Bild laden. Der Server merkt sich den letzten Stand pro Platz in data/stage/seats.json.
 */
export interface StageMeta {
  /**
   * Angezeigter Name, leer = «Platz A» bzw. «Platz B».
   */
  name: string;
  /**
   * Lauf, dessen Splat die Tracking-Seite zeigt, leer = nur Roboter.
   */
  run: string;
}

/**
 * Stand der Folien auf der Bühne. Schreiben: Server (nach POST /api/slides und /api/slide aus der Regie). Lesen: Bühne und Regie (/ws/stage). Das PDF liegt unter /stage/slides.pdf?v=<doc>, gespeichert in data/stage/.
 */
export interface StageSlides {
  /**
   * Kennung der hochgeladenen Fassung, null = keine Folien.
   */
  doc: string | null;
  /**
   * Aktuelle Folie, ab 1.
   */
  page: number;
  /**
   * Anzahl Folien, 0 = noch unbekannt (die Regie meldet sie nach dem Laden).
   */
  pages: number;
  /**
   * Dateiname beim Hochladen.
   */
  name?: string;
}
