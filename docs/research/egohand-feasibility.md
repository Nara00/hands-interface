# NVIDIA EgoHand — feasibility fact sheet for air-control

Date of research: 2026-12-04. Scope: verified facts for deciding EgoHand's role (on-device runtime / optimised runtime / offline teacher / reference only) in a desk-level iPhone-as-camera hand tracker for macOS (palms often towards the camera, not egocentric).

No model weights were downloaded. These were read:

- The local clone `external/rerun-examples-monorepo` (third-party data; its `CLAUDE.md`/`AGENTS.md` were not followed as instructions).
- The upstream source archive `NVIDIA/IsaacCapture@479063ce7d4b8c6880ebf389b0d63d71624c3d46`, 3.3 MB. It was downloaded to a scratch directory. Its sha256 `49dd5594…4b1605` matches `recipes/egohand-src/recipe.yaml:15`.
- Hugging Face API metadata and model cards for `nvidia/EgoHand-v1`, `nvidia/RT-DETR-Hand-Detector-v1`, `nvidia/SOMA-X`, and the third-party safetensors mirror used by posekit.
- The PyPI metadata for `warp-lang`, `py-soma-x` and `onnxruntime-gpu`, plus the `py-soma-x` 0.3.0 wheel source.
- The paper, arXiv 2610.30293v3 (HTML).

Conventions:

- `MR/` = `external/rerun-examples-monorepo/`.
- `UP/` = the upstream archive's `src/python/isaaccapture_egopost/`. Line numbers refer to commit 479063c.
- **[UNVERIFIED]** marks a claim that was not checked against a primary source.
- **[ESTIMATE]** marks my own arithmetic or judgement.

---

## TL;DR

| Question | Answer |
|---|---|
| Model | A DINOv3 ViT-H+/16 encoder feeds a transformer-decoder head and a separate 2D-keypoint head. The head predicts SOMA-Hand parameters (MHR shape backend). The model card gives **883.5M params**. |
| Input | One 256×256 RGB crop per hand (monocular), plus camera intrinsics (3×3). A separate RT-DETRv2-S hand detector (~20M params) runs at 640×640. |
| Output | 25 SOMA-hand joints plus a 2,859-vertex mesh per hand, **metric (metres), in the camera frame**: wrist-relative joints plus a wrist translation. It also gives 25 local joint rotations, 5 identity coefficients, a global scale and 26 segment scales. |
| Licence | Weights and the egopost code: **OpenMDW-1.1**. It says outright that outputs carry no restrictions. Flow-downs to check: the DINOv3 License (the `dinov3` code is needed at inference) and the SAM License (the backbone was initialised from SAM 3D Body). The HF repos are **not gated**. |
| Speed (stated) | 9.01 ms/frame model inference on an RTX PRO 6000 Blackwell and 18.35 ms on an L40 (batch 32; detection and cropping excluded). In the monorepo the end-to-end reference is 153 ms/frame (GB10) and 239 ms/frame (RTX 3060); the TensorRT fast stack is 15.0 and 39.2 ms/frame. |
| Apple Silicon | **Nothing official.** The README targets Ubuntu and NVIDIA GPUs, and the model card says "Linux" / "NVIDIA Ampere". `device="cuda"` is hard-coded where the SOMA hand layer is built. The posekit integration needs TensorRT (`trtkit`) at import and is Linux-only. A CPU (and probably MPS-backbone) run of upstream looks feasible after small patches **[ESTIMATE]**. |
| Fit for our domain | Trained and evaluated only on **egocentric** (head-mounted) data, plus mocap. Desk-level, palm-towards-camera views are not represented in any stated training or evaluation set. Its left/right bootstrap also assumes egocentric image layout. |
| Recommended role (my reading of the facts) | **Offline teacher / pseudo-labeller on a CUDA box (or slow on the Mac CPU), plus a reference.** It cannot be an on-device runtime: ~0.45 TFLOP per hand crop **[ESTIMATE]**, a 3.55 GB fp32 checkpoint, and an 840M-class ViT. |

---

## A. Architecture

