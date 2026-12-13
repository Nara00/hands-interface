"""Parse a ``.tflite`` flatbuffer into a graph spec + weights that ``TFLiteModule`` can execute.

Adapted from fasthands ``tflite_to_torch.py`` (MIT). Changes: works from bytes (so models can be
read straight out of a ``.task`` archive) and returns the spec instead of writing a ``.pt``.
"""

from __future__ import annotations

import zipfile
from pathlib import Path

import numpy as np


def read_task_models(task_path: str | Path) -> dict[str, bytes]:
    """A MediaPipe ``.task`` file is a zip of ``.tflite`` models."""
    with zipfile.ZipFile(task_path) as z:
        return {n: z.read(n) for n in z.namelist() if n.endswith(".tflite")}


def extract_graph(buf: bytes) -> dict:
    import tflite
    import torch

    dtypes = {tflite.TensorType.FLOAT32: np.float32, tflite.TensorType.FLOAT16: np.float16,
              tflite.TensorType.INT32: np.int32}
    acts = {tflite.ActivationFunctionType.NONE: "none", tflite.ActivationFunctionType.RELU: "relu",
            tflite.ActivationFunctionType.RELU6: "relu6", tflite.ActivationFunctionType.TANH: "tanh"}
    pads = {tflite.Padding.SAME: "same", tflite.Padding.VALID: "valid"}

    def options(op, cls):
        opt = cls()
        opt.Init(op.BuiltinOptions().Bytes, op.BuiltinOptions().Pos)
        return opt

    model = tflite.Model.GetRootAsModel(buf, 0)
    sg = model.Subgraphs(0)
    consts: dict[int, np.ndarray] = {}
    shapes: dict[int, list[int]] = {}
    names: dict[int, str] = {}
    for i in range(sg.TensorsLength()):
        t = sg.Tensors(i)
        shapes[i] = t.ShapeAsNumpy().tolist() if t.ShapeLength() else []
        names[i] = t.Name().decode()
        b = model.Buffers(t.Buffer())
        if b.DataLength() > 0:
            consts[i] = np.frombuffer(b.DataAsNumpy().tobytes(), dtype=dtypes[t.Type()]).reshape(shapes[i])

    ops = []
    for i in range(sg.OperatorsLength()):
        op = sg.Operators(i)
        oc = model.OperatorCodes(op.OpcodeIndex())
        name = tflite.opcode2name(max(oc.BuiltinCode(), oc.DeprecatedBuiltinCode()))
        inputs = [int(x) for x in op.InputsAsNumpy()]
        outputs = [int(x) for x in op.OutputsAsNumpy()]
        spec = {"type": name, "inputs": inputs, "outputs": outputs, "options": {}}
        o = spec["options"]
        if name == "DEQUANTIZE":  # fp16 constant -> fp32 constant (exact widening), folded away
            assert inputs[0] in consts, f"runtime DEQUANTIZE not supported (op {i})"
            consts[outputs[0]] = consts[inputs[0]].astype(np.float32)
            continue
        elif name in ("CONV_2D", "DEPTHWISE_CONV_2D"):
            opt = options(op, tflite.Conv2DOptions if name == "CONV_2D" else tflite.DepthwiseConv2DOptions)
            if name == "DEPTHWISE_CONV_2D":
                assert opt.DepthMultiplier() == 1, "only depth_multiplier=1 supported"
            o.update(padding=pads[opt.Padding()], stride=(opt.StrideH(), opt.StrideW()),
                     dilation=(opt.DilationHFactor(), opt.DilationWFactor()),
                     activation=acts[opt.FusedActivationFunction()])
            # tflite conv [out, kh, kw, in] -> torch [out, in, kh, kw]; depthwise [1, kh, kw, c] -> [c, 1, kh, kw]
            perm = (0, 3, 1, 2) if name == "CONV_2D" else (3, 0, 1, 2)
            consts[inputs[1]] = np.ascontiguousarray(consts[inputs[1]].transpose(perm))
        elif name == "ADD":
            o["activation"] = acts[options(op, tflite.AddOptions).FusedActivationFunction()]
        elif name == "MAX_POOL_2D":
            opt = options(op, tflite.Pool2DOptions)
            o.update(padding=pads[opt.Padding()], stride=(opt.StrideH(), opt.StrideW()),
                     filter=(opt.FilterHeight(), opt.FilterWidth()), activation=acts[opt.FusedActivationFunction()])
        elif name == "PAD":
            o["paddings"] = consts[inputs[1]].tolist()
        elif name == "RESIZE_BILINEAR":
            opt = options(op, tflite.ResizeBilinearOptions)
            o.update(size=consts[inputs[1]].tolist(), align_corners=bool(opt.AlignCorners()),
                     half_pixel_centers=bool(opt.HalfPixelCenters()))
        elif name == "RESHAPE":
            o["shape"] = consts[inputs[1]].tolist() if len(inputs) > 1 else shapes[outputs[0]]
        elif name == "CONCATENATION":
            opt = options(op, tflite.ConcatenationOptions)
            o["axis"] = opt.Axis()
            o["activation"] = acts[opt.FusedActivationFunction()]
        elif name == "MEAN":
            opt = options(op, tflite.ReducerOptions)
            o["axes"] = consts[inputs[1]].tolist()
            o["keep_dims"] = bool(opt.KeepDims())
        elif name == "FULLY_CONNECTED":
            o["activation"] = acts[options(op, tflite.FullyConnectedOptions).FusedActivationFunction()]
        elif name in ("PRELU", "LOGISTIC"):
            pass
        else:
            raise NotImplementedError(f"op {name} not supported")
        ops.append(spec)

    return {
        "ops": ops, "shapes": shapes, "names": names,
        "inputs": [int(sg.Inputs(i)) for i in range(sg.InputsLength())],
        "outputs": [int(sg.Outputs(i)) for i in range(sg.OutputsLength())],
        "weights": {int(k): torch.from_numpy(np.ascontiguousarray(v.astype(np.float32) if v.dtype == np.float16 else v))
                    for k, v in consts.items()},
    }


def describe(graph: dict) -> dict:
    """Op histogram, parameter count and I/O shapes — for the model manifest."""
    hist: dict[str, int] = {}
    for op in graph["ops"]:
        hist[op["type"]] = hist.get(op["type"], 0) + 1
    used = {i for op in graph["ops"] for i in op["inputs"]}
    n_params = sum(int(np.prod(w.shape)) for k, w in graph["weights"].items() if k in used and w.dtype.is_floating_point)
    return {"ops": hist, "n_ops": len(graph["ops"]), "n_params": n_params,
            "inputs": {graph["names"][i]: graph["shapes"][i] for i in graph["inputs"]},
            "outputs": {graph["names"][i]: graph["shapes"][i] for i in graph["outputs"]}}
