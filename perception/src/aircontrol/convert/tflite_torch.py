"""Pure-PyTorch executor for graph specs produced by ``tflite_extract.extract_graph``.

Adapted from fasthands ``tflite_graph.py`` (MIT). Activations are kept in NCHW; ops whose
semantics depend on layout (RESHAPE, CONCATENATION, MEAN, PAD) are remapped at load time.

Changes from the original: takes the spec in memory; ``nchw_input`` lets the module be fed an
NCHW tensor directly (needed for Core ML image inputs); ``keep_outputs`` drops unused heads.
"""

from __future__ import annotations

import copy

import torch
import torch.nn.functional as F

_NHWC_TO_NCHW_AXIS = {0: 0, 1: 2, 2: 3, 3: 1}


def _same_pad(in_size: int, k: int, stride: int, dilation: int) -> tuple[int, int]:
    """TFLite SAME padding: the extra pixel goes at the end."""
    out_size = (in_size + stride - 1) // stride
    eff_k = (k - 1) * dilation + 1
    pad = max((out_size - 1) * stride + eff_k - in_size, 0)
    return pad // 2, pad - pad // 2


def _activate(x: torch.Tensor, act: str) -> torch.Tensor:
    if act == "none":
        return x
    if act == "relu":
        return F.relu(x)
    if act == "relu6":
        return torch.clamp(x, 0.0, 6.0)
    if act == "tanh":
        return torch.tanh(x)
    raise NotImplementedError(act)