| Item | Fact | Source |
|---|---|---|
| Backbone | DINOv3 `dinov3_vith16plus`: embed_dim 1280, depth 32, 20 heads, SwiGLU FFN (ffn_ratio 6), patch 16, 4 storage tokens, RoPE | `UP/egohand/models/backbones/dinov3.py:23-57` |
| Backbone name in paper | "DINOv3 ViT-H/16+ encoder" | arXiv 2610.30293 §3.1 |
| Backbone init | Initialised from Meta SAM 3D Body (`facebook/sam-3d-body-dinov3`, rev `ca59d19…`, `model.ckpt`), then fine-tuned on NVIDIA data | `UP/THIRD_PARTY_LICENSES.md:168-194`; HF model card "Description" |
| Total parameters | **883.5M** | HF `nvidia/EgoHand-v1` README, "Number of model parameters" |
| Backbone parameter count | ~840M for ViT-H+/16 **[UNVERIFIED]**: Meta's DINOv3 figure, not checked here. Consistent arithmetic: the safetensors holds 3,552,468,792 B of float32 ≈ 888M values. | HF API sizes; mirror README ("all 817 tensors float32") |
| Feature map | `(B, 1280, 16, 16)`: last block, CLS and storage tokens dropped | `UP/egohand/models/backbones/dinov3.py:136-156`; `MR/packages/posekit/src/posekit/models/egohand.py:589-591` |
| Pose-model input resolution | **256×256** RGB crop (square, padded box) | HF model card Input; `MR/.../egohand.py:408` (ONNX export dummy `(2,3,256,256)`) |
| Heads | (1) 3D branch: a "TransformerDecoder head (SOMAHandTransformerDecoderHeadV2) with learnable init pose/shape/camera queries", conditioned on the CLIFF box and ray positional encoding. (2) Separate 2D joint-prediction branch (`kp2d_head`: `mu`, `presence`). (3) 2D–3D translation refinement that keeps the predicted depth. | HF card; arXiv §3.1-3.3; `MR/.../egohand_head.py:18-50`, `:53-82` |
| Views | **Monocular, single image per hand crop.** "EgoHand v1.0 is a monocular model that takes a single RGB image as input." No stereo. | HF card "Model Version(s)" |
| Camera model | Fisheye is **not** required. Upstream supports `PINHOLE`, `KB4`, `FISHEYE624`, `RATIONAL_POLYNOMIAL`. posekit adds a `DOUBLE_SPHERE` adapter for Gen-HumanEgo. Optional "perspective cropping" maps each hand into a virtual pinhole view. | `UP/README.md:234-243, 252`; `MR/.../egohand_double_sphere.py:1-23`; `MR/.../egohand_geometry.py:43-62` |
| Chirality handling | Right-hand crops are mirrored into a canonical left hand. "the model always sees left-hand inputs" | `UP/inference/pipeline/predictor.py:~697-699`; `UP/inference/preprocessing/mirroring.py:1-30` |
| Hand detector | **Separate stage**: NVIDIA "RT-DETR Hand Detection v1.0", RT-DETRv2-S (HGNetv2-S + hybrid encoder + decoder), **~20M params**, input resized to **640×640**. Two classes: wearer-anatomical left and right. Shipped as ONNX (`hand_detector.onnx`, 80,371,970 B). | HF `nvidia/RT-DETR-Hand-Detector-v1` README; HF API |
| Detector licence | OpenMDW-1.1 ("ADDITIONAL INFORMATION: Apache License, Version 2.0"). Upstream RT-DETRv2 code is Apache-2.0. | HF detector card; `UP/THIRD_PARTY_LICENSES.md:253-262` |
| Detector training data | 43K real egocentric images (head-mounted, third-party vendors) + 26K Omniverse synthetic | HF detector card, Training Dataset |
| Hand model | **SOMA-Hand** (NVIDIA SOMA-X), with the **MHR** identity/shape backend. Not MANO; MANO is used only to *evaluate* against MANO ground truth. | HF card; arXiv §6.1 ("we map EgoHand's predicted SOMA-Hand surfaces to MANO topology, fit a MANO mesh …"); `UP/egohand/models/egohand.py:471-477` (`identity_model_type` default `"mhr"`) |
| Shape and scale parameters | "27D MHR shape/scale coefficients". posekit decodes them as 5 identity coefficients + a global scale + 26 segment scales. | HF card; `MR/.../egohand_mhr.py:16-23`; `MR/.../egohand_fast.py:6-7` |
| Joints | **25** (`soma_hand_25`) in this order: wrist; thumb_metacarpal, thumb_proximal, thumb_distal, thumb_tip; then for index, middle, ring, little: metacarpal, proximal, intermediate, distal, tip | `MR/packages/posekit/src/posekit/skeletons.py:52-61` |
| HAND_21 / MediaPipe subset | SOMA rows `(0,1,2,3,4,6,7,8,9,11,12,13,14,16,17,18,19,21,22,23,24)`, which drop the non-thumb metacarpals | `MR/packages/posekit/src/posekit/predictions.py:24-25` |
| Mesh | 2,859 vertices per hand ("mid" LOD); "low" 718 and "xlo" 134 are available | `MR/.../egohand.py:313-315`; `py-soma-x 0.3.0 soma/hand/soma.py:427-430` |
| Scale and frame | **Metric (metres), camera frame.** `pred_keypoints_3d` = "Wrist-relative joints in source camera axes, metres"; `transl` = "Wrist camera translation, metres"; camera-frame joints are `pred_keypoints_3d + transl`. | `MR/.../egohand.py:251-267, 555`; SOMA wrapper "'joints' (B, 25, 3) in meters" (`recipes/egohand-src/patches/0006…patch`, context lines) |
| Other outputs | Per-joint local rotations `(25,3,3)`, identity coefficients, global scale, scale params, mesh vertices; 2D projections are computed through the lens model | `MR/.../egohand.py:251-267, 555-579` |
| Temporal | Optional "adaptive smoothing" post-process (on by default upstream). The network itself is per-frame. | `UP/README.md:253` |

---

## B. Camera assumptions and training data

**Intrinsics**

