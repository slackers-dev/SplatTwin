// Laedt TypeScript direkt mit Node (eingebautes Entfernen der Typen) und ergaenzt fehlende
// Endungen bei relativen Imports ('./vec' -> './vec.ts'), wie es Vite im Web tut.
// Gebraucht von core-math.ts, siehe dort.
import { existsSync } from 'node:fs';
import { registerHooks } from 'node:module';
import { fileURLToPath } from 'node:url';

registerHooks({
  resolve(specifier, context, nextResolve) {
    if ((specifier.startsWith('./') || specifier.startsWith('../')) && !/\.[cm]?[jt]s$/.test(specifier) && context.parentURL) {
      for (const ext of ['.ts', '/index.ts']) {
        const url = new URL(specifier + ext, context.parentURL);
        if (existsSync(fileURLToPath(url))) return nextResolve(url.href, context);
      }
    }
    return nextResolve(specifier, context);
  },
});