class TFLiteModule(torch.nn.Module):
    def __init__(self, graph: dict, nchw_input: bool = False, keep_outputs: list[str] | None = None):
        super().__init__()
        graph = copy.deepcopy(graph)
        self.ops = graph["ops"]
        self.input_ids = graph["inputs"]
        self.output_ids = graph["outputs"]
        self.names = graph["names"]
        self.nchw_input = nchw_input
        if keep_outputs is not None:
            self.output_ids = [i for i in self.output_ids if self.names[i] in keep_outputs]
            missing = set(keep_outputs) - {self.names[i] for i in self.output_ids}
            if missing:
                raise KeyError(f"unknown outputs {missing}")
            self._prune()
        shapes = graph["shapes"]
        self.weights: dict[int, str] = {}
        needed = {i for op in self.ops for i in op["inputs"]}
        for k, w in graph["weights"].items():
            if k in needed:
                self.register_buffer(f"w{k}", w)
                self.weights[k] = f"w{k}"

        for op in self.ops:
            t, ins, outs, o = op["type"], op["inputs"], op["outputs"], op["options"]
            if t in ("CONV_2D", "DEPTHWISE_CONV_2D", "MAX_POOL_2D"):
                in_h, in_w = shapes[ins[0]][1], shapes[ins[0]][2]  # NHWC
                if t == "MAX_POOL_2D":
                    kh, kw = o["filter"]
                    dh = dw = 1
                else:
                    kh, kw = graph["weights"][ins[1]].shape[2:]
                    dh, dw = o["dilation"]
                    o["groups"] = 1 if t == "CONV_2D" else shapes[ins[0]][3]
                o["conv_pad"], o["pre_pad"] = (0, 0), None
                if o["padding"] == "same":
                    pt, pb = _same_pad(in_h, kh, o["stride"][0], dh)
                    pl, pr = _same_pad(in_w, kw, o["stride"][1], dw)
                    if pt == pb and pl == pr and t != "MAX_POOL_2D":
                        o["conv_pad"] = (pt, pl)
                    elif pt or pb or pl or pr:
                        o["pre_pad"] = (pl, pr, pt, pb)
            if t == "PRELU" and len(shapes[ins[1]]) == 3:
                w = getattr(self, self.weights[ins[1]])  # alpha [1, 1, C] -> [C, 1, 1]
                setattr(self, self.weights[ins[1]], w.permute(2, 0, 1).contiguous())
            elif t == "CONCATENATION" and len(shapes[outs[0]]) == 4:
                o["axis"] = _NHWC_TO_NCHW_AXIS[o["axis"] % 4]
            elif t == "MEAN" and len(shapes[ins[0]]) == 4:
                o["axes"] = [_NHWC_TO_NCHW_AXIS[a % 4] for a in o["axes"]]
            elif t == "PAD" and len(shapes[ins[0]]) == 4:
                n, h, w_, c = o["paddings"]
                o["paddings"] = [n, c, h, w_]
            elif t == "RESHAPE":
                o["from_4d"] = len(shapes[ins[0]]) == 4
                o["to_4d"] = len(o["shape"]) == 4

    def _prune(self) -> None:
        """Drop ops that do not contribute to the kept outputs."""
        live = set(self.output_ids)
        kept = []
        for op in reversed(self.ops):
            if any(o in live for o in op["outputs"]):
                kept.append(op)
                live.update(op["inputs"])
        self.ops = kept[::-1]

    @property
    def output_names(self) -> list[str]:
        return [self.names[i] for i in self.output_ids]

    def _const(self, idx: int) -> torch.Tensor:
        return getattr(self, self.weights[idx])

    def forward(self, x: torch.Tensor) -> tuple[torch.Tensor, ...]:
        """``x``: [N, H, W, C] (TFLite layout) or [N, C, H, W] when ``nchw_input``; values in [0, 1]."""
        env: dict[int, torch.Tensor] = {self.input_ids[0]: x if self.nchw_input else x.permute(0, 3, 1, 2).contiguous()}

        def get(idx: int) -> torch.Tensor:
            return env[idx] if idx in env else self._const(idx)

        for op in self.ops:
            t, ins, outs, o = op["type"], op["inputs"], op["outputs"], op["options"]
            if t in ("CONV_2D", "DEPTHWISE_CONV_2D"):
                xin = get(ins[0])
                b = self._const(ins[2]) if len(ins) > 2 else None
                if o["pre_pad"] is not None:
                    xin = F.pad(xin, o["pre_pad"])
                y = F.conv2d(xin, self._const(ins[1]), b, stride=o["stride"], padding=o["conv_pad"],
                             dilation=o["dilation"], groups=o["groups"])
                env[outs[0]] = _activate(y, o["activation"])
            elif t == "PRELU":
                xin = get(ins[0])
                env[outs[0]] = torch.where(xin >= 0, xin, xin * self._const(ins[1]))
            elif t == "ADD":
                env[outs[0]] = _activate(get(ins[0]) + get(ins[1]), o["activation"])
            elif t == "MAX_POOL_2D":
                xin = get(ins[0])
                if o["pre_pad"] is not None:
                    xin = F.pad(xin, o["pre_pad"], value=float("-inf"))
                env[outs[0]] = _activate(F.max_pool2d(xin, o["filter"], o["stride"]), o["activation"])
            elif t == "PAD":
                flat: list[int] = []
                for dim in reversed(o["paddings"]):
                    flat.extend(dim)
                env[outs[0]] = F.pad(get(ins[0]), flat)
            elif t == "RESIZE_BILINEAR":
                env[outs[0]] = F.interpolate(get(ins[0]), size=tuple(o["size"]), mode="bilinear",
                                             align_corners=o["align_corners"])
            elif t == "RESHAPE":
                xin = get(ins[0])
                if o["from_4d"]:
                    xin = xin.permute(0, 2, 3, 1)
                shape = list(o["shape"])
                # The exported shape bakes in batch 1; substitute the actual batch as a plain int so a
                # trace records a static shape (Core ML / the Neural Engine want static shapes anyway).
                shape[0] = int(xin.shape[0])
                y = xin.reshape(shape)
                if o["to_4d"]:
                    y = y.permute(0, 3, 1, 2)
                env[outs[0]] = y
            elif t == "CONCATENATION":
                env[outs[0]] = _activate(torch.cat([get(i) for i in ins], dim=o["axis"]), o["activation"])
            elif t == "MEAN":
                env[outs[0]] = get(ins[0]).mean(dim=o["axes"], keepdim=o["keep_dims"])
            elif t == "FULLY_CONNECTED":
                b = self._const(ins[2]) if len(ins) > 2 else None
                env[outs[0]] = _activate(F.linear(get(ins[0]), self._const(ins[1]), b), o["activation"])
            elif t == "LOGISTIC":
                env[outs[0]] = torch.sigmoid(get(ins[0]))
            else:
                raise NotImplementedError(t)

        result = []
        for i in self.output_ids:
            y = env[i]
            result.append(y.permute(0, 2, 3, 1) if y.dim() == 4 else y)
        return tuple(result)