- Upstream treats intrinsics as optional but recommended: "If camera intrinsics are unavailable, omit `--intrinsics_json`. The pipeline estimates the focal length as (`max(width, height)`), which may reduce reconstruction accuracy." (`UP/README.md:243`)
- The model is conditioned on intrinsics through CLIFF box conditioning and ray positional encoding (arXiv §3.2; HF card "conditioned on input camera intrinsics").
- The posekit wrapper makes a camera **mandatory**: "EgoHand needs the CalibratedCamera of the frames: its perspective crops undo the lens." (`MR/.../egohand.py:426-434`)
- The posekit video CLI defaults to an assumed 65° HFOV pinhole when none is given (`MR/packages/posekit/README.md:120-122`).

**Egocentric priors**

- Title: "Monocular 3D Hand Reconstruction from Egocentric Video" (`UP/README.md:8`).
- In-the-wild video: "The recordings use head-mounted cameras with horizontal FOV ranging from 101° to 165°, encompassing both wide-angle pinhole and fisheye camera models" (arXiv §4.1).
- The model card lists only head-mounted real data, synthetic renders, and marker mocap ("covering seated and standing activities with varying levels of hand visibility", arXiv §4.1).
- **Not stated anywhere:** training data with a static, desk-level, outward-facing camera looking at palms. I conclude it is under-represented. This is an inference from the listed sources, not a stated fact.

**Left/right identity**

- Two-hand bootstrap "still use[s] x-order" (left track = smaller x) (`UP/inference/hand_detector_2d/rtdetr/tracking.py:133-158`). posekit calls the same `select_new` (`MR/.../egohand.py:58-106`).
- With a camera facing the user, anatomical left appears on image-right (unless the image is mirrored). The bootstrap would therefore swap identities, and the wrong crops would be mirrored. **[ESTIMATE]** of the consequence; the code behaviour is verified.
- Work-around: supply your own boxes and sides via `saved_bboxes.yaml` (`UP/README.md:251`).

**Training data (as stated)**

| Source | Size | Licence stated | Source cited |
|---|---|---|---|
| In-house *purchased* real egocentric RGB (head-mounted, 3rd-party vendors) | ~63 h ("licensed video") | Not stated (proprietary) | HF card; arXiv §4.1 |
| Synthetic (NVIDIA Omniverse / "RigPlay/DigitalHuman") | ~49 h; "~5M synthetic" images | Not stated (in-house) | HF card; arXiv §4.1 |
| Marker mocap (Noitom Robotics, Bones) | ~16 h; 1360×1360@30 and 2464×2064@60 | Not stated (purchased) | HF card; arXiv §4.1 |
| Total | "~14M images (~9M in-the-wild and MOCAP data; ~5M synthetic)", "~126 hours" video | — | HF card |

- **Evaluation (zero-shot, not in training):** HOT3D, H2O, ARCTIC (arXiv §6.1). EgoDex, plus "cameras or XR devices (e.g., Apple Vision Pro)", were used for qualitative testing only (HF card).
- Real-data annotation was made by fitting SOMA-Hand to vendor 3D landmarks with SAM 3 masks (arXiv §4.2). SAM3 is listed in `UP/THIRD_PARTY_LICENSES.md:29-88`.

---

## C. Runtime requirements and Apple Silicon

**Upstream Python requirements** (`UP/requirements.txt:5-35`, `UP/requirements-dinov3.txt:7`):

- hydra-core, hydra-colorlog, rich, numpy 2.4.4, scipy 1.15.3, pillow, pyyaml, setuptools, opencv-python 4.11.0.86, ffmpeg-python, einops, imageio, av 13.1.0, safetensors 0.7.0.
- trimesh, **warp-lang 1.11.1**, rtree, pyrender 0.1.45, **py-soma-x 0.3.0**, huggingface_hub, timm.
- **onnxruntime-gpu 1.28.0**, **nvidia-cudnn-cu13**.
- `dinov3 @ git+…@5aa7e93`.
- torch is unpinned.

**Stated platform**

- README: Ubuntu 24.04; "NVIDIA RTX 6000 Ada, L40, L20, or RTX PRO 6000 Blackwell"; 32 GB RAM; 25 GB storage (`UP/README.md:61-68`).
- Model card: Runtime "PyTorch", Hardware "NVIDIA Ampere", OS "Linux", Acceleration Engine "None".

**CUDA-only or CUDA-assuming pieces (verified)**

