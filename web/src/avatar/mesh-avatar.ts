// Mesh-Avatar: ein fertiges Netz mit Skelett (avatar.glb im Lauf, z. B. von Avaturn) statt eines Splats.
//
// Das Skelett heisst wie bei Mixamo (Hips, LeftArm, ...), mit oder ohne Praefix "mixamorig". Derselbe
// Retargeter wie beim Roboter dreht es deshalb direkt aus den getrackten Punkten, in welcher Ruhehaltung
// (T oder A) und mit welchen Proportionen es auch kommt. Wie das SMPL-X-Skelett haengt es als Mitlaeufer
// am Retargeter des Roboters: Seiten und Buehne rufen weiter nur den Roboter auf.
// Hat das Netz den Blendshape jawOpen (ARKit), oeffnet der Retargeter damit den Mund.
import * as THREE from 'three';
import { GLTFLoader } from 'three/addons/loaders/GLTFLoader.js';
import { Retargeter } from './retarget';
import { type SplatAvatar, splatAvatar } from './splat-view';

/** Datei im Ordner des Laufs. Gibt es sie, zeigt die Buehne das Netz statt Splat und Roboter. */
export const MESH_FILE = 'avatar.glb';

// Laenge der Fingerkuppe im Verhaeltnis zum Glied davor.
const TIP_LENGTH = 0.8;
const LAST_FINGER_BONE = /Hand(Thumb|Index|Middle|Ring|Pinky)3$/;

/**
 * Mixamo hat am Ende jedes Fingers einen Knochen ohne Gewichte (z. B. LeftHandIndex4): daran liest der
 * Retargeter ab, wohin das letzte Glied zeigt. Avaturn laesst ihn weg, das letzte Glied bliebe starr.
 * Hier wird er ergaenzt, in Verlaengerung des Glieds davor. Gibt die Anzahl neuer Knochen zurueck.
 */
export function addFingerTips(model: THREE.Object3D): number {
  const bones = new Map<string, THREE.Bone>();
  model.traverse((o) => {
    if ((o as THREE.Bone).isBone) bones.set(o.name, o as THREE.Bone);
  });
  let added = 0;
  for (const [name, last] of bones) {
    const tipName = name.slice(0, -1) + '4';
    if (!LAST_FINGER_BONE.test(name) || bones.has(tipName)) continue;
    const tip = new THREE.Bone();
    tip.name = tipName;
    // last.position ist die Strecke vom Glied davor, in dessen Achsen: in die eigenen Achsen drehen.
    tip.position.copy(last.position).applyQuaternion(last.quaternion.clone().invert()).multiplyScalar(TIP_LENGTH);
    last.add(tip);
    added++;
  }
  return added;
}

/** Netz fuer die Buehne vorbereiten: Schatten, Fingerkuppen. */
export function prepareMeshModel(model: THREE.Object3D): THREE.Object3D {
  model.traverse((o) => {
    const mesh = o as THREE.Mesh;
    if (!mesh.isMesh) return;
    mesh.castShadow = true;
    // Die Huelle eines Netzes mit Skelett gilt nur fuer die Ruhehaltung: nie wegschneiden.
    mesh.frustumCulled = false;
  });
  addFingerTips(model);
  return model;
}

/** avatar.glb eines Laufs laden (base wie runUrl). null: der Lauf hat keinen Mesh-Avatar. */
export async function fetchMeshModel(base: string): Promise<THREE.Object3D | null> {
  const r = await fetch(base + MESH_FILE);
  if (!r.ok) return null;
  const gltf = await new GLTFLoader().parseAsync(await r.arrayBuffer(), base);
  return prepareMeshModel(gltf.scene);
}

function materials(model: THREE.Object3D): THREE.Material[] {
  const all = new Set<THREE.Material>();
  model.traverse((o) => {
    const mesh = o as THREE.Mesh;
    if (mesh.isMesh) for (const m of ([] as THREE.Material[]).concat(mesh.material)) all.add(m);
  });
  return [...all];
}

/**
 * Haengt das Netz neben den Roboter (gleiche Gruppe, z. B. Platz auf der Buehne) und laesst es dessen
 * Punkte mitbekommen. Die Ansicht (Netz, Roboter oder Roboter als Schleier darueber) wie beim Splat.
 */
export function meshAvatar(scene: THREE.Scene, retargeter: Retargeter, model: THREE.Object3D): SplatAvatar {
  const parent = retargeter.model.parent ?? scene;
  parent.add(model);
  parent.updateMatrixWorld(true);
  let follower: Retargeter;
  try {
    follower = new Retargeter(model);
  } catch (err) {
    model.removeFromParent(); // Skelett passt nicht: der Roboter bleibt
    throw err;
  }
  follower.place(retargeter.model.position.x, retargeter.model.position.z);
  retargeter.followers.push(follower);

  const mats = materials(model);
  const wasTransparent = new Map(mats.map((m) => [m, m.transparent]));
  let vertices = 0;
  model.traverse((o) => {
    vertices += (o as THREE.Mesh).isMesh ? ((o as THREE.Mesh).geometry.attributes.position?.count ?? 0) : 0;
  });
  // Was splatAvatar schaltet: sichtbar und Deckkraft, hier fuer alle Materialien des Netzes.
  const shown = {
    get visible(): boolean {
      return model.visible;
    },
    set visible(on: boolean) {
      model.visible = on;
    },
    get opacity(): number {
      return mats[0]?.opacity ?? 1;
    },
    set opacity(opacity: number) {
      for (const m of mats) {
        m.transparent = opacity < 1 || wasTransparent.get(m) === true;
        m.opacity = opacity;
        m.needsUpdate = true;
      }
    },
  };

  return splatAvatar(retargeter, shown, vertices, () => {
    retargeter.followers.splice(retargeter.followers.indexOf(follower), 1);
    model.removeFromParent();
    model.traverse((o) => {
      if ((o as THREE.Mesh).isMesh) (o as THREE.Mesh).geometry.dispose();
    });
    for (const m of mats) {
      for (const value of Object.values(m)) if ((value as THREE.Texture | null)?.isTexture) (value as THREE.Texture).dispose();
      m.dispose();
    }
  });
}
