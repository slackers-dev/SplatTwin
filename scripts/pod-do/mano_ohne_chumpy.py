"""MANO_RIGHT.pkl ohne chumpy (auf dem Pod, im Lauf von poddo run wilor).

Die MANO-Datei von den MPI-Seiten enthaelt chumpy-Objekte. chumpy laeuft nicht mit numpy ab 1.24, das WiLoR
auf dem Pod braucht. Hier werden sie zu numpy-Arrays, ohne chumpy zu importieren. Laeuft mit dem numpy des
Pods, weil ein Pickle aus numpy 2 (numpy._core) unter numpy 1 nicht ladbar ist.

  python mano_ohne_chumpy.py mano_v1_2.zip mano_data/MANO_RIGHT.pkl
"""

from __future__ import annotations

import io
import pickle
import sys
import zipfile
from pathlib import Path

import numpy as np


class _Ch:
    def __setstate__(self, state):
        self.__dict__.update(state if isinstance(state, dict) else {})


class _Unpickler(pickle.Unpickler):
    def find_class(self, module, name):
        if module.startswith("chumpy"):
            return _Ch
        return super().find_class(module, name)


def _array(v: _Ch) -> np.ndarray:
    """chumpy-Wert als Array: Ch mit x, oder Auswahl a[idxs] in der Form preferred_shape (z. B. shapedirs)."""
    d = v.__dict__
    if "x" in d:
        return np.asarray(d["x"])
    inner = _array(d["a"]) if isinstance(d["a"], _Ch) else np.asarray(d["a"])
    return inner.ravel()[d["idxs"]].reshape(d["preferred_shape"])


def main() -> None:
    src, dst = Path(sys.argv[1]), Path(sys.argv[2])
    with zipfile.ZipFile(src) as z:
        name = next(n for n in z.namelist() if n.endswith("MANO_RIGHT.pkl"))
        data = _Unpickler(io.BytesIO(z.read(name)), encoding="latin1").load()
    out = {k: _array(v) if isinstance(v, _Ch) else v for k, v in data.items()}
    dst.parent.mkdir(parents=True, exist_ok=True)
    with open(dst, "wb") as f:
        pickle.dump(out, f, protocol=2)
    print(f"{dst}: {', '.join(sorted(out))}")


if __name__ == "__main__":
    main()
