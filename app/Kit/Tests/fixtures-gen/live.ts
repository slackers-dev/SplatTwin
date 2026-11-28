// Golden-Fixture fuer den Swift-Port von web/src/live/protocol.ts (SplattwinKit/Live/LiveProtocol.swift).
// Kodiert feste Eingaben mit encodeFrame und schreibt Eingabe und Bytes (Base64) nach live-frames.json;
// LiveSenderTests prueft, dass Swift genau dieselben Bytes erzeugt.
//
//   cd web && npx vite-node ../app/Kit/Tests/fixtures-gen/live.ts
//   (oder ohne vite-node: node ../app/Kit/Tests/fixtures-gen/live.ts, ab Node 23 mit eingebautem TypeScript)
import { readFileSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { encodeFrame, type FrameInput } from '../../../../web/src/live/protocol.ts';

type P = [number, number, number] | null;
const here = dirname(fileURLToPath(import.meta.url));
const root = join(here, '../../../..');

// Feste Zufallsfolge (LCG), damit die Fixture bei jedem Lauf gleich ist.
let seed = 12345;
const rand = () => {
  seed = (seed * 1103515245 + 12345) % 2147483648;
  return seed / 2147483648;
};
// Werte genau auf halben Schritten (0,05 mm), damit die Rundung bei Gleichstand geprueft wird
const tie = () => (Math.floor(rand() * 4000) - 2000 + 0.5) / 10000;
const point = (): P => [tie(), rand() * 2 - 1, -rand()];
const points = (n: number, gaps = 0): P[] => Array.from({ length: n }, () => (rand() < gaps ? null : point()));

const example = JSON.parse(readFileSync(join(root, 'contracts/examples/live-frame.json'), 'utf8')) as FrameInput;

const cases: { name: string; input: FrameInput }[] = [
  { name: 'example', input: example },
  {
    name: 'full',
    input: {
      t: 987654.5,
      upper: true,
      mirror: true,
      pos: [-0.0025, 0.0025],
      height: 0.1235,
      pts: points(33),
      hands: { Left: points(21), Right: points(21) },
      face: { q: [0.1, -0.2, 0.3, 0.9273618495495703], jaw: 0.5 },
    },
  },
  {
    name: 'empty',
    input: { t: 0, upper: false, mirror: false, pos: [0, 0], height: null, pts: [], hands: { Left: null, Right: null }, face: null },
  },
  {
    name: 'gaps',
    input: {
      t: 4294967296 + 7.5,
      upper: false,
      mirror: true,
      pos: [1.5, -2.25],
      height: -0.0005,
      pts: points(33, 0.4),
      // eine Luecke in der Hand: Hand faellt weg
      hands: { Left: [...points(20), null], Right: points(21) },
      face: { q: [0, 0, 0, 1], jaw: 1.7 },
    },
  },
  {
    name: 'clamp',
    input: {
      t: -3.5,
      upper: true,
      mirror: false,
      pos: [40, -40],
      height: 100,
      pts: Array.from({ length: 33 }, (_, i): P => [5 * (i % 3) - 5, -4, 3.27675]),
      hands: { Left: points(21), Right: null },
      face: { q: [-1.2, 1.2, -0.5, 0.5], jaw: -0.2 },
    },
  },
  {
    name: 'random',
    input: {
      t: rand() * 1e7,
      upper: false,
      mirror: false,
      pos: [rand() * 6 - 3, rand() * 6 - 3],
      height: rand() - 0.5,
      pts: points(33, 0.2),
      hands: { Left: null, Right: points(21) },
      face: { q: [rand(), rand(), rand(), rand()], jaw: rand() },
    },
  },
];

const out = cases.map(({ name, input }) => ({
  name,
  input,
  base64: Buffer.from(encodeFrame(input)).toString('base64'),
}));
const file = join(here, 'live-frames.json');
writeFileSync(file, JSON.stringify({ generator: 'app/Kit/Tests/fixtures-gen/live.ts', cases: out }, null, 1) + '\n');
console.log(`${out.length} Bilder nach ${file}`);
