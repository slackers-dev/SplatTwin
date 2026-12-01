"""MediaPipe-Landmarkenmodell (BlazePose heavy) nach CoreML fuer die Mac-App.

Weg: pose_landmarker_heavy.task (Zip) -> pose_landmarks_detector.tflite -> ONNX (tf2onnx) -> PyTorch
(onnx2torch) -> CoreML (coremltools). Prueft danach, dass CoreML dasselbe liefert wie TFLite.

Eingabe des CoreML-Modells: Bild "image", 256x256 RGB (der Ausschnitt um die Person).
Ausgaben: "landmarks" (1x195: 39 Punkte x, y, z in Pixeln des Ausschnitts, visibility- und
presence-Logit), "score" (1x1, Person im Ausschnitt) und "world" (1x117: 39 Punkte in Metern, Mitte
der Huefte als Ursprung).

Laeuft in einer eigenen Umgebung, nicht im Projekt-venv (siehe README in diesem Ordner):
    python convert.py <pose_landmarker_heavy.task> <ziel.mlpackage> [bild.jpg]

Mit einem Bild (Person in der Mitte, ganz sichtbar) vergleicht der Test CoreML und TFLite auf diesem
Bild; ohne nur auf Rauschen, dort sind die Punkte bedeutungslos und die Abweichung gross.
"""

import sys
import tempfile
import zipfile
from pathlib import Path

import coremltools as ct
import numpy as np
import onnx
import tensorflow as tf
import tf2onnx
import torch
from onnx2torch import convert
from PIL import Image

LANDMARKS_TFLITE = "pose_landmarks_detector.tflite"


class _Wrap(torch.nn.Module):
    """NCHW-Bild 0..1 rein, nur die drei benoetigten Ausgaben raus (Maske und Heatmap fallen weg)."""

    def __init__(self, model: torch.nn.Module) -> None:
        super().__init__()
        self.model = model

    def forward(self, image: torch.Tensor):
        out = self.model(image.permute(0, 2, 3, 1))
        return out[0], out[1], out[4]


def _tflite_outputs(tflite: Path, nhwc: np.ndarray) -> dict[str, np.ndarray]:
    it = tf.lite.Interpreter(model_path=str(tflite))
    it.allocate_tensors()
    it.set_tensor(it.get_input_details()[0]["index"], nhwc)
    it.invoke()
    return {d["name"]: it.get_tensor(d["index"]) for d in it.get_output_details()}


def main(task: Path, target: Path, image: Path | None = None) -> None:
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        with zipfile.ZipFile(task) as z:
            z.extract(LANDMARKS_TFLITE, work)
        tflite = work / LANDMARKS_TFLITE
        onnx_path = work / "landmarks.onnx"
        tf2onnx.convert.from_tflite(str(tflite), opset=13, output_path=str(onnx_path))

        wrapped = _Wrap(convert(onnx.load(str(onnx_path)))).eval()
        example = torch.rand(1, 3, 256, 256)
        with torch.no_grad():
            traced = torch.jit.trace(wrapped, example)

        ml = ct.convert(
            traced,
            inputs=[
                ct.ImageType(
                    name="image",
                    shape=(1, 3, 256, 256),
                    scale=1 / 255.0,
                    color_layout=ct.colorlayout.RGB,
                )
            ],
            outputs=[
                ct.TensorType(name="landmarks"),
                ct.TensorType(name="score"),
                ct.TensorType(name="world"),
            ],
            minimum_deployment_target=ct.target.macOS14,
            compute_precision=ct.precision.FLOAT16,
            convert_to="mlprogram",
        )
        ml.short_description = (
            "MediaPipe BlazePose heavy: 39 Landmarken auf einem 256x256-Ausschnitt"
        )
        ml.save(str(target))

        # Pruefen: CoreML bekommt 8 Bit, TFLite dasselbe als float. Mit Bild: mittiges Quadrat.
        if image:
            im = Image.open(image).convert("RGB")
            side = min(im.size)
            left, top = (im.width - side) // 2, (im.height - side) // 2
            pixels = np.asarray(
                im.crop((left, top, left + side, top + side)).resize(
                    (256, 256), Image.BILINEAR
                )
            )
        else:
            pixels = np.random.default_rng(1).integers(
                0, 256, (256, 256, 3), dtype=np.uint8
            )
        ref = _tflite_outputs(tflite, (pixels[None].astype(np.float32) / 255.0))
        got = ml.predict({"image": Image.fromarray(pixels)})
        d_lm = np.abs(
            got["landmarks"].reshape(-1, 5)[:, :3]
            - ref["Identity"].reshape(-1, 5)[:, :3]
        ).max()
        d_world = np.abs(got["world"] - ref["Identity_4"]).max()
        print(
            f"Abweichung zu TFLite: Landmarken {d_lm:.2f} px, Welt {d_world * 100:.2f} cm, "
            f"Score {got['score'].item():.3f} statt {ref['Identity_1'].item():.3f}"
        )
        print(f"Gespeichert: {target}")


if __name__ == "__main__":
    if len(sys.argv) not in (3, 4):
        sys.exit(
            "python convert.py <pose_landmarker_heavy.task> <ziel.mlpackage> [bild.jpg]"
        )
    main(
        Path(sys.argv[1]),
        Path(sys.argv[2]),
        Path(sys.argv[3]) if len(sys.argv) == 4 else None,
    )
