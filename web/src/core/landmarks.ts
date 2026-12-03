// Koerperpunkte im Format von MediaPipe Pose (33 Punkte), wie sie die Mac-App im Live-Bild sendet.

/** Indizes von MediaPipe Pose, die im Projekt gebraucht werden. */
export const LM = {
  nose: 0, lEar: 7, rEar: 8,
  lSh: 11, rSh: 12, lEl: 13, rEl: 14, lWr: 15, rWr: 16,
  lHip: 23, rHip: 24, lKn: 25, rKn: 26, lAn: 27, rAn: 28, lToe: 31, rToe: 32,
} as const;
export type JointName = keyof typeof LM;