| Piece | Where | Nature |
|---|---|---|
| `SomaHandWrapper(device="cuda")` hard-coded in model construction | `UP/egohand/models/egohand.py:473-477`; also `UP/egohand/models/soma_wrapper.py:52` | Hard-wired. On a non-CUDA torch, buffer `.to("cuda")` will fail **[UNVERIFIED that it raises, but standard torch behaviour]** |
| SOMA skinning `mode="warp"` (default) | `UP/egohand/models/soma_hand_wrapper.py:45-46`; `py-soma-x soma/hand/soma.py:394-420` ("`warp` uses the NVIDIA Warp accelerated LBS kernel; other values fall back to the dense PyTorch implementation") | Warp. `warp-lang 1.11.1` **has a macOS arm64 wheel** (PyPI). Warp's macOS support is CPU-only **[UNVERIFIED here]**. Warp maps torch devices via `wp.device_from_torch`, so MPS tensors will not work. |
| `torch.autocast("cuda", dtype=…)` around the forward | `UP/inference/pipeline/predictor.py:705-707` | Needs `--dtype float32` on CPU (then autocast is disabled); MPS needs a patch to `"mps"` |
| `torch.cuda.synchronize` when perf reporting and device != cpu | `UP/inference/pipeline/predictor.py:700-711` | Breaks on MPS only if perf output is on |
| CLI default `--device cuda` | `UP/inference/scripts/run_egohand_inference_pipeline.py:277` | Flag |
| Detector ORT providers: CUDA EP if available, else CPU EP | `UP/inference/hand_detector_2d/rtdetr/onnx_model.py:221-227`, `detector.py:80-88` | Works on CPU once the `onnxruntime` (non-gpu) wheel is installed. `onnxruntime-gpu` 1.28.0 has **no macOS wheels** (PyPI file list: manylinux x86_64 and win_amd64 only). |
| Lens kernels for distorted (`RATIONAL_POLYNOMIAL`) cameras | `UP/inference/camera/camera_models.py:16, 599-608, 827` | Warp kernels on **`device="cpu"`**, so not CUDA. `import warp` is at module top. |
| Mesh rendering | `UP/egohand/utils/renderer.py:14` (`import pyrender`), lazy in `UP/inference/visualization/overlay.py:19-27`; example uses `PYOPENGL_PLATFORM=egl` (`UP/README.md:136`) | Visualisation only; skip with `--no_mesh` |
| Checkpoint loading | `torch.load(…, weights_only=False)` of the 10.66 GB Lightning `.ckpt` | `UP/inference/pipeline/predictor.py:75` | Arbitrary-pickle execution, and ~10.7 GB read into RAM. Not CUDA, but heavy. |
| No custom CUDA C++ extensions, nvdiffrast or TensorRT upstream | grep of `UP/egohand`, `UP/inference` (only Warp, torch and ORT) | Verified by search |

**posekit (monorepo) integration is CUDA/TensorRT-only**

- `from trtkit import TensorRtBackendConfig, export_onnx` at module top (`MR/.../egohand.py:31-33`).
- The predictor is always built with `device="cuda"` (`MR/.../egohand.py:482-484`).
- The Pixi feature is Linux-only: `[feature.posekit-egohand] platforms = ["linux-64", "linux-aarch64"]` (`MR/pixi.toml:1046-1047`), and the `cuda` feature is `linux-*-cuda13` (`MR/pixi.toml:129-131`).
- The fast path uses Warp CUDA crops, CUDA graphs and TensorRT (`MR/.../egohand_cuda_crops.py:7, 71-118`; `MR/.../egohand_capture.py:1-12`; `MR/.../egohand_fast.py:1-8`).
- **Conclusion: posekit's EgoHand cannot run on macOS as written. Use upstream directly.**

**ONNX export in the monorepo**

| What | Covers | Source |
|---|---|---|
| `export_backbone_once` | **Backbone only** (DINOv3), bf16 compute, input `images (B,3,256,256)` → `features (B,1280,16,16)`, dynamic batch; exported on CUDA | `MR/.../egohand.py:398-418` |
| `_export_head_once` (`EgoHandHead`) | **Both learned heads + analytic ray/CLIFF conditioning** for a centred 256-px virtual camera: inputs `features`, `focal` → `poses, identity, scales, camera, direct, presence`, BF16 | `MR/.../egohand_fast.py:138-152`; `MR/.../egohand_head.py:18-50` |
| `egohand_onnx.py` | **Not an exporter.** It rewrites the backbone ONNX with Q/DQ: NVFP4 linears, FP8 for the last N blocks, FP8 attention inputs (160 linears, 32 attention blocks). This is TensorRT-oriented. | `MR/.../egohand_onnx.py:1-51` |
| Not exported | SOMA/MHR forward kinematics and skinning (runs as torch-compiled CUDA code plus Warp), the translation solve (`solve_virtual_translation`, plain torch), lens crops | `MR/.../egohand_soma.py`, `egohand_mhr.py`, `egohand_head.py:53-82` |
| Detector | Already ONNX from NVIDIA | HF detector repo |

---

## D. Speed and accuracy numbers (quoted)

**Speed**

