// Haende des Avatars: je Koerperseite 21 Punkte oder null, Left/Right aus Sicht der Person.

export const SIDES = ['Left', 'Right'] as const;
export type Side = (typeof SIDES)[number];
export type Hands<T> = Record<Side, T | null>;
