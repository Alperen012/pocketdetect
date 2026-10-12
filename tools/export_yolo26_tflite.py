"""Exports yolo26n.pt as NMS-free INT8 TFLite, one file per input size.

Run from the repo root (paths resolve from the current directory):

    python tools/export_yolo26_tflite.py            # 320 416 640 832
    python tools/export_yolo26_tflite.py 640        # just one size

Writes assets/models/yolo26n_int8_<size>.tflite. NMS is done in Dart, so the
export must stay NMS-free (end2end=False, nms=False).
"""

from __future__ import annotations

import shutil
import sys
from pathlib import Path

from ultralytics import YOLO

MODEL_NAME = "yolo26n.pt"
DEFAULT_SIZES = (320, 416, 640, 832)
SAVED_MODEL_DIR = Path.cwd() / "yolo26n_saved_model"
OUT_DIR = Path.cwd() / "assets" / "models"


def export(size: int) -> Path:
    produced = SAVED_MODEL_DIR / "yolo26n_int8.tflite"
    # Remove the previous size's output so a failed export cannot be mistaken
    # for a fresh one.
    produced.unlink(missing_ok=True)

    YOLO(MODEL_NAME).export(
        format="tflite",
        imgsz=size,
        int8=True,
        data="coco8.yaml",
        batch=1,
        device="cpu",
        end2end=False,
        nms=False,
    )

    if not produced.exists():
        raise RuntimeError(f"TFLite export output not found for imgsz={size}.")

    OUT_DIR.mkdir(parents=True, exist_ok=True)
    target = OUT_DIR / f"yolo26n_int8_{size}.tflite"
    shutil.copyfile(produced, target)
    return target


def main() -> None:
    sizes = tuple(int(a) for a in sys.argv[1:]) or DEFAULT_SIZES
    for size in sizes:
        print(f"Saved: {export(size)}")


if __name__ == "__main__":
    main()
