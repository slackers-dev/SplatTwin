// Hilfe fuer die Seiten mit 3D-Szene.
import type * as THREE from 'three';

/** Renderer und Kamera folgen der Fenstergroesse. */
export function fitToWindow(renderer: THREE.WebGLRenderer, camera: THREE.PerspectiveCamera, updateStyle = false): void {
  const resize = () => {
    renderer.setSize(innerWidth, innerHeight, updateStyle);
    camera.aspect = innerWidth / innerHeight;
    camera.updateProjectionMatrix();
  };
  addEventListener('resize', resize);
  resize();
}