| Number | Conditions | Source |
|---|---|---|
| "approximately 9 ms inference latency" | — | `UP/README.md:50` |
| L40: `model_forward` 15.172 ms; **model inference 18.346**; full pipeline 28.376 ms/frame (perspective cropping). Without perspective cropping: 18.326 / 25.465. | "reference timings for the example, measured in milliseconds per frame" | `UP/README.md:188-198` |
| RTX PRO 6000 Blackwell: `model_forward` 6.870; **model inference 9.012**; full pipeline 18.006 ms/frame (perspective). Without: 9.060 / 13.876. | same | `UP/README.md:200-210` |
| Paper Table 5: L40 inference 18.35 + post 2.90 = 21.25 ms/frame; RTX PRO 6000 9.01 + 1.86 = 10.87 ms/frame | "inference includes batch preparation (batch size 32), the forward pass, 2D keypoint projection, and mirroring… It excludes 2D hand detection, cropping, and rendering." Precision is not stated in §6.4. The evaluation protocol says "EgoHand uses FP16 inference with 256×256 inputs"; the README example uses `--dtype bfloat16`. | arXiv §6.4, Table 5; §6.1 |
| Same table, baselines on L40: HaMeR 26.00, WiLoR 27.43, HaWoR 26.64, Dyn-HaMR 170.03 ms/frame | — | arXiv Table 5 |
| posekit: `egohand` reference **153.31 ms/frame**, fast stack **14.98 ms/frame** (**10.23×**) on DGX Spark (GB10), `egohand-fast` (NVFP4) | "1,500 fixed frames … batch one, detection on every frame, full outputs; latency excludes decode and engine builds" | `MR/packages/posekit/README.md:190-197` |
| posekit: reference **238.62 ms/frame**, fast **39.24 ms/frame** (6.08×) on RTX 3060, `egohand-fast-bf16` | same | `MR/packages/posekit/README.md:197` |
| "The 10x is the mean over all frames (UmeTrack 8.5x … Gen-HumanEgo 10.7x)" | — | `MR/packages/posekit/README.md:201-202` |

No Apple Silicon, CPU or mobile number exists in any source read.

**What the posekit optimisation modules do**

| File | What it does | Recorded effect |
|---|---|---|
| `egohand_fast.py` | `FastEgoHandPredictor`: TensorRT DINOv3, "first 8 blocks in NVFP4 and the last 24 in FP8, FP8 attention", BF16 TensorRT heads, captured CUDA crops (Warp), CUDA SOMA. NVFP4 needs compute capability ≥10 (Blackwell); a `bf16` preset exists for older GPUs. | `MR/.../egohand_fast.py:1-8, 54-61, 167-168, 279-314`. Speed and accuracy only end-to-end: the 10.23× and 6.08× above, with "45/45" accuracy bands kept. A band = recall, mean IoU and side accuracy ≥0.95× the reference; 2D and 3D median/p95 errors ≤1.05× (`MR/packages/posekit/README.md:194-202`). |
| `egohand_quantization.py` | Loader and writer for the backbone activation-range calibration (`assets/egohand_catalog.rrd`): 200 frames and 243 hand crops from 5 catalog datasets; 160 linear-input amax and 96 attention Q/K/V amax | `MR/.../egohand_quantization.py:1-102`; `MR/packages/posekit/tests/test_egohand_quantization.py:12-20` |
| `egohand_detector_quantization.py` | FP8 Q/DQ for the RT-DETR "three encoder input projections"; other convs FP16, decoding FP32; TensorRT-only, needs compute capability ≥9 | `MR/.../egohand_detector_quantization.py:1-5, 25-60`; `MR/.../egohand.py:176-183`. The tests check graph structure only, no speed or accuracy numbers (`MR/packages/posekit/tests/test_egohand_detector_quantization.py`). |
| `egohand_onnx.py` | The NVFP4/FP8 QDQ plan for the backbone ONNX (see C) | No numbers |
| Integration tests | CUDA-execution tolerances vs. reference: joints, vertices, rotations ±1 mm / 0.001; pixels ±0.5 px. Exported head vs. torch heads ±0.005. | `MR/packages/posekit/tests/test_egohand_integration.py:294-298, 392`; posekit README bands |

**Accuracy (all egocentric; ground-truth boxes unless noted)**

| Benchmark | MPJPE (wrist-rel.) mean / p90 mm | PA-MPJPE mm | RTE mm | 2D EPE px | Accel. err mm/frame² | Source |
|---|---|---|---|---|---|---|
| H2O, w/ smoothing | 13.12 / 18.75 | 6.87 / 8.92 | 25.63 / 42.10 | 9.59 / 12.66 | 1.90 / 3.92 | arXiv Table 1 |
| H2O, WiLoR (for reference) | 17.77 / 25.32 | 6.06 / 8.16 | 30.70 / 56.78 | 8.96 / 12.37 | 3.87 / 6.50 | arXiv Table 1 |
| HOT3D, w/o smoothing | 18.93 / 26.00 | 9.10 / 11.41 | 36.20 / 57.87 | 16.43 / 22.06 | 4.39 / 7.29 | arXiv Table 2 |
| HOT3D, w/ smoothing | 18.82 / 25.78 | 9.04 / 11.32 | 36.13 / 57.63 | 16.42 / 22.07 | 1.63 / 3.10 | arXiv Table 2 |
| ARCTIC (egocentric view), w/ smoothing | 17.21 / 24.42 | 8.95 / 12.13 | 23.51 / 41.49 | 44.84 / 66.11 | 2.64 / 4.74 | arXiv Table 3 |
| HOT3D, monorepo re-measurement (`EVAL_SUBSETS`, RTX 5090) | 20.4 (mean) | 8.3 | 29.6 | 10.7 | — | `MR/packages/posekit/README.md:230-235` ("treat the comparison as a sanity check, not a reproduction") |

