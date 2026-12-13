# Licensing due diligence: hand-tracking models, code, rigs and datasets

**Retrieved:** 2026-12-04 (all URLs below were fetched on this date unless noted).
**Scope:** engineering due diligence for a commercial macOS hand-tracking input product. **This is not legal advice.** Items that need a lawyer are listed in section 4.

**Verification status legend**
- `verified from licence text`: I read the licence or terms text itself at the cited URL.
- `verified from model card / repo metadata only`: I read a licence *statement* (model card, README, HF/GitHub/PyPI metadata), not a full licence document specific to the asset.
- `unverified`: I could not reach a primary source, or the asset has no stated licence.

**Column key for the runtime / teacher / eval columns:** OK = the text permits it. Conditional = permitted with obligations listed in section 2. NO = the text prohibits it. Counsel = the text is ambiguous for this use.

---

## 1. Summary table

| Asset | What it is | Licence (exact name + version) | Runtime in shipped commercial product | Offline teacher / pseudo-label generator for a model we ship | Internal evaluation only | Primary source URL | Verification status |
|---|---|---|---|---|---|---|---|
| MediaPipe framework code | Inference framework | Apache License 2.0 | OK (Apache notices) | OK | OK | https://raw.githubusercontent.com/google-ai-edge/mediapipe/master/LICENSE | verified from licence text |
| MediaPipe Hand Landmarker weights (`hand_landmarker.task`, Lite/Full) | Palm detector + 21-keypoint landmark model | Apache License, Version 2.0 (per the official model card, "LICENSED UNDER") | OK (Apache notices) | OK | OK | Model card PDF: https://storage.googleapis.com/mediapipe-assets/Model%20Card%20Hand%20Tracking%20(Lite_Full)%20with%20Fairness%20Oct%202021.pdf ; official model link: https://huggingface.co/litert-community/MediaPipe-HandLandmarker-Full | verified from model card / repo metadata only (the card names Apache 2.0, and Apache 2.0 itself is a standard text) |
| `fasthands` code (VimalMollyn/Mediapipe-Hands-PyTorch-CoreML, PyPI `fasthands` 0.4.0) | PyTorch/CoreML port of MediaPipe Hands | MIT | OK | OK | OK | https://raw.githubusercontent.com/VimalMollyn/Mediapipe-Hands-PyTorch-CoreML/main/LICENSE | verified from licence text |
| `fasthands` converted Google weights (`hand_detector`, `hand_landmarks_detector`) | MediaPipe weights converted to .pt/.mlpackage | Apache 2.0 (stated in the fasthands LICENSE as derived from Google's weights) | OK (Apache notices; keep Google copyright) | OK | OK | same LICENSE file | verified from licence text (the fasthands notice) + model card |
| `fasthands` `*_whim` weights (`hand_detector_whim`, `hand_landmarks_detector_whim`; **default detector in fasthands 0.4.0 wheel**) | MediaPipe detector/landmarker fine-tuned on WHIM | No licence of its own. Upstream: Apache 2.0 (Google) **plus** training data WHIM = CC BY-NC-ND 4.0. The package mislabels them as "Model weights © Google, Apache 2.0" | NO (do not ship until counsel clears it) | Counsel (treat as NO) | Counsel | https://raw.githubusercontent.com/VimalMollyn/Mediapipe-Hands-PyTorch-CoreML/main/TRAINING.md ; PyPI wheel `fasthands-0.4.0-py3-none-any.whl` | verified from model card / repo metadata only |
| WHIM dataset | In-the-wild hand dataset (YouTube frames + MANO-based annotations) | CC BY-NC-ND 4.0 (HF metadata) | NO | NO | Counsel | https://huggingface.co/datasets/rolpotamias/WHIM ; https://huggingface.co/api/datasets/rolpotamias/WHIM | verified from model card / repo metadata only (the HF card has only `license: cc-by-nc-nd-4.0`, and the CC text was read via the WiLoR copy) |
| `fasthamer` code (PyPI 0.8.1, VimalMollyn/fasterhamer) | CoreML HaMeR runtime | MIT (code only, by its own note) | OK for the code only | OK for the code only | OK | https://raw.githubusercontent.com/VimalMollyn/fasterhamer/main/LICENSE | verified from licence text |
| `fasthamer` model bundle (`fasthamer-assets-v2.zip`, ViT-H HaMeR converted) + `mano2soma-x` regressor (`fasthamer-soma-v2.zip`) | Converted HaMeR weights; MANO→SOMA regressor | No explicit licence. Author: "treat it … as a research asset". Upstream HaMeR (see below) | NO (counsel) | Counsel (treat as NO) | Counsel | https://raw.githubusercontent.com/VimalMollyn/fasterhamer/main/README.md (License section) ; https://api.github.com/repos/VimalMollyn/fasterhamer/releases | verified from model card / repo metadata only |
| NVIDIA EgoHand v1 weights (`egohand_s060000.ckpt`) | 883.5M-param 3D hand model (DINOv3 backbone, SOMA/MHR output) | OpenMDW-1.1 ("ADDITIONAL INFORMATION: Apache 2.0"). **Plus upstream:** SAM License (Nov 19 2025) + DINOv3 License (Aug 19 2025) via weight lineage | Conditional (OpenMDW + Meta SAM/DINOv3 pass-through terms) | Conditional, likely OK (OpenMDW frees outputs; Meta terms do not restrict outputs) | OK | https://huggingface.co/nvidia/EgoHand-v1 ; https://github.com/OpenMDW/OpenMDW/blob/main/1.1/LICENSE.OpenMDW-1.1 | verified from licence text (OpenMDW, SAM, DINOv3) |
| OpenMDW 1.1 | Licence text | OpenMDW License Agreement v1.1 | n/a | n/a | n/a | https://raw.githubusercontent.com/OpenMDW/OpenMDW/main/1.1/LICENSE.OpenMDW-1.1 | verified from licence text |
| DINOv3 (Meta) | ViT backbone code and weights | DINOv3 License (Last Updated August 19, 2025), a custom Meta licence | Conditional (commercial use not prohibited; pass-through, trade-control, no-reverse-engineering terms) | Conditional | OK | https://raw.githubusercontent.com/facebookresearch/dinov3/main/LICENSE.md | verified from licence text |
| SAM 3D Body (`facebook/sam-3d-body-dinov3`) | Body mesh model; EgoHand backbone init | SAM License (Last Updated November 19, 2025) | Conditional (same family of terms as DINOv3) | Conditional | OK | https://raw.githubusercontent.com/facebookresearch/sam-3d-body/main/LICENSE ; HF card metadata `license_name: sam-license` (HF LICENSE file is gated) | verified from licence text (GitHub copy; HF copy is gated and was not read) |
| SOMA-X (NVlabs) code + HF assets (`SOMAHand.npz`, `SOMA_neutral.npz`, rig) | Unified body/hand rig; EgoHand output representation | Apache License 2.0 | OK (Apache notices). See the MANO/SMPL OBJ caveat | OK | OK | https://github.com/NVlabs/SOMA-X ; https://huggingface.co/nvidia/SOMA-X | verified from model card / repo metadata only (GitHub licence = Apache-2.0, HF card `license: apache-2.0`, README licence section) |
| MHR (Meta Momentum Human Rig) code + assets | Body rig; EgoHand shape space | Apache License 2.0 (repo LICENSE, and a `LICENSE.txt` inside the release asset zip) | OK (Apache notices) | OK | OK | https://github.com/facebookresearch/MHR ; https://github.com/facebookresearch/MHR/releases/download/v1.2.2/mhr-assets-v1-common.zip | verified from licence text |
| IsaacCapture `src/python/isaaccapture_egopost` | EgoHand inference pipeline | OpenMDW-1.1 for this directory (REUSE.toml). Repo default is Apache 2.0 | Conditional (OpenMDW notices + its third-party list) | OK | OK | https://raw.githubusercontent.com/NVIDIA/IsaacCapture/main/REUSE.toml ; .../isaaccapture_egopost/THIRD_PARTY_LICENSES.md | verified from licence text |
| NVIDIA RT-DETR Hand Detector v1 (used by egopost) | 2D hand detector | OpenMDW-1.1 (+ "ADDITIONAL INFORMATION: Apache 2.0") | Conditional (same as EgoHand; upstream lineage not investigated) | OK | OK | https://huggingface.co/nvidia/RT-DETR-Hand-Detector-v1 | verified from model card / repo metadata only |
| GEM-X (NVlabs) | Fine-tuning/training code | Apache 2.0 default, with some files under OpenMDW-1.1 | OK | OK | OK | https://github.com/NVlabs/GEM-X (LICENSE + README §License) | verified from licence text |
| HaMeR code (geopavlakos/hamer) | 3D hand mesh recovery | MIT | OK for the code only (needs MANO at runtime) | Code OK | OK | https://raw.githubusercontent.com/geopavlakos/hamer/main/LICENSE.md | verified from licence text |
| HaMeR released weights (`hamer_demo_data.tar.gz`) | ViT-H (ViTPose-H init) + MANO head | **No separate weights licence stated.** Trained on FreiHAND, InterHand2.6M, MTC, RHD, COCO-WholeBody, Halpe, MPII-NZSL, HO3D, H2O3D, DexYCB (NC/research-only sets) with MANO supervision | Counsel (treat as NO) | Counsel (treat as NO) | Counsel | https://github.com/geopavlakos/hamer ; https://raw.githubusercontent.com/geopavlakos/hamer/main/hamer/configs_hydra/data/mix_all.yaml | unverified (no weights licence exists to verify) |
| WiLoR code + weights (`wilor_final.ckpt`, `detector.pt`) | 3D hand localisation + reconstruction | CC BY-NC-ND 4.0 ("WiLoR models fall under the CC-BY-NC--ND License") | NO | NO (counsel; see claim 6) | Counsel | https://raw.githubusercontent.com/rolpotamias/WiLoR/main/license.txt ; README §License | verified from licence text |
| WiLoR detector runtime dependency: Ultralytics | YOLO library | AGPL-3.0 (or a paid Ultralytics Enterprise licence) | NO without an Enterprise licence | Counsel (internal use only) | OK internally (AGPL triggers on distribution/network use) | https://raw.githubusercontent.com/ultralytics/ultralytics/main/LICENSE ; README | verified from licence text |
| WiLoR-mini (warmshao/WiLoR-mini; **not on PyPI** as `wilor-mini`/`wilor_mini`; installed via git) + HF `warmshao/WiLoR-mini` | Packaged WiLoR inference | GitHub: no licence. HF repo: no licence metadata, and it **re-hosts `MANO_RIGHT.pkl`** | NO | NO | NO (do not download MANO from this mirror) | https://github.com/warmshao/WiLoR-mini ; https://huggingface.co/api/models/warmshao/WiLoR-mini | verified from model card / repo metadata only |
| wilor-mlx (lyonsno/wilor-mlx, HF `BasinShapers/wilor-mlx`) | MLX port of WiLoR-mini | Labelled MIT, but the weights are converted CC BY-NC-ND WiLoR weights, so the MIT label cannot override upstream ND/NC | NO | NO | Counsel | https://huggingface.co/BasinShapers/wilor-mlx ; https://github.com/lyonsno/wilor-mlx | verified from model card / repo metadata only |
| `wilor-nano` | (requested) | Not found on PyPI or GitHub search | n/a | n/a | n/a | https://pypi.org/pypi/wilor-nano/json (404) | unverified (not found) |
| Fast-HaMeR (hunainahmedj/Fast-HaMeR) | KD students of HaMeR | MIT (copy of HaMeR's MIT, © UC Regents). No released student weights found in README | Code OK; any weights you train inherit the data/MANO problem | Code OK | OK | https://github.com/hunainahmedj/Fast-HaMeR (LICENSE.md) | verified from licence text |
| MobRecon / HandMesh (SeanChenxy/HandMesh) | Lightweight mesh regressor | MIT (code). Checkpoints on Google Drive/Baidu have no licence; they need MANO; trained on FreiHAND (+ Human3.6M, complement data "released for research purpose") | Code OK; checkpoints NO | Code OK; checkpoints Counsel | Counsel | https://raw.githubusercontent.com/SeanChenxy/HandMesh/main/LICENSE ; README | verified from licence text (code); checkpoints unverified |
| MANO hand model | Parametric hand model (MPI) | "Software Copyright License for non-commercial scientific research purposes" (MPG) | NO | NO | NO (non-commercial scientific research only; a commercial licence is available from MPI) | https://mano.is.tue.mpg.de/license.html | verified from licence text |
| Apple Vision `VNDetectHumanHandPoseRequest` | OS framework API | Apple Developer Program License Agreement / macOS SDK terms (not read in this review) | OK in principle (no weights to license) | Counsel (check the DPLA for any ML-training restriction) | OK | https://developer.apple.com/documentation/vision/vndetecthumanhandposerequest | unverified (agreement text not read) |
| FreiHAND | Hand pose/shape dataset | Custom terms: "research purposes only … Any commercial use is prohibited" | NO | NO | Counsel (likely NO) | https://github.com/lmb-freiburg/freihand (README §Terms of use) | verified from licence text |
| InterHand2.6M | Interacting-hands dataset | CC BY-NC 4.0 | NO | NO | Counsel | https://github.com/facebookresearch/InterHand2.6M (LICENSE + README) | verified from licence text |
| HO-3D (and H2O-3D) | Hand-object dataset | Custom terms: "academic research only … non-commercial" | NO | NO | NO (limited to researchers at educational/research institutes) | https://github.com/shreyashampali/ho3d (README §Terms of use) | verified from licence text |
| DexYCB | Hand-object grasp dataset | CC BY-NC 4.0 (toolkit code: GPL-3.0) | NO | NO | Counsel | https://dex-ycb.github.io/ ; https://github.com/NVlabs/dex-ycb-toolkit | verified from licence text (statement + link on the official site) |
| HOT3D | Egocentric hand-object dataset (Aria/Quest) | HOT3D Dataset License Agreement (May 29 2024): sequences CC BY-SA 4.0; **hand annotations CC BY-NC-SA 4.0**; 3D object models CC BY-SA 4.0 with a no-sell modification; MANO-format annotations also need the MANO licence | NO (hand data) | NO (hand data) | Counsel | https://www.projectaria.com/datasets/hot3d/license/ | verified from licence text |
| EgoDex (Apple) | Egocentric dexterous-manipulation video | Dataset: "CC-by-NC-ND terms" (no version stated). Code: Apple sample-code licence | NO | NO | Counsel | https://github.com/apple/ml-egodex (README §License, LICENSE) | verified from model card / repo metadata only |
| AssemblyHands | Egocentric 3D hand pose | CC BY-NC 4.0 | NO | NO | Counsel | https://assemblyhands.github.io/ ; https://github.com/facebookresearch/assemblyhands-toolkit | verified from licence text |
| H2O (two hands + objects) | Egocentric dataset (ETH) | ETH Zurich "h2o Dataset Terms Of Use" (academic only, no commercial, no transfer, deletion on request) | NO | NO | NO | https://h2odataset.ethz.ch/ | verified from licence text |
| RHD (Rendered Hand Pose) | Synthetic dataset | Custom terms: "research purposes only … Any commercial use is prohibited" | NO | NO | Counsel (likely NO) | https://lmb.informatik.uni-freiburg.de/resources/datasets/RenderedHandposeDataset.en.html | verified from licence text |
| HInt (from HaMeR) | 2D hand keypoint annotations on Hands23/New Days, EPIC-KITCHENS VISOR, Ego4D frames | Repo: MIT. No dataset-specific licence stated; images remain under their source-dataset terms (Ego4D licence etc.) | NO | Counsel (treat as NO) | Counsel | https://github.com/ddshan/hint | unverified for the data (only the repo's MIT is verified) |

---

## 2. Per-asset notes

### 2.1 Google MediaPipe Hand Landmarker
- **Code:** Apache 2.0 (`LICENSE` at https://raw.githubusercontent.com/google-ai-edge/mediapipe/master/LICENSE).
- **Model:** the official Hand Landmarker page (https://ai.google.dev/edge/mediapipe/solutions/vision/hand_landmarker) now links "Model card" to https://huggingface.co/litert-community/MediaPipe-HandLandmarker-Full (HF metadata `license: apache-2.0`). That repo ships the same PDF that Google hosts: "Model Card Hand Tracking (Lite_Full) with Fairness Oct 2021". Page 2 of the PDF reads: **"LICENSED UNDER — Apache License, Version 2.0"**.
- **Training data (card):** "This model was trained and evaluated on images, including consented images captured using a mobile AR application for smartphone cameras". The 3D/world z-values are "provided using synthetic data, obtained via the GHUM model … fitted to 2D point projections". The HF card adds "Trained on approximately 30K real-world images alongside rendered synthetic hand poses".
- **Non-licence caveats in the card (intended use, not a licence restriction):** "The model has been trained on limited datasets and is meant for experimental usage" and "The primary intended application is for research and entertainment purposes." It lists "Hand control" and "Gesture recognition" as intended domains. Surveillance and identity recognition are out of scope.
- **Caveat:** the PDF card is dated Oct 2021. The current `.task` bundle is the 2023 Tasks packaging. Google's docs link this card to the current bundle, so I treat it as applicable, but the bundle has no licence file of its own.

### 2.2 fasthands (Mediapipe-Hands-PyTorch-CoreML)
- **Code:** MIT. The LICENSE appends: "The bundled hand detection and hand landmark model weights are derived from Google's MediaPipe hand_landmarker.task models, licensed under the Apache License, Version 2.0." (https://raw.githubusercontent.com/VimalMollyn/Mediapipe-Hands-PyTorch-CoreML/main/LICENSE)
- **WHIM weights:** TRAINING.md: "Fine-tunes the BlazePalm hand **detector** … on the WHIM dataset". The repo contains `models/hand_detector_whim.pt` and `models/hand_landmarks_detector_whim.pt`. **The PyPI wheel `fasthands-0.4.0` (which I inspected by listing its contents) ships `fasthands/models/hand_detector_whim.mlpackage` and makes it the default**: `__init__.py` says "By default the palm detector is replaced with a WHIM-fine-tuned full-hand-box detector". The package metadata still says only "Model weights © Google, Apache 2.0". No licence addresses the WHIM fine-tune.
- **Engineering consequence:** if fasthands is used, call `fasthands.load(detector="mediapipe")` **and** strip `hand_detector_whim.mlpackage` from anything we redistribute. `fasthamer` inherits the fasthands default (`fasthands_detector=None` → `whim`).

### 2.3 WHIM dataset
- The HF dataset card consists only of `license: cc-by-nc-nd-4.0` (https://huggingface.co/datasets/rolpotamias/WHIM/raw/main/README.md). Images are not hosted: users fetch YouTube frames themselves (https://raw.githubusercontent.com/rolpotamias/WiLoR/main/whim/Dataset_instructions.md), so the third-party YouTube content rights sit on top of the CC licence.
- fasthands TRAINING.md notes that the WHIM GT box is "the tight 778-vertex mesh box". 778 vertices is the MANO mesh, so the annotations are MANO-derived (inference; not stated as such by WHIM).
- CC BY-NC-ND 4.0 grant (WiLoR copy of the text): "reproduce and Share the Licensed Material … for NonCommercial purposes only; and produce and reproduce, but not Share, Adapted Material".

### 2.4 fasthamer / fasterhamer
- **Code:** MIT. The LICENSE adds: "this license covers the fasthamer source code only. The downloadable model assets are derived from the HaMeR checkpoint and the MANO hand model" (https://raw.githubusercontent.com/VimalMollyn/fasterhamer/main/LICENSE).
- **Downloads** (from `src/fasthamer/assets.py` and the GitHub releases):
  - `fasthamer-assets-v2.zip` (~470 MB) is the "ViT-H backbone + MANO head … Contains no MANO data".
  - `fasthamer-soma-v2.zip` (~42 MB) contains the mano2soma-x regressor plus SOMA-X right-hand data.
  - Optionally the user's own MANO via `fasthamer-setup --mano`.
  - Legacy v1 bundles had the "MANO mesh baked in".
- **README §License:** "The mano2soma-x regressor was trained on HaMeR's training annotations, which come from research-only datasets and MANO fits, so treat it — like the HaMeR weights themselves — as a research asset."
- **MANO / SOMA-X:** MANO is not needed by default; `hand_model="soma"` uses SOMA-X. **SOMA-X is needed** in the default path, delivered through fasthamer's own release zip rather than NVIDIA's HF repo. The mano2soma-x source repo (github.com/VimalMollyn/mano2soma-x) returned 404 to me.
- **Internal inconsistency:** the README says the bundle "contains no MANO data", while the LICENSE says the assets "are derived from … the MANO hand model". Counsel should treat the bundle as MANO-derived (the HaMeR head regresses MANO parameters and was trained with MANO).

### 2.5 NVIDIA EgoHand v1 and its upstream chain
**Card** (https://huggingface.co/nvidia/EgoHand-v1/raw/main/README.md):
- "_This model is ready for commercial or non-commercial use._"
- "Use of the associated model is governed by the OpenMDW License Agreement, version 1.1" and "ADDITIONAL INFORMATION: Apache License, Version 2.0."
- Architecture: "DINOv3 vision backbone (initialized from SAM 3D Body …)" and "This model was developed based on DINOv3." 883.5M params. The card lists Linux / NVIDIA Ampere as the supported runtime.
- Training data: in-house purchased real egocentric data, in-house synthetic data (RigPlay/DigitalHuman) and purchased mocap. HOT3D, H2O and EgoDex were used for evaluation only.

**OpenMDW-1.1** (https://raw.githubusercontent.com/OpenMDW/OpenMDW/main/1.1/LICENSE.OpenMDW-1.1):
- Grant: "permission is hereby granted, free of charge, to deal in the Model Materials without restriction, including under all copyright, patent, database, and trade secret rights".
- Obligations on distribution: retain "(1) a copy of this agreement, and (2) all copyright notices and other notices of origin".
- Patent/copyright-suit termination clause.
- **Outputs:** "This agreement does not impose any restrictions or obligations with respect to any use, modification, or sharing of any outputs generated by using the Model Materials."
- **Burden shift:** "YOU ARE SOLELY RESPONSIBLE FOR (1) CLEARING RIGHTS OF OTHER PERSONS THAT MAY APPLY TO THE MODEL MATERIALS". OpenMDW therefore does not warrant that upstream rights are cleared.

**DINOv3 License** (https://raw.githubusercontent.com/facebookresearch/dinov3/main/LICENSE.md, Aug 19 2025):
- No non-commercial restriction. The grant is to "use, reproduce, distribute, copy, create derivative works of, and make modifications to the DINO Materials."
- Pass-through: "If you distribute or make the DINO Materials, or any derivative works thereof, available to a third party, you may only do so under the terms of this Agreement and you shall provide a copy".
- Other restrictions: "Your use of the DINO Materials will not involve or encourage others to reverse engineer, decompile or discover the underlying components". Trade controls / ITAR (no "military or warfare purposes, nuclear … espionage … guns").
- Other terms: indemnity of Meta; Meta may terminate on breach; Meta may modify the terms "effective immediately"; California law.

**SAM License** (https://raw.githubusercontent.com/facebookresearch/sam-3d-body/main/LICENSE, Nov 19 2025):
- Essentially the same structure as DINOv3, plus a patent grant. It has the same derivative-works pass-through, no-reverse-engineering, trade-control, indemnity and unilateral-modification clauses. No non-commercial restriction.
- The HF repo `facebook/sam-3d-body-dinov3` is gated (manual approval; it collects name, DOB, affiliation, etc.) and its card metadata is `license_name: sam-license`. I read the GitHub copy only.

**NVIDIA's own third-party file** (https://raw.githubusercontent.com/NVIDIA/IsaacCapture/main/src/python/isaaccapture_egopost/THIRD_PARTY_LICENSES.md):
- It spells out the lineage: "SAM 3D Body pretrained weights (DINOv3 architecture) → loaded as EgoHand's DINOv3 vision backbone initialization → fine-tuned … → produces the released EgoHand model weights".
- About the SOMA/MHR rig assets it says: "Asset-specific upstream license and attribution confirmation remains pending for `MHR/mhr_model_lod1.pt`, `MHR/base_body_lod1.obj`, and `MHR/SOMA_wrap_lod1.obj`. The SOMA-X repository license alone does not establish the terms for every upstream-derived asset".

**SOMA (rig):**
- Distributed at https://github.com/NVlabs/SOMA-X (Apache-2.0) and https://huggingface.co/nvidia/SOMA-X (card: "This model is ready for commercial use", Apache 2.0).
- Shape PCA data: SizeUSA and TripleGangers, "commercially licensed (purchased by NVIDIA)".
- MANO and SMPL models are "not redistributed".
- **Caveat:** the HF repo nonetheless contains `MANO/base_hand_{left,right}.obj`, `SMPL/base_body.obj`, `SMPLX/base_body.obj` and `SMPL/smpl_anim.npy` (native-topology meshes used for correspondence). These files are not needed for EgoHand, but if they are MPI-derived meshes they should not be bundled (counsel).
- EgoHand needs only `SOMAHand.npz`, `SOMA_neutral.npz`, `SOMA_template_rig.usda`, `SOMA_procedural_transforms.json`, and the three `MHR/*` files.

**MHR:** Apache 2.0 in the repo README ("MHR is licensed under the Apache Software License 2.0"). The release asset zip `mhr-assets-v1-common.zip` contains `LICENSE.txt` = Apache 2.0, which I read. NVIDIA's "pending" note concerns the copies re-hosted in SOMA-X. The upstream Meta originals carry Apache 2.0. A second copy of MHR is also shipped inside the gated SAM 3D Body HF repo (`assets/mhr_model.pt`), under the SAM License.

**Inference code:**
- IsaacCapture root `LICENSE.md` is Apache 2.0, but `REUSE.toml` sets `path = "src/python/isaaccapture_egopost/**"` → `SPDX-License-Identifier = "LicenseRef-OpenMDW-1.1"`.
- The egopost README carries a disclaimer: "This software automatically retrieves … external materials … governed by their own terms".

**Fine-tuning code:** GEM-X README: "The default source license is Apache 2.0. Adapted Hand processing files … retain their `LicenseRef-OpenMDW-1.1` notices … Model weights, geometry assets, and dependencies retain their respective terms."

### 2.6 HaMeR
- Code: MIT (https://raw.githubusercontent.com/geopavlakos/hamer/main/LICENSE.md). The README says nothing about a separate licence for the weights (`fetch_demo_data.sh` → Google Drive / utexas tarball).
- MANO: "you also need to download the MANO model … register to get access".
- Training mix (`mix_all.yaml`): FREIHAND, INTERHAND26M, MTC, RHD, COCOW, HALPE, MPIINZSL, HO3D, H2O3D, DEX.
- The backbone is initialised from ViTPose-H (`vitpose_backbone.pth`, `context_dim: 1280 # from vitpose-H`). ViTPose code is Apache 2.0 (header read). I did not investigate the ViTPose weights' training-data terms.
- Because the weights are trained on NC/research-only data with MANO supervision, MIT on the code does not clearly cover the weights.

### 2.7 WiLoR, WiLoR-mini, wilor-mlx
- README: "WiLoR models fall under the CC-BY-NC--ND License. This repository depends also on Ultralytics library and MANO Model". `license.txt` is "Attribution-NonCommercial-NoDerivatives 4.0 International".
- The HF Space `rolpotamias/WiLoR` metadata says `cc-by-nc-2.0`, which is inconsistent but no more permissive.
- The detector is loaded with `from ultralytics import YOLO` (`demo.py`). Ultralytics is AGPL-3.0 and offers an "Enterprise License" for "integration of Ultralytics software and AI models into business products".
- **WiLoR-mini:** its HF repo `warmshao/WiLoR-mini` has no licence and contains `pretrained_models/MANO_RIGHT.pkl`, which conflicts with MANO's "No Distribution" clause. Do not use it as a MANO source.
- **wilor-mlx:** relabels converted WiLoR weights as MIT. CC BY-NC-ND forbids sharing Adapted Material, so the MIT label is not effective against upstream (counsel to confirm).

### 2.8 Fast-HaMeR and MobRecon
- **Fast-HaMeR:** the LICENSE.md is HaMeR's MIT. It needs MANO and HaMeR training data. I found no released student checkpoints in the README.
- **MobRecon / HandMesh:** code is MIT. The README says: "You should accept MANO LICENCE". Checkpoints are trained on FreiHAND (and Human3.6M for CMR) and hosted on Drive/Baidu without a licence. The complement data says it was "released for research purpose".

### 2.9 MANO (https://mano.is.tue.mpg.de/license.html)
- Title: "Software Copyright License for non-commercial scientific research purposes".
- Grant: "for the sole purpose of performing non-commercial scientific research, non-commercial education, or non-commercial artistic projects".
- "Any other use, in particular any use for commercial … purposes is prohibited. This includes, without limitation, incorporation in a commercial product, use in a commercial service, or production of other artifacts for commercial purposes."
- "This license also prohibits the use of the Software to train methods/algorithms/neural networks/etc. for commercial, pornographic, military, surveillance, or defamatory use of any kind."
- "No Distribution … shall not be copied, shared, distributed".
- "For commercial uses of the Software, please send email to ps-license@tue.mpg.de".

### 2.10 Apple Vision
`VNDetectHumanHandPoseRequest` is part of the macOS Vision framework. No weights are licensed separately; use is governed by Apple's developer agreements / SDK terms. **I did not read the Apple Developer Program License Agreement in this review**, so whether it restricts using Vision outputs to train another model is unverified.

### 2.11 Datasets: decisive clauses
The CC BY-NC definition applies to InterHand2.6M, DexYCB, AssemblyHands and the HOT3D hand data: "NonCommercial means not primarily intended for or directed towards commercial advantage or monetary compensation."

| Dataset | Decisive clause and source |
|---|---|
| FreiHAND | "This dataset is provided for research purposes only and without any warranty. Any commercial use is prohibited." (lmb-freiburg/freihand README) |
| RHD | Identical wording on the LMB RHD page. |
| InterHand2.6M | "InterHand2.6M is CC-BY-NC 4.0 licensed, as found in the LICENSE file." The LICENSE is "Attribution-NonCommercial 4.0 International". |
| HO-3D | "for academic research only and it is free to researchers from educational or research institutes for non-commercial purposes … not redistribute, modificate, or commercial usage of this dataset in any way or form". |
| DexYCB | "DexYCB is licensed under CC BY-NC 4.0" (dex-ycb.github.io). The toolkit code is GPL-3.0. |
| HOT3D | Sequences "CC BY-SA"; "Hand annotations ('Hand data') is licensed under CC BY-NC-SA" (links to by-nc-sa/4.0); 3D models "CC BY-SA … You shall not sell the Licensed Material, or incorporate the Licensed Material into a product to be sold". MANO-format hand annotations additionally need the MANO licence. |
| EgoDex | "The dataset is available under CC-by-NC-ND terms." No version is stated. |
| AssemblyHands | "licensed by us under a Creative Commons Attribution-NonCommercial 4.0 International License". |
| H2O | "(b) is to be used only for the academic purposes; (c) will not be used for commercial purposes; (d) will not be transferred to any third party." ETH may demand deletion. |
| HInt | No data licence stated. Built on Hands23/New Days, EPIC-KITCHENS VISOR and Ego4D frames; Ego4D frames must be obtained under the Ego4D licence. |

---

## 3. Contradictions with prior claims

| # | Prior claim | Verdict | Evidence |
|---|---|---|---|
| 1 | "MANO's licence explicitly prohibits commercial products, commercial services, and training neural networks for commercial use." | **Confirmed.** | https://mano.is.tue.mpg.de/license.html: "incorporation in a commercial product, use in a commercial service, or production of other artifacts for commercial purposes" and "prohibits the use of the Software to train methods/algorithms/neural networks/etc. for commercial … use". It also bans distribution. A commercial licence is offered via ps-license@tue.mpg.de. |
| 2 | "InterHand2.6M is CC BY 4.0 on the Kaggle mirror" vs "CC-BY-NC 4.0" | **CC BY-NC 4.0 confirmed** from the licensor (facebookresearch/InterHand2.6M LICENSE + README). **The Kaggle claim is unverified:** the Kaggle API returned no results without authentication and I could not read any mirror page. Even if a mirror shows CC BY 4.0, a third-party uploader cannot relicense Meta's data, so the mirror label should be treated as a mislabel. | https://github.com/facebookresearch/InterHand2.6M |
| 3a | "WiLoR weights are CC-BY-NC-ND" | **Confirmed** (repo `license.txt` = CC BY-NC-ND 4.0; README: "WiLoR models fall under the CC-BY-NC--ND License"). Minor inconsistency: the HF Space metadata says `cc-by-nc-2.0`. | https://github.com/rolpotamias/WiLoR |
| 3b | "WiLoR uses a ViT-L backbone" vs "ViT-H/16, ~610M params" | **ViT-L refuted. ViT-H/16 confirmed from code.** The repo's `wilor/models/backbones/vit.py` builds `img_size=(256, 192), patch_size=16, embed_dim=1280, depth=32, num_heads=16` (ViT-Huge/16), initialised from `vitpose_backbone.pth`. The paper (arXiv 2409.12259v1 HTML) does not name ViT-L or ViT-H and gives **no parameter count for WiLoR**; it says only that HaMeR is "composed of more than 0.5 billion parameters". **~610M is not verified.** `wilor_final.ckpt` is 2,564,989,533 bytes and the fp32 MLX port is "2.4 GB". Both are consistent with roughly 600-640M fp32 parameters, but checkpoint size is not a parameter count. | https://raw.githubusercontent.com/rolpotamias/WiLoR/main/wilor/models/backbones/vit.py ; https://arxiv.org/html/2409.12259v1 |
| 4 | "NVIDIA EgoHand-1.0 (SOMA/MHR-based, OpenMDW 1.1 / Apache 2.0) is explicitly cleared for commercial deployment" | **Partly true, but not end-to-end as stated. Open for counsel.** See the breakdown below this table. | §2.5 |
| 5 | "MediaPipe Hand Landmarker weights are Apache 2.0." | **Confirmed** from the official model card PDF ("LICENSED UNDER Apache License, Version 2.0") and the official HF model page (`license: apache-2.0`). The card does flag "meant for experimental usage" (not a licence term). | §2.1 |
| 6 | Do licences say anything about using a non-commercial model's OUTPUTS to train a commercial model? | **Mostly silent; two explicit texts.** See the breakdown below this table. | §2 |

**Claim 4 in detail:**
- What is true: NVIDIA's card does say "ready for commercial or non-commercial use"; SOMA-X and MHR are Apache 2.0; none of the Meta upstream licences (DINOv3, SAM) contain a non-commercial restriction.
- Why "explicitly cleared" overstates it:
  - (a) The released weights are, per NVIDIA's own THIRD_PARTY_LICENSES, a derivative of SAM 3D Body weights built on DINOv3. Both Meta licences require that derivatives be distributed "only … under the terms of this Agreement". Shipping the EgoHand weights in our app would therefore plausibly carry the SAM/DINOv3 terms (a copy of the agreements, no reverse engineering, trade-control compliance, indemnity, Meta's unilateral right to modify, termination). That sits uneasily with OpenMDW's "without restriction".
  - (b) OpenMDW makes the recipient "SOLELY RESPONSIBLE FOR … CLEARING RIGHTS OF OTHER PERSONS".
  - (c) NVIDIA itself lists MHR asset licence confirmation as "pending" for the SOMA-X-hosted copies.
  - (d) The SOMA-X HF repo also holds MANO/SMPL-topology OBJs that should not be bundled.
- Net: commercially usable with Meta-licence compliance work; no MANO dependency; training data is NVIDIA-purchased.

**Claim 6 in detail.** Texts that do address outputs or derived artefacts:
- **OpenMDW-1.1** (EgoHand, RT-DETR Hand): "does not impose any restrictions or obligations with respect to any use, modification, or sharing of any outputs". This explicitly frees pseudo-labels from the OpenMDW layer only.
- **MANO:** prohibits "production of other artifacts for commercial purposes" and use "to train methods/algorithms/neural networks/etc. for commercial … use". MANO meshes and parameters produced for a commercial training set fall squarely within this.

Texts that mention outputs but do not restrict them:
- **DINOv3 / SAM:** they mention "output and results" only in the warranty disclaimer and the litigation-termination clause. There is no restriction on using outputs and no explicit permission.

Texts that are silent:
- **CC BY-NC(-ND/-SA) 4.0** (WiLoR, WHIM, InterHand2.6M, DexYCB, AssemblyHands, HOT3D hands, EgoDex) say nothing about model outputs. The open questions are whether running the model inside commercial R&D is itself a non-NonCommercial "use" (the CC grant covers reproduce/Share "for NonCommercial purposes only"), and whether outputs are "Adapted Material". The licence also says "where Exceptions and Limitations apply to Your use, this Public License does not apply", which is relevant to a text-and-data-mining analysis.
- **FreiHAND / RHD / HO-3D / H2O** custom terms prohibit "any commercial use" of the dataset. They do not mention models trained on them or those models' outputs.
- **HaMeR weights** have no licence at all.
- **fasthamer's** "treat it … as a research asset" is advice, not a licence term.

---

## 4. Open questions for counsel

1. **Pseudo-labels from NC models:** is using WiLoR (CC BY-NC-ND), HaMeR (unlicensed weights trained on NC data) or the fasthands WHIM detector as an offline teacher, and then shipping a student trained on those labels, permissible? Do the CC "NonCommercial" scope and the "Exceptions and Limitations" carve-out (e.g., EU/UK/US TDM or fair-use doctrines) change the answer?
2. **Are fine-tuned weights "Adapted Material"?** This applies to (a) fasthands `*_whim` weights trained on CC BY-NC-ND WHIM, and (b) the MIT-labelled wilor-mlx conversion of CC BY-NC-ND weights.
3. **EgoHand pass-through:** does shipping EgoHand weights (or a distillation of them) inside a paid app require distributing under the SAM License and DINOv3 License terms? Is the "no reverse engineering … discover the underlying components" clause compatible with our product, and with on-device extraction risk? What happens if Meta unilaterally modifies the licences?
4. **Is a model distilled from EgoHand a "derivative work" of DINOv3/SAM Materials,** given that OpenMDW frees outputs but the Meta licences are silent on outputs?
5. **Internal evaluation by a for-profit company** on CC BY-NC datasets (InterHand2.6M, DexYCB, AssemblyHands, HOT3D hands, EgoDex, WHIM): is this "primarily intended for or directed towards commercial advantage"? For HO-3D and H2O ("academic research only", "academic purposes") the text looks like it excludes a company outright.
6. **MANO:** should we obtain a commercial MANO licence from MPI (ps-license@tue.mpg.de), or avoid MANO entirely? Does MANO taint datasets whose annotations are MANO fits (WHIM, HOT3D `mano_*`, FreiHAND, DexYCB, InterHand2.6M NeuralAnnot), even when we only use their 3D joints?
7. **SOMA-X HF repo** contains `MANO/base_hand_*.obj` and `SMPL*/base_body.obj`. Are these MPI-derived? We should exclude them from any bundle regardless.
8. **Ultralytics AGPL-3.0:** are YOLO weights trained with Ultralytics (WiLoR `detector.pt`) themselves AGPL "AI models" as Ultralytics asserts?
9. **Apple Developer Program License Agreement:** any restriction on using Vision framework outputs as training labels?

---

## 5. Practical conclusions

**(a) Clean to ship at runtime (with standard notice obligations):**
- **MediaPipe Hand Landmarker** (`hand_landmarker.task`, Apache 2.0) and the MediaPipe framework (Apache 2.0).
- **fasthands** code (MIT) with the **original Google-derived weights only**: `detector="mediapipe"`, and remove `hand_detector_whim.mlpackage` from the bundle.
- **Apple Vision** hand pose (OS API, no weights; DPLA not reviewed).
- **MHR** (Apache 2.0, from Meta's own release) and **SOMA-X** core hand assets (Apache 2.0). Bundle only `SOMAHand.npz`, `SOMA_neutral.npz`, `SOMA_template_rig.usda`, `SOMA_procedural_transforms.json` and the MHR files, never the `MANO/` or `SMPL*/` folders.
- **Conditional (needs counsel sign-off on Meta pass-through):** NVIDIA **EgoHand v1** + RT-DETR Hand Detector (OpenMDW-1.1), with SAM License + DINOv3 License compliance. In practice, at 883.5M params and Linux/NVIDIA as the supported runtime, it is a poor fit for on-device macOS anyway.

**(b) Training-time teacher / pseudo-label generator:**
- **Clean:** MediaPipe Hand Landmarker (Apache 2.0); fasthands with Google weights; Apple Vision (subject to a DPLA check).
- **Best 3D-mesh teacher candidate: NVIDIA EgoHand v1.** OpenMDW explicitly frees outputs, the Meta licences have no NC restriction and do not restrict outputs, the training data was purchased or synthetic, and it needs no MANO. Outputs should be in SOMA/MHR (Apache) space. Run the IsaacCapture egopost pipeline (OpenMDW) or GEM-X (Apache/OpenMDW). Get counsel's view on question 4 before relying on it.
- **Not clean (treat as no until counsel says otherwise):** WiLoR, HaMeR weights, fasthamer bundle, mano2soma-x regressor, fasthands `*_whim`, MobRecon checkpoints, and anything producing MANO meshes or parameters.

**(c) Evaluation only (internal, not shipped, results not used for training). Each still needs a counsel decision on question 5:**
- CC BY-NC 4.0 / NC-SA / NC-ND datasets: InterHand2.6M, DexYCB, AssemblyHands, HOT3D (hand data), EgoDex, WHIM.
- Research-only with no explicit academic-institution limitation: FreiHAND, RHD.
- NC model weights run purely as comparison baselines: WiLoR, HaMeR/fasthamer. Note that HaMeR, fasthamer-mano and WiLoR all require MANO at runtime, and MANO's grant is limited to non-commercial scientific research. Use the SOMA path of fasthamer to avoid MANO, but its regressor remains a "research asset".

**(d) Avoid:**
- **MANO** in any shipped or commercial-training path, unless we buy a commercial licence.
- **HO-3D / H2O-3D** and **H2O**: these terms limit use to academic researchers/purposes, which looks incompatible even with company-internal evaluation.
- **WiLoR-mini HF repo** (re-hosts `MANO_RIGHT.pkl`; no licence).
- **wilor-mlx** "MIT" weights (a converted NC-ND model).
- The **Ultralytics**-based WiLoR detector in anything shipped (AGPL-3.0).
- The **fasthands default WHIM detector** in anything shipped.
- **HInt** for training (no data licence; Ego4D terms).
- Any **Kaggle re-upload** of InterHand2.6M claiming CC BY.

---

### Items I could not verify
- InterHand2.6M Kaggle mirror licence label (Kaggle API needs authentication; no mirror page was read).
- WiLoR parameter count (~610M is not stated in the paper text I read; only checkpoint sizes are known).
- HaMeR weights licence (none published).
- HInt annotation licence (none stated).
- EgoDex CC licence version (only "CC-by-NC-ND" stated).
- SAM 3D Body HF `LICENSE` file (gated; I read the GitHub copy).
- mano2soma-x source repository (404).
- Apple Developer Program License Agreement text (not fetched).
- ViTPose pretrained-weights data terms (only the ViTPose code licence header was read).
- Upstream lineage of NVIDIA RT-DETR Hand Detector v1 (backbone pretraining not investigated).
- `wilor-nano` (not found anywhere).
