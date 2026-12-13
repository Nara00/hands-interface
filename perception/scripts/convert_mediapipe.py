"""Convert the official MediaPipe hand models to Core ML variants, one variable at a time.

    uv run --extra convert python scripts/convert_mediapipe.py --model landmark --name lm_fp16_b1
    uv run --extra convert python scripts/convert_mediapipe.py --model landmark --batch 2 --name lm_fp16_b2
    uv run --extra convert python scripts/convert_mediapipe.py --model landmark --input image --name lm_fp16_img

Source of truth is ``models/mediapipe/hand_landmarker.task`` (Google, Apache-2.0). Every output is
verified against the PyTorch graph and, when the TFLite interpreter is available, against the
original TFLite model, and is recorded in ``models/coreml/manifest.json`` with the exact options.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import shutil
import time
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
TASK = ROOT / "models" / "mediapipe" / "hand_landmarker.task"
OUT = ROOT / "models" / "coreml"
TFLITE_NAME = {"detector": "hand_detector.tflite", "landmark": "hand_landmarks_detector.tflite"}
SIZE = {"detector": 192, "landmark": 224}


def sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--model", choices=("detector", "landmark"), required=True)
    ap.add_argument("--name", required=True, help="output name (models/coreml/<name>.mlpackage)")
    ap.add_argument("--precision", choices=("fp16", "fp32"), default="fp16")
    ap.add_argument("--batch", type=int, default=1, help="static batch size (tensor input only)")
    ap.add_argument("--input", choices=("tensor", "image"), default="tensor",
                    help="tensor: float32 NHWC in [0,1] (as fasthands). image: RGB pixel buffer, scaled in-model")
    ap.add_argument("--size", type=int, default=None, help="override the input resolution (experimental)")
    ap.add_argument("--keep-outputs", nargs="*", default=None, help="keep only these output tensors")
    ap.add_argument("--target", default="macOS14", help="coremltools deployment target, e.g. macOS13, macOS14, iOS17, iOS18")
    ap.add_argument("--task", type=Path, default=TASK)
    args = ap.parse_args()

    import coremltools as ct
    import torch

    from aircontrol.convert.tflite_extract import describe, extract_graph, read_task_models
    from aircontrol.convert.tflite_torch import TFLiteModule

    buf = read_task_models(args.task)[TFLITE_NAME[args.model]]
    graph = extract_graph(buf)
    size = args.size or SIZE[args.model]
    if args.input == "image" and args.batch != 1:
        raise SystemExit("Core ML image inputs are batch 1; use --input tensor with --batch")
    if args.size and args.size != SIZE[args.model]:
        # SAME padding and reshapes are resolved from the recorded tensor shapes, so a different
        # resolution needs those shapes rescaled. Refuse rather than silently produce a wrong graph.
        raise SystemExit("--size other than the native resolution is not implemented yet")

    module = TFLiteModule(graph, nchw_input=args.input == "image", keep_outputs=args.keep_outputs).eval()
    names = module.output_names
    nhwc = (args.batch, size, size, 3)
    torch.manual_seed(0)
    example_nhwc = torch.rand(nhwc)
    example = example_nhwc.permute(0, 3, 1, 2).contiguous() if args.input == "image" else example_nhwc
    with torch.no_grad():
        ref = [t.numpy() for t in module(example)]
        traced = torch.jit.trace(module, example, strict=False)

    if args.input == "image":
        inputs = [ct.ImageType(name="image", shape=(1, 3, size, size), scale=1.0 / 255.0,
                               color_layout=ct.colorlayout.RGB)]
    else:
        inputs = [ct.TensorType(name="image", shape=nhwc, dtype=np.float32)]
    t0 = time.time()
    mlmodel = ct.convert(
        traced, inputs=inputs, outputs=[ct.TensorType(name=n) for n in names],
        compute_precision=ct.precision.FLOAT16 if args.precision == "fp16" else ct.precision.FLOAT32,
        minimum_deployment_target=getattr(ct.target, args.target), convert_to="mlprogram")
    mlmodel.author = "Air Control (converted from Google MediaPipe Hand Landmarker, Apache-2.0)"
    mlmodel.license = "Apache-2.0"
    mlmodel.short_description = f"{args.model} {args.precision} batch{args.batch} input={args.input} target={args.target}"
    OUT.mkdir(parents=True, exist_ok=True)
    out_path = OUT / f"{args.name}.mlpackage"
    if out_path.exists():
        shutil.rmtree(out_path)
    mlmodel.save(str(out_path))

    # ---- verification -------------------------------------------------------------------
    verify: dict[str, dict] = {}
    if args.input == "image":
        from PIL import Image
        u8 = (example_nhwc[0].numpy() * 255.0).round().astype(np.uint8)
        feed = {"image": Image.fromarray(u8)}
        with torch.no_grad():  # the reference must see the same quantised pixels
            ref = [t.numpy() for t in module(torch.from_numpy(u8.astype(np.float32) / 255.0).permute(2, 0, 1)[None])]
    else:
        feed = {"image": example_nhwc.numpy()}
    for units in ("CPU_ONLY", "CPU_AND_NE"):
        m = ct.models.MLModel(str(out_path), compute_units=getattr(ct.ComputeUnit, units))
        pred = m.predict(feed)
        verify[units] = {n: float(np.abs(np.asarray(pred[n]).reshape(r.shape) - r).max()) for n, r in zip(names, ref)}
    tfl: dict[str, float] | str = "skipped"
    try:  # original TFLite model as the independent reference for the PyTorch graph
        from ai_edge_litert.interpreter import Interpreter
        it = Interpreter(model_content=buf)
        it.allocate_tensors()
        outs = {d["name"]: d["index"] for d in it.get_output_details()}
        acc: dict[str, float] = {}
        x_all = example_nhwc.numpy()
        with torch.no_grad():
            full = TFLiteModule(graph).eval()
            tref = dict(zip(full.output_names, [t.numpy() for t in full(example_nhwc)]))
        for b in range(args.batch):
            it.set_tensor(it.get_input_details()[0]["index"], x_all[b:b + 1])
            it.invoke()
            for n, idx in outs.items():
                d = float(np.abs(it.get_tensor(idx) - tref[n][b:b + 1]).max())
                acc[n] = max(acc.get(n, 0.0), d)
        tfl = acc
    except ImportError:
        pass

    entry = {
        "name": args.name, "model": args.model, "path": str(out_path.relative_to(ROOT)),
        "source": {"task": str(args.task.relative_to(ROOT)), "task_sha256": sha256(args.task),
                   "tflite": TFLITE_NAME[args.model], "tflite_sha256": hashlib.sha256(buf).hexdigest()},
        "options": {"precision": args.precision, "batch": args.batch, "input": args.input, "size": size,
                    "target": args.target, "keep_outputs": args.keep_outputs},
        "graph": describe(graph), "outputs": names,
        "tools": {"coremltools": ct.__version__, "torch": torch.__version__}, "convert_seconds": round(time.time() - t0, 2),
        "max_abs_diff_vs_torch": verify, "torch_max_abs_diff_vs_tflite": tfl,
        "created": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
    }
    manifest_path = OUT / "manifest.json"
    manifest = json.loads(manifest_path.read_text()) if manifest_path.exists() else {}
    manifest[args.name] = entry
    manifest_path.write_text(json.dumps(manifest, indent=2, sort_keys=True))
    print(json.dumps({k: entry[k] for k in ("name", "options", "outputs", "max_abs_diff_vs_torch",
                                            "torch_max_abs_diff_vs_tflite")}, indent=2))


if __name__ == "__main__":
    main()