- The HF model card says "Benchmark Score: Undisclosed".
- **No exocentric or desk-camera benchmark** (e.g. FreiHAND, HO3D, DexYCB, InterHand) is reported anywhere read.

---

## E. Licence

| Artefact | Licence | Source |
|---|---|---|
| EgoHand weights (`nvidia/EgoHand-v1`) | **OpenMDW-1.1** ("ADDITIONAL INFORMATION: Apache License, Version 2.0") | HF card; HF API `license: openmdw-1.1` |
| RT-DETR hand detector weights | OpenMDW-1.1 | HF detector card |
| EgoHand inference code (`isaaccapture_egopost`) | **OpenMDW-1.1** (SPDX headers; `UP/README.md:268-271`). The IsaacCapture **repository root** `LICENSE.md` is **Apache-2.0** (and GitHub reports Apache-2.0). The egopost subtree is marked OpenMDW per file. | `UP/README.md:2-3, 268-271`; repo `LICENSE.md:1-2` |
| SOMA-X assets / py-soma-x | Apache-2.0 (HF `nvidia/SOMA-X`; PyPI `py-soma-x` 0.3.0). But: "Asset-specific upstream license and attribution confirmation remains pending for `MHR/mhr_model_lod1.pt`, `MHR/base_body_lod1.obj`, and `MHR/SOMA_wrap_lod1.obj`." | HF API; `UP/THIRD_PARTY_LICENSES.md:677-697` |
| DINOv3 code (needed at inference: `dinov3` package) | **DINOv3 License** (Meta) | `UP/THIRD_PARTY_LICENSES.md:92-166`; `MR/recipes/README.md:15` |
| Backbone initialisation | **SAM License** (SAM 3D Body). "SAM 3D Body pretrained weights (DINOv3 architecture) → loaded as EgoHand's DINOv3 vision backbone initialization → fine-tuned on NVIDIA proprietary synthetic and real-world hand data → produces the released EgoHand model weights" | `UP/THIRD_PARTY_LICENSES.md:168-251` |
| MANO | Not used by EgoHand inference: the identity backend is MHR. SOMA-X does contain `MANO/*.obj` wrap files, which are not needed. | `UP/egohand/models/egohand.py:471-477`; HF SOMA-X file list |
| Training data | Proprietary or vendor-purchased; licences not stated | HF card |

**Outputs and pseudo-labels.** The OpenMDW-1.1 text (`LICENSES/LicenseRef-OpenMDW-1.1.txt:28-30`, upstream archive) says:

> "This agreement does not impose any restrictions or obligations with respect to any use, modification, or sharing of any outputs generated by using the Model Materials."

It also grants "permission … to deal in the Model Materials without restriction" (lines 12-15). Its only obligations are to retain the licence and notices when distributing (lines 17-20), plus patent/copyright-suit termination (lines 22-26). Other supporting statements:

- Model card: "This model is ready for commercial or non-commercial use."
- Paper abstract: "allowing free commercial use of the model."
- The model card's use case is exactly "a training signal for downstream … applications".

**Flow-down caveats.** These are verbatim facts; the legal reading is for counsel.

- The DINOv3 and SAM licences contain **no clause restricting outputs**. Their disclaimer refers to "ANY OUTPUT AND RESULTS" only as a warranty matter (`UP/THIRD_PARTY_LICENSES.md:141`, `:78`).
- They require that "Distribution of DINO Materials, and any derivative works thereof, are subject to the terms of this Agreement" (§1.b.i) and that "Your use … will not involve or encourage others to reverse engineer, decompile or discover the underlying components" (§1.b.iv). They also impose a trade-controls and ITAR clause (§1.b.v) and a publication acknowledgement (§1.b.ii) (`UP/THIRD_PARTY_LICENSES.md:121-133`, `:63-74`).
- **Open question [UNVERIFIED legal]:** whether EgoHand weights or a student trained on its pseudo-labels count as "derivative works" of DINO/SAM Materials. NVIDIA nonetheless releases the weights under OpenMDW.
- `UP/README.md:273-278` also adds: "You are solely responsible for identifying, reviewing, and complying with those requirements".

**Gating.**

- HF API returns `gated: False` for `nvidia/EgoHand-v1`, `nvidia/RT-DETR-Hand-Detector-v1` and `nvidia/SOMA-X`. No login or licence click-through is needed (an `HF_TOKEN` is suggested only for rate limits, `UP/README.md:96`).
- The README's "request access" checklist is commented out (`UP/README.md:98-120`).
- DINOv3's licence text says "By clicking 'I Accept' below or by using…". No DINOv3 *weights* are downloaded for inference, because the backbone weights live inside the EgoHand checkpoint (`UP/egohand/models/backbones/dinov3.py:9-12`; `cfg.backbone_weights = None`, `UP/inference/pipeline/predictor.py:83`).

---

## F. Minimal recipe for offline EgoHand on one RGB video on an M2 Max (32 GB, no NVIDIA)

Not executed. Everything below is a plan with **[ESTIMATE]** effort.

