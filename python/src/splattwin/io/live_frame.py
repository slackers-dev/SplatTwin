"""Binaerformat eines Livebilds schreiben, Byte fuer Byte wie web/src/live/protocol.ts (dort steht der Aufbau).

Damit kann Python eine Bewegung an die Buehne schicken (/ws/send), als kaeme sie aus der Mac-App.
Geprueft gegen dieselben Testdaten wie der Swift-Port (app/Kit/Tests/fixtures-gen/live-frames.json).
"""

import math
import struct
from collections.abc import Sequence
from dataclasses import dataclass, field

# Nur diese MediaPipe-Punkte braucht der Retargeter: Nase, Ohren, Arme, Beine, Zehen
BODY = (0, 7, 8, 11, 12, 13, 14, 15, 16, 23, 24, 25, 26, 27, 28, 31, 32)
VERSION = 2
NO_HEIGHT = -32768
SCALE = 10000  # 0,1 mm
HAND_POINTS = 21

Point = Sequence[float]
Points = Sequence[Point | None]


@dataclass
class LiveFrame:
    """Ein Bild wie in contracts/live-frame: Achsen des Avatars, Meter, Punkte relativ zur Huefte."""

    t: float  # ms auf einer fortlaufenden Uhr des Senders
    pts: Points = ()  # 33 Punkte von MediaPipe Pose, None = unbekannt
    pos: tuple[float, float] = (0.0, 0.0)  # Position am Boden (x, z)
    height: float | None = None  # Huefte relativ zum Stehen
    upper: bool = False
    mirror: bool = False
    hands: dict[str, Points | None] = field(default_factory=dict)  # "Left", "Right"
    face_q: Sequence[float] | None = None  # Kopfdrehung als Quaternion (x, y, z, w)
    jaw: float = 0.0  # Mund offen 0..1


def _int16(v: float) -> int:
    """Runden wie Math.round in JavaScript (bei Gleichstand nach oben), begrenzt auf i16."""
    return max(-32767, min(32767, math.floor(v + 0.5)))


def _full_hand(hand: Points | None) -> Points | None:
    """Hand nur, wenn alle 21 Punkte da sind."""
    ok = hand is not None and len(hand) == HAND_POINTS and all(p is not None for p in hand)
    return hand if ok else None


def encode_frame(f: LiveFrame) -> bytes:
    body = [f.pts[i] if i < len(f.pts) else None for i in BODY]
    left, right = _full_hand(f.hands.get("Left")), _full_hand(f.hands.get("Right"))
    face = f.face_q is not None and all(math.isfinite(x) for x in f.face_q)
    flags = f.upper | f.mirror << 1 | (left is not None) << 2 | (right is not None) << 3 | face << 4
    height = NO_HEIGHT if f.height is None or not math.isfinite(f.height) else _int16(f.height * 1000)
    mask = sum(1 << k for k, p in enumerate(body) if p is not None)
    points = [p for p in body if p is not None] + [p for h in (left, right) if h for p in h if p]
    out = struct.pack(
        "<BBIhhhI",
        VERSION,
        flags,
        math.floor(f.t + 0.5) & 0xFFFFFFFF,
        _int16(f.pos[0] * 1000),
        _int16(f.pos[1] * 1000),
        height,
        mask,
    )
    out += b"".join(struct.pack("<3h", *(_int16(c * SCALE) for c in p)) for p in points)
    if face and f.face_q is not None:
        jaw = math.floor(max(0.0, min(1.0, f.jaw)) * 255 + 0.5)
        out += struct.pack("<4hB", *(_int16(x * 32767) for x in f.face_q), jaw)
    return out