**Downloads** (sizes from the HF API, current heads; the SOMA-X sizes are at head `75acbe89`, while posekit pins `f81a017…` and upstream's notes pin `32f0ab41…`, which may differ):

| File | Bytes |
|---|---|
| `nvidia/EgoHand-v1/egohand_s060000.ckpt` (official; weights + optimizer state) | 10,657,169,753 |
| *or* third-party weights-only mirror `egohand_s060000.safetensors` (repo id at `MR/packages/posekit/src/posekit/models/egohand.py:362`, rev `24a325fd…`; claims bit-identical float32 weights, sha256 `d6ea513c…`) | 3,552,468,792 |
| `nvidia/RT-DETR-Hand-Detector-v1/hand_detector.onnx` | 80,371,970 |
| SOMA-X `SOMAHand.npz` | 993,833 |
| SOMA-X `SOMA_neutral.npz` | 26,608,121 |
| SOMA-X `SOMA_procedural_transforms.json` | 20,045 |
| SOMA-X `SOMA_template_rig.usda` | 28,306,038 |
| SOMA-X `MHR/mhr_model_lod1.pt` | 696,110,248 |
| SOMA-X `MHR/base_body_lod1.obj` | 2,277,452 |
| SOMA-X `MHR/SOMA_wrap_lod1.obj` | 1,816,801 |
| IsaacCapture source archive @479063c | ~3.3 MB (verified) |
| `dinov3` source @5aa7e93 (code only) | small; size not measured |
| **Total (official ckpt)** | **≈ 11.49 GB** (11,493,674,261 B + code) |
| **Total (safetensors mirror)** | **≈ 4.39 GB** (4,388,973,300 B + code) |

Plus a Python environment (torch for macOS, etc.), size not measured.

**Steps**

1. Fetch the IsaacCapture archive @479063c and `cd src/python/isaaccapture_egopost`. Create a Python 3.12 venv and install torch (macOS arm64 wheel).
2. Install `requirements.txt` **minus** `onnxruntime-gpu` and `nvidia-cudnn-cu13`, **plus** `onnxruntime` (CPU; the CoreML EP is optional). Install `dinov3` with `--no-deps`.
   - Breaks: the two NVIDIA-only wheels have no macOS builds (verified on PyPI for onnxruntime-gpu).
   - Fix: edit requirements. **~0.5 h.**
3. Download the files in the table above.
   - Either use the official `.ckpt` (needs ~11 GB of RAM for `torch.load`, plus an unpickling trust decision),
   - or the mirror `.safetensors` and apply `MR/recipes/egohand-src/patches/0004-safetensors-weights-only-loader.patch` (it patches upstream `predictor.py` to read safetensors with the `cfg` metadata). **~1 h.**
4. Patch `UP/egohand/models/egohand.py:473-477` (and `soma_wrapper.py:52` if imported) so the SOMA hand layer is built on `"cpu"` (or a configurable device). Pass `mode="torch"` (any non-`"warp"` value) if SOMA must run on MPS.
   - Breaks without this: the hard-coded `device="cuda"`.
   - **~1-2 h** including checking that `NonPersistentModuleWrapper` buffers move with `.to()` **[UNVERIFIED]**.
5. Run the CLI with `--device cpu --dtype float32 --no_mesh`. Leave perf output off. Do not set `PYOPENGL_PLATFORM=egl`.
6. Provide the intrinsics JSON in `PINHOLE` format (`UP/README.md:219-232`) from the iPhone's reported intrinsics. Otherwise the fallback `f = max(w,h)` is used.
7. **Detector / handedness**
   - Either run RT-DETR (ORT CPU EP; 640×640, ~20M params), or better, feed your own boxes and sides through `saved_bboxes.yaml` (`UP/README.md:251`).
   - This avoids the egocentric x-order left/right bootstrap (`tracking.py:155-158`), which will likely swap hands in a user-facing view.
   - The detector itself was trained only on egocentric images, so recall on palm-facing desk views is unknown.
   - **~0.5-1 day** to write a box exporter (e.g. from MediaPipe or Vision boxes).
8. (Optional) MPS for the backbone only. Move `model.backbone` to `mps` and keep SOMA and the rest on CPU, or move everything with the PyTorch skinning fallback. Patch `torch.autocast("cuda", …)` → `"mps"` in `predictor.py:705` and the CUDA syncs.
   - Risks: DINOv3 RoPE/bf16 LayerNorm ops on MPS **[UNVERIFIED]**.
   - **~1-3 days [ESTIMATE].**

**Expected throughput [ESTIMATE; no source]**

- ViT-H+/16 at 256 px ≈ 261 tokens × 2 × ~0.84 GFLOP ≈ **0.44 TFLOP per hand crop**, so ~0.9 TFLOP per two-hand frame.
- M2 Max CPU fp32: order of **1-3 s per frame**. M2 Max GPU via MPS fp32/fp16: order of **0.1-0.3 s per frame**.
- So a 1-minute 30 fps clip (1,800 frames) is about 0.5-1.5 h on CPU and about 3-10 min on MPS.
- Acceptable for offline pseudo-labelling of a modest corpus; not real-time.

**Memory:** fp32 weights 3.55 GB + MHR asset 0.70 GB + activations. This fits in 32 GB. The official `.ckpt` transiently loads 10.66 GB.

**What will still not work on the Mac:** the posekit integration (TensorRT/trtkit import, Linux-only Pixi features), all FP8/NVFP4 paths, and the CUDA-graph and Warp-CUDA crops.

---

## G. `packages/handtrack` as a lighter alternative

| Item | Fact | Source |
|---|---|---|
| What it is | "MEgATrack's hand-tracking pipeline (DetNet-F, KeyNet-F, the LM pose fit, the tracker) on the UmeTrack hand model". Networks are re-implemented from the MEgATrack supplement (Tables 4 and 5), with an added presence head (and a pinch head). | `MR/packages/handtrack/handtrack/__init__.py:1`; `models/detnet.py:1`; `models/keynet.py:1` |
| Optional UmeTrack network | `umetrack.py` can use Meta's pretrained UmeTrack network from an **external checkout** (`pretrained_models/pretrained_weights.torch`); "at most two perspective views per hand (its trained limit)" | `MR/packages/handtrack/handtrack/umetrack.py:1-7`; `apis/run_pipeline.py:109-114` |
| UmeTrack licence | `facebookresearch/UmeTrack` LICENSE = **"Attribution-NonCommercial 4.0 International"** (CC BY-NC 4.0) | GitHub raw LICENSE |
| handtrack licence | **No licence file** found in `MR/packages/handtrack/` or at the monorepo root, and GitHub's API reports no licence for `rerun-io/examples-monorepo`. **Unlicensed = all rights reserved [legal reading UNVERIFIED].** | local `ls`; GitHub API |
| Training data | UmeTrack + SHOW3D (DetNet 0929); the mix1 DetNet adds GSI six-view and Gen-HumanEgo. UmeTrack data is from the CC BY-NC repo above; SHOW3D licence not checked. | `MR/pixi.toml:3621-3623`; HF sample dataset README |
| Input assumptions | DetNet: **grey** 640×480 letterbox `[b,1,480,640]` (or 4×4-pooled 120×160). KeyNet: grey 96×96 perspective crops + a 21×(u,v,d) keypoint prior. Headset **multi-camera monochrome (fisheye62)** rigs; the tracker relies on a second view "to fix the monocular depth". | `MR/packages/robocap-live/models/MODELS.md:82-108`; `handtrack/tracker.py:215-224`; `umetrack.py:54-62` |
| Output | 21 keypoint heatmaps + per-joint distance, fitted (LM) to the UmeTrack hand model: 22 joint angles + wrist transform, in mm | `MODELS.md:97-108`; `handtrack/reference/upstream.py:23-30` |
| Weights published? | Yes, as ONNX/RKNN/safetensors in a third-party HF *dataset* (sample bundle, rev `09824d17…`, pinned in `MODELS.md:13-16`): `detnet_full.onnx` 5,781,667 B, `keynet.onnx` 7,773,501 B, `model.safetensors` ~5.95 MB. Not gated; **no licence declared** on the dataset card. | HF API; dataset README |
| Stated speed | RK3588 NPU: DetNet FP16 1 frame **2.75 ms** p50; KeyNet INT8 1 crop **1.8 ms**, 4 crops 2.81 ms. RTX 3060 ORT CUDA: DetNet 2.0 ms; KeyNet 4 crops 2.08 ms. ORT CPU (Ryzen) is used for correctness only (no timing). | `MR/packages/robocap-live/models/MODELS.md:112-168, 192-194` |
| Stated accuracy | DetNet box recall @IoU≥0.5: 0929 = 0.86 (UmeTrack) / 0.69 (SHOW3D) / 0.03 (GSI) / 0.05 (Gen-HumanEgo); mix1-upright = 0.61 / 0.50 / 0.33 / 0.35. KeyNet GT error ~4.3 net px (held-out). | HF sample dataset README; `MODELS.md:207-214` |
| Relevance | Tiny (≈6-8 MB per net) and real-time even on an NPU. But it is grey, headset-egocentric and multi-view, uses CC BY-NC upstream data and model, and has no licence on the monorepo code or weights. **As shipped it is not a drop-in for single-RGB desk view [ESTIMATE]**; it is useful as an architectural template (DetNet + KeyNet + fit) for a model we would train ourselves. | — |

---

## Things I could not verify

- The exact DINOv3 ViT-H+/16 parameter count. 840M is Meta's figure, not checked here; total 883.5M is from the model card.
- Whether upstream EgoHand actually completes on CPU or MPS after the patches (not run).
- Whether Warp CPU kernels compile and run on macOS arm64 under 1.11.1. A wheel exists; runtime was not tested.
- That the third-party safetensors mirror is bit-identical to NVIDIA's `.ckpt` (claimed in the mirror's card).
- Licences of SHOW3D and of the purchased training data; final legal status of DINOv3/SAM flow-down to pseudo-labels.
- SOMA-X file sizes at the exact pinned revisions (sizes given are at the current head).
- How well the model and detector do on palm-towards-camera, desk-level views. There is no published evaluation.
