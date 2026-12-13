# Hand-tracking model survey, December 2026: has the project locked onto the first model it found?

**Date:** 2026-12-04. Desk research only: web search and reading primary pages. **No model was downloaded, converted, run or measured for this report.** Every speed figure below is a published number on the hardware named next to it. None of them is an iPhone measurement unless the row says so. My own reasoning is marked **ESTIMATE**.

Read first: `synthesis.md`, `licensing.md`, `egohand-feasibility.md`, `ADR-0001`. Licence facts already verified there are not repeated unless something new turned up.

---

## Verdict

1. **Keep MediaPipe Hand Landmarker Full as the starting point.** I found no 2023–2026 open model that also has commercially clean weights *and* training data and is anywhere near its size (1.98M-parameter landmark net, [MediaPipe Hands paper, Table 3](https://arxiv.org/pdf/2006.10214)). Every stronger open hand model I found was trained on non-commercial data (COCO-WholeBody, FreiHAND, RHD, InterHand2.6M), depends on MANO, or ships under a non-commercial weights licence.
2. **Worth benchmarking in the harness:** (a) **Apple Vision hand pose on the iPhone under iOS 26+**. Apple says it replaced the model in 2025 with a "smaller, modernized model" with "less latency" ([WWDC25 session 272](https://developer.apple.com/videos/play/wwdc2025/272/)). It needs no licence and may handle frame-filling hands better. (b) **RTMPose-m Hand5** (13.8M params, 2.58 GFLOPs at 256×256) as a *research comparator only*. It shows whether a bigger SimCC model fixes edge-on palms and close-up hands. Its weights cannot ship: the training data is non-commercial.
3. **Teacher for offline labelling:** besides EgoHand, add **SAM 3D Body**. It uses the same Meta SAM License, has a dedicated hand decoder, and was trained on exocentric as well as egocentric data. It is a teacher, never a runtime (632M–840M params).
4. **The better path is probably not a model switch.** The better path is (i) tracking-logic fixes for handedness flips, fist-vs-pinch and dim-light loss, and (ii) fine-tuning the MediaPipe landmark net on our own from-below footage plus synthetic renders built on Apache-licensed SOMA/MHR rigs. That footage would be labelled by a commercially usable teacher and by human checks. No public commercially licensed dataset covers palms seen from below.
5. **Apple's API is not a replacement runtime.** It is 2D only, has no tracking state, and ARKit hand tracking (`HandTrackingProvider`) is visionOS-only ([Apple docs JSON](https://developer.apple.com/tutorials/data/documentation/arkit/handtrackingprovider.json)).

---

## 1. Comparison of serious candidates

"Commercial" means the licence of the weights *and* of the data they were trained on, as far as I could trace them.

| Candidate | Year | Architecture / size | Input | Published FLOPs | Outputs | Published speed (hardware) | Viewpoint / occlusion / interaction evidence | Licence → commercial | Weights downloadable | Core ML conversion |
|---|---|---|---|---|---|---|---|---|---|---|
| **MediaPipe Hand Landmarker Full** (baseline) | 2020 paper; 2023 Tasks bundle | BlazePalm detector + landmark CNN. Landmark "Full" = **1.98M params** ([paper Table 3](https://arxiv.org/pdf/2006.10214)) | 192×192 detector, 224×224 landmarks ([Google docs](https://developers.google.com/edge/mediapipe/solutions/vision/hand_landmarker)) | not published | 21 landmarks (x, y, relative z), world landmarks, handedness, presence | Whole pipeline 17.12 ms CPU / 12.27 ms GPU on Pixel 6 ([Google docs](https://developers.google.com/edge/mediapipe/solutions/vision/hand_landmarker)). Full landmark 5.3 ms on iPhone 11, TFLite GPU, 2020 model ([paper Table 3](https://arxiv.org/pdf/2006.10214)). Project: 1.1 ms for two hands on iPhone 17 Pro, fixed input (the project's own number, not mine). | Trained on 6K in-the-wild images, 10K in-house gesture images and 100K synthetic renders. Synthetic data "leads to less jitter" ([paper §3–4](https://arxiv.org/pdf/2006.10214)). No viewpoint breakdown is published. | Apache-2.0 weights; Google's own data → **yes** (`licensing.md` §2.1) | yes | done by the project |
| **Apple Vision `DetectHumanHandPoseRequest`** (iOS 26+ model) | 2020 API; model replaced in 2025 | not published; "smaller, modernized model" ([WWDC25 272](https://developer.apple.com/videos/play/wwdc2025/272/)) | not published | not published | 21 joints, 2D, chirality, confidence | "less latency" (no number) ([WWDC25 272](https://developer.apple.com/videos/play/wwdc2025/272/)). Project: ~12 ms for two hands on a Mac (OS and model version not recorded in ADR-0001) | Project found it more robust than BlazePalm when the palm is cut off by the frame edge (ADR-0001) | OS API, no weights; Apple DPLA not reviewed → **yes for runtime**; as a teacher, **unclear** (`licensing.md` §2.10) | n/a | n/a (OS framework) |
| **RTMPose-m Hand5** (MMPose) | 2023 | CSPNeXt-m backbone + SimCC head. **13.775M params** ([S2HAND paper](https://arxiv.org/abs/2611.10416), secondary for this number) | 256×256 | **2.581 GFLOPs** ([RTMPose project page](https://github.com/open-mmlab/mmpose/tree/main/projects/rtmpose)) | 21 keypoints, 2D only | No published mobile number for the hand model. 4.61 ms on L40S GPU, batch 1 ([S2HAND](https://arxiv.org/abs/2611.10416)). Body RTMPose-m at 256×192: 26.44 ms ncnn-FP16 on Snapdragon 865 ([RTMPose project](https://github.com/open-mmlab/mmpose/tree/main/projects/rtmpose)) | Hand5 PCK@0.2 96.4, AUC 83.9; COCO-WholeBody-Hand PCK 81.5 ([same](https://github.com/open-mmlab/mmpose/tree/main/projects/rtmpose)). No from-below or interacting-hand evaluation. | Code Apache-2.0 ([LICENSE](https://raw.githubusercontent.com/open-mmlab/mmpose/main/LICENSE)). No separate weights licence. Data: COCO-WholeBody (non-commercial only), FreiHAND, RHD (research only), OneHand10K, Halpe → **no** for the published weights; **yes** for the architecture if retrained on clean data | yes (.pth, ONNX) | ESTIMATE: easy. Plain CNN + 1D SimCC classification head, already ships as ONNX. It needs its own hand detector (an RTMDet-nano hand detector exists, same data problem). |
| **RTMW / DWPose** (whole-body, 133 kp incl. 2×21 hand) | 2023–2024 | RTMPose family. DWPose-m 2.2 GFLOPs; RTMW-m 4.3 GFLOPs ([RTMPose project](https://github.com/open-mmlab/mmpose/tree/main/projects/rtmpose); [DWPose](https://github.com/IDEA-Research/DWPose)) | 256×192 (whole person) | as listed | Whole-body 2D. RTMW adds 3D ([arXiv 2407.08634](https://arxiv.org/abs/2407.08634)) | none on mobile for whole-body | Hand AP is weak: DWPose-m 0.527, DWPose-l 0.566 on COCO-WholeBody ([DWPose](https://github.com/IDEA-Research/DWPose)). Hands are tiny in a person crop. | Code Apache-2.0. Data includes COCO-WholeBody (NC), UBody, InterHand (NC) → **no** | yes | easy, but **wrong task**: a full-body crop wastes resolution when a hand fills the frame |
| **Ultralytics YOLO-pose on hand keypoints** | 2024–2026 | YOLO11/YOLO26-pose | 640 | per model size | 21 kp + box in one stage | — | — | Library AGPL-3.0 (or paid Enterprise licence). The Hand Keypoints dataset is **CC BY-NC-SA 4.0** per current docs, with MediaPipe-generated labels ([docs](https://docs.ultralytics.com/datasets/pose/hand-keypoints/)). An older search snippet said AGPL. → **no** | No official hand weights (maintainer comment, secondary) | Ultralytics exports Core ML. Licence blocks it. |
| **Qualcomm AI Hub "MediaPipe-Hand"** | 2024 | The same MediaPipe models via the MediaPipePyTorch port: 1.76M + 2.01M params ([AI Hub](https://aihub.qualcomm.com/mobile/models/mediapipe_hand)) | 256×256 (as listed) | — | same as baseline | "not supported on any Mobile chipset" at fetch time ([AI Hub](https://aihub.qualcomm.com/mobile/models/mediapipe_hand)) | — | Apache-2.0 source. A separate AI-Hub licence for compiled assets ([HF card](https://huggingface.co/qualcomm/MediaPipe-Hand-Detection)) → not needed; we convert from Google's file | yes | **not a new candidate** (same model) |
| **FAH** (Fast and Accurate Hand) | Nov 2026 ([arXiv 2611.07711](https://github.com/noahcao/FAH)) | DINOv3 ViT S/B/L/H+ + SAM 3 hand detector; fits MANO and/or MHR-Hand | 320 (S/B/L), 448 (H) crops | not stated | 21 joints 2D+3D (metres), surface points, mesh, contact | FAH-S 125 fps without fitting on RTX 4070 Ti SUPER + TensorRT ([repo](https://github.com/noahcao/FAH)) | HOT3D PA-MPJPE 4.31 mm (FAH-L) | Code Apache-2.0; weights "**research and non-commercial use**"; SAM/DINOv3 terms also apply → **no** | yes (HF) | not considered |
| **Fast-HaMeR students** | 2026 ([arXiv 2603.16444](https://arxiv.org/html/2603.16444v1)) | MobileNet-L student 42.0M params / 0.2 GFLOPs (as printed); ConvNeXt-L 240M | not stated | as listed | MANO mesh + joints | 48 fps (MobileNet-L) on RTX 4060 Ti | HO3D-v2 PA-MPJPE 8.1 mm (best student) vs 7.7 (HaMeR) | MANO head + FreiHAND/InterHand/DexYCB/HO3D training → **no** | the paper says "code and models are publicly available"; not checked | n/a |
| **SPLite Hand** | 2025 ([arXiv 2510.16396](https://arxiv.org/html/2510.16396v3)) | ResNet-18 + sparse conv; 8.79M params | 128×128 | decoder only: 9.36M FLOPs | 3D keypoints + mesh | 15 fps on Raspberry Pi 5 CPU | FreiHAND/RHD only | Trained on FreiHAND + RHD (research only) → **no** | not stated | n/a |
| **SAM 3D Body** (teacher only) | Nov 2025 ([repo](https://github.com/facebookresearch/sam-3d-body)) | ViT-H 631M or DINOv3-H+ 840M params; body + **separate hand decoder** on hand crops | 512×512 encoder ([paper](https://arxiv.org/html/2602.15989v1)) | not stated | MHR body + hand pose (not MANO) | none published | FreiHAND PA-MPJPE 5.5 mm without training on FreiHAND (WiLoR 5.5, HaMeR 6.0) ([paper Table 4](https://arxiv.org/html/2602.15989v1)) | SAM License: no non-commercial clause (`licensing.md` §2.5). Hand-decoder data includes **InterHand2.6M and DexYCB (both CC BY-NC)** and Re:InterHand ([paper](https://arxiv.org/html/2602.15989v1)) → **licence yes, data lineage unclear** (counsel) | yes, **gated** HF form ([HF](https://huggingface.co/facebook/sam-3d-body-dinov3/blob/main/README.md)) | n/a (offline) |
| **NVIDIA EgoHand v1** (teacher only, already assessed) | 2026 | 883.5M params | 256×256 | ~0.44 TFLOP/crop (project ESTIMATE) | 25-joint SOMA/MHR, metric | 9–18 ms on RTX PRO 6000 / L40, batch 32 | egocentric only | OpenMDW-1.1 + SAM/DINOv3 pass-through (`licensing.md`). See §6 for a data-lineage point. | yes | n/a |

Filtered out without a full row: HaMeR, WiLoR, Hamba, MobRecon and other MANO-head mesh regressors. MANO licence is unchanged; see §3. Also out: ViTPose and Sapiens-class whole-body backbones (too large; COCO-WholeBody data); UmeTrack/MEgATrack (CC BY-NC, monochrome multi-view; `egohand-feasibility.md` §G); S2HAND (built on Sapiens2-5B, [arXiv 2611.10416](https://arxiv.org/abs/2611.10416)); AnyHand-trained HaMeR/WiLoR (MANO + Handy textures, [arXiv 2603.25726](https://arxiv.org/html/2603.25726v3)).

### Candidate notes

**MediaPipe Full (baseline).** Google's docs list a single bundle, "HandLandmarker (full)", float16, with 192×192 and 224×224 inputs ([docs](https://developers.google.com/edge/mediapipe/solutions/vision/hand_landmarker)). No new hand *model* appears in the MediaPipe release notes up to 1.3.0 (3 Dec). The 2026 hand changes are API-level: a C-API migration in 1.2.3 and a handedness documentation fix in 1.2.2 ([releases](https://github.com/google-ai-edge/mediapipe/releases)). The 2020 paper also lists a **"Heavy" landmark variant: 4.02M params, MSE 9.817 vs 10.05 for Full, 7.5 ms vs 5.3 ms on iPhone 11** ([Table 3](https://arxiv.org/pdf/2006.10214)). The current Tasks bundle does not expose it, and I found no downloadable heavy model. That table says that, at the 2020 data scale, doubling capacity bought little; data mattered more (real+synthetic 13.4% vs real-only 16.1% normalised MSE, Table 2). This supports fine-tuning over switching.

**Apple Vision.** The current Swift `DetectHumanHandPoseRequest` exists on iOS/iPadOS 18+, macOS 15+ and visionOS 2+. Its members are only `maximumHandCount`, `revision`, `supportedRevisions` and joint names. Nothing about 3D or tracking ([docs JSON](https://developer.apple.com/tutorials/data/documentation/vision/detecthumanhandposerequest.json)). The Objective-C class lists only `VNDetectHumanHandPoseRequestRevision1` ([docs JSON](https://developer.apple.com/tutorials/data/documentation/vision/vndetecthumanhandposerequest.json)). WWDC25 says Vision "is replacing our model for hand pose detection with a smaller, modernized model … improved accuracy, less memory usage, and less latency … the joints are not in the same location as the previous model" ([WWDC25 272](https://developer.apple.com/videos/play/wwdc2025/272/)). A developer reported in Oct 2025 that no new revision constant appeared, and got no reply ([forum 803595](https://developer.apple.com/forums/thread/803595)). So the new model probably sits behind the existing revision on iOS 26+. That is my inference, not documented. Vision's "What's new" page has no June 2026 entry. Its June 2024 entry added hand detection to `DetectHumanBodyPoseRequest` ([updates](https://developer.apple.com/tutorials/data/documentation/updates/vision.json)). The 3D request exists for the body only (`DetectHumanBodyPose3DRequest`). **ARKit `HandTrackingProvider` availability is `visionOS 1.0` only** ([docs JSON](https://developer.apple.com/tutorials/data/documentation/arkit/handtrackingprovider.json)). There is no ARKit hand tracking on iOS.

**RTMPose-m Hand5.** This is the strongest small open 2D hand model I found. It is a straightforward CNN with an easy ONNX → Core ML route (ESTIMATE). It is ~7× the parameters of the MediaPipe Full landmark net and 2.58 GFLOPs per crop. Whether two crops fit in ~1 ms on the ANE is unknown (ESTIMATE: plausible but unmeasured; no iPhone number exists). It is not shippable: COCO-WholeBody's own page says "**ONLY** for research and non-commercial use" ([COCO-WholeBody](https://github.com/jin-s13/COCO-WholeBody)), and FreiHAND/RHD are research-only (`licensing.md`). Its value is as an **internal comparator** (subject to counsel question 5 in `licensing.md`), and as an **Apache-licensed architecture** we could retrain on clean data if MediaPipe's network turns out to be the capacity limit.

**SAM 3D Body (teacher).** It has a dedicated hand decoder, uses MHR rather than MANO, and is not limited to egocentric training. Training sources include MPII, COCO, 3DPW, AI Challenger, SA-1B, Ego-Exo4D, Harmony4D, EgoHumans, InterHand2.6M, DexYCB and Goliath ([paper](https://arxiv.org/html/2602.15989v1)). That makes it at least as plausible as EgoHand from a desk-level, palm-towards-camera view (ESTIMATE). The paper reports only FreiHAND for hands, and no runtime.

**FAH (Nov 2026).** It is new and fast on desktop GPUs, and outputs MHR-Hand as well as MANO. But the weights are research/non-commercial ([repo](https://github.com/noahcao/FAH)), so it is useful at most as an internal comparator.

---

## 2. Licence table

| Asset | Part | Exact licence | Licence text | Commercial use |
|---|---|---|---|---|
| MediaPipe Hand Landmarker | code | Apache License 2.0 | [LICENSE](https://raw.githubusercontent.com/google-ai-edge/mediapipe/master/LICENSE) | yes |
| | weights | Apache License 2.0 (model card) | [HF card](https://huggingface.co/litert-community/MediaPipe-HandLandmarker-Full) | yes |
| | data | Google in-house + synthetic ([paper §3](https://arxiv.org/pdf/2006.10214)) | not published | yes (not redistributed) |
| Apple Vision hand pose | API | Apple Developer Program License Agreement | [agreements](https://developer.apple.com/support/terms/) (not read) | yes for runtime; unclear as a training-label source |
| RTMPose / RTMW / DWPose | code | Apache License 2.0 | [MMPose LICENSE](https://raw.githubusercontent.com/open-mmlab/mmpose/main/LICENSE) | yes |
| | weights | none stated separately | [RTMPose project](https://github.com/open-mmlab/mmpose/tree/main/projects/rtmpose) | unclear → treat as no |
| | data | COCO-WholeBody: CC BY-NC 4.0, "ONLY for research and non-commercial use"; FreiHAND/RHD research-only; InterHand2.6M CC BY-NC 4.0 | [COCO-WholeBody](https://github.com/jin-s13/COCO-WholeBody) | no |
| Ultralytics YOLO | code | AGPL-3.0 or Enterprise | [LICENSE](https://raw.githubusercontent.com/ultralytics/ultralytics/main/LICENSE) | no without Enterprise |
| Ultralytics Hand Keypoints | data | CC BY-NC-SA 4.0 (docs) | [docs](https://docs.ultralytics.com/datasets/pose/hand-keypoints/) | no |
| FAH | code / weights | Apache-2.0 / "research and non-commercial use" WEIGHTS_LICENSE | [repo](https://github.com/noahcao/FAH) | code yes / weights no |
| SAM 3D Body | code + weights | SAM License | [LICENSE](https://raw.githubusercontent.com/facebookresearch/sam-3d-body/main/LICENSE) | yes (pass-through terms, `licensing.md` §2.5) |
| | data | SAM 3D Body dataset annotations: SAM License ([HF](https://huggingface.co/datasets/facebook/sam-3d-body-dataset)). Training also used InterHand2.6M / DexYCB (CC BY-NC) | [paper](https://arxiv.org/html/2602.15989v1) | unclear (counsel) |
| MANO | model | "Software Copyright License for non-commercial scientific research purposes" | [license](https://mano.is.tue.mpg.de/license.html) | no; unchanged as of today, still forbids training for commercial use; commercial licence via ps-license@tue.mpg.de |
| Fast-HaMeR, SPLite, HaMeR, WiLoR, Hamba | weights | MANO head and/or FreiHAND/RHD/InterHand data | see rows above, `licensing.md` | no |
| HaGRIDv2 | data | "Public license with attribution and conditions reserved", a reworked CC BY-SA 4.0. It says "This license is not a Creative Commons license"; no non-commercial clause; share-alike on Adapted Material | [PDF](https://github.com/hukenovs/hagrid/blob/master/license/en_us.pdf) | yes, with share-alike and attribution. Whether trained weights are "Adapted Material" → counsel |
| Microsoft SynthHand (SynthMoCap) | data | "released for non-commercial use" | [DATASETS.md](https://raw.githubusercontent.com/microsoft/SynthMoCap/main/DATASETS.md) | no |
| AnyHand | data | not stated (MANO + Handy textures in the pipeline) | [paper](https://arxiv.org/html/2603.25726v3) | no / unclear |
| SOMA-X, MHR (rigs for our own synthetic data) | assets | Apache-2.0 (with caveats in `licensing.md` §2.5) | [SOMA-X](https://github.com/NVlabs/SOMA-X), [MHR](https://github.com/facebookresearch/MHR) | yes |

### Datasets for the failure classes (item 4)

- **No commercially licensed public dataset shows palms from below at 10–40 cm.** I found none.
- **HaGRIDv2** is the only large one with a commercially usable licence: 1,086,158 FullHD images and 1,308,352 hands with landmarks ([repo](https://github.com/hukenovs/hagrid)). Its landmarks were "auto-annotated with MediaPipe", so it would teach our baseline its own errors. The subjects stood 0.5–4 m from the camera, which covers neither the close-range nor the from-below class.
- **Interacting hands** (InterHand2.6M, Re:InterHand, RenderIH, ARCTIC): all non-commercial, or MANO-derived, or unlicensed ([RenderIH](https://github.com/adwardlee/RenderIH) needs InterHand2.6M and MANO fits).
- **Practical consequence:** the data for fine-tuning has to come from (i) our own captures and (ii) our own synthetic renders. Option (ii) would use SOMA/MHR hand rigs (Apache) and commercially licensed textures, with cameras placed below the hands. That avoids MANO entirely.

---

## 3. Mesh / foundation models (item 2), in short

- **MANO** is still "for non-commercial scientific research purposes" only. It prohibits use "to train methods/algorithms/neural networks/etc. for commercial" purposes ([license](https://mano.is.tue.mpg.de/license.html), re-read 2026-12-04). This rules out HaMeR, WiLoR, Hamba, Fast-HaMeR, MobRecon and SPLite-style mesh models as runtime or as a commercial training source.
- **Not MANO-based:** EgoHand (SOMA/MHR) and SAM 3D Body (MHR). FAH can also fit MHR-Hand, but its weights are non-commercial.
- **None of these is phone-sized.** The smallest MANO-free one, SAM 3D Body ViT-H, has 631M params. Fast-HaMeR's smallest student is still 42M params (MANO, so excluded anyway).
- **Role:** offline teacher for labelling our own footage, after checking on a few clips that it is right from below (same gate as ADR-0001 D3).

---

## 4. What addresses the measured failure classes

Nothing I found is a small model built for these. What exists:

| Failure class | What the literature / docs offer | Assessment |
|---|---|---|
| (1) edge-on palm collapses | **Projected winding order:** the sign of the 2D cross product of the two palm edges (wrist→outer knuckles) is zero exactly when the palm is edge-on. Reported 95% flip detection with no false positives in 240 near-miss sequences ([arXiv 2609.13269](https://arxiv.org/abs/2609.13269)). It needs no new model, only landmarks MediaPipe already gives. DeltaDorsal reports an 18% joint-angle error reduction under heavy self-occlusion from back-of-hand cues, but it is egocentric ([arXiv 2601.15516](https://arxiv.org/html/2601.15516)). | Use winding order as a **gate**: freeze the pointer or hold the last good skeleton while the palm is edge-on. That is a fix in tracking logic, not a new model. |
| (2) hand fills the frame | Project: Vision was more robust with cut-off palms (ADR-0001). No model-specific evidence found. | Benchmark Vision on iPhone (§5). This is also an ROI/detector-cadence problem. |
| (3) two-hand occlusion | Lightweight interacting-hands work exists: Handformer2T, WACV 2024 ([paper](https://openaccess.thecvf.com/content/WACV2024/papers/Zhang_Handformer2T_A_Lightweight_Regression-Based_Model_for_Interacting_Hands_Pose_Estimation_WACV_2024_paper.pdf)). It is trained on InterHand2.6M (NC). | Not shippable. Occlusion handling has to come from tracking (hold identity, predict through occlusion). |
| (4) left/right flips | MediaPipe docs now say labels are the **subject's** hands, and a mirrored image inverts them ([docs](https://developers.google.com/edge/mediapipe/solutions/vision/hand_landmarker); release 1.2.2 note, [releases](https://github.com/google-ai-edge/mediapipe/releases)). EgoHand's bootstrap uses x-order and assumes an egocentric layout (`egohand-feasibility.md`). | ADR-0001's per-track handedness estimate is the right fix. No model offers temporally stable handedness. |
| (5) fist reads as pinch | A 2026 paper shows a "SOTA" egocentric model predicting "a near fist" for an index pinch ([DeltaDorsal](https://arxiv.org/html/2601.15516)). A patent describes velocity-gated false-positive filtering and orientation-dependent sensitivity for pinch ([US 12,229,344](https://patents.google.com/patent/US12229344)). | Likely the cheapest win: a small pinch/fist classifier on the landmark sequence (or a pinch head on the landmark net, as in MEgATrack-style trackers, `egohand-feasibility.md` §G). Train it on our own labelled footage. Mind the patent when designing it (counsel). |
| (6) second hand lost in dim light | MediaPipe's palm detector was trained on in-the-wild data only ([paper §3](https://arxiv.org/pdf/2006.10214)). | Exposure/LED first (E-0013), then fine-tune the **detector** on our dim footage. This is a detector problem more than a landmark problem (ESTIMATE). |

---

## 5. What it would take to try the top candidates

**A. Apple Vision on the iPhone (iOS 26+).**
- Weights: none; it ships with the OS.
- Steps: add a Vision adapter to the on-device harness, using `DetectHumanHandPoseRequest` with `maximumHandCount = 2` on the same `CVPixelBuffer`s. Log `supportedRevisions` and the OS build, so it is recorded which model ran.
- Expected problems: no tracking state; Vision decides compute-unit placement itself; joint positions differ from the old model (WWDC25), so any comparison against the earlier Mac numbers is invalid unless the OS version matches.
- Measure: paced latency at camera cadence; the six failure classes on Gate-0 clips; fingertip agreement with MediaPipe; dropouts in the dim segment.

**B. RTMPose-m Hand5 (internal comparator only; needs counsel's OK on question 5 in `licensing.md`).**
- Weights: `rtmpose-m_simcc-hand5_pt-aic-coco_210e-256x256-74fb594_20230320.pth` and an ONNX zip, linked from the [RTMPose project page](https://github.com/open-mmlab/mmpose/tree/main/projects/rtmpose).
- Conversion: PyTorch → `coremltools`. Expected issues (ESTIMATE): the SimCC decode (argmax over 1D bins) should stay outside the model or be written as plain ops; CSPNeXt's SiLU/BatchNorm convert cleanly; FP16 precision on the SimCC logits needs a parity check.
- Feed it MediaPipe's ROI crops (rotated, 256×256), so only the landmark net differs.
- Measure: ANE paced latency for two crops; parity vs PyTorch; the same failure-class contact sheets. The question it answers: **does a 7× larger landmark net fix edge-on and close-up?** If yes → capacity matters → retrain this architecture on clean data. If no → data/viewpoint is the issue → fine-tune MediaPipe.

**C. SAM 3D Body as a teacher (offline, on a GPU or the Mac).**
- Weights: gated HF repo [`facebook/sam-3d-body-dinov3`](https://huggingface.co/facebook/sam-3d-body-dinov3/blob/main/README.md). It needs a form (name, date of birth, affiliation) and the project owner's approval.
- Expected problems (ESTIMATE): the CUDA assumptions are similar to EgoHand's. It needs a counsel answer on the InterHand2.6M/DexYCB lineage before its labels train a shipped model.
- Measure: on 20–50 hand-labelled from-below frames (`scripts/label_tool.py`), its fingertip error vs EgoHand vs MediaPipe. Pick the teacher on that evidence.

**D. Fine-tuning the baseline (if the D4 gate opens).** The MediaPipe landmark net is already in PyTorch via the project's converter (ADR-0001 D1, E-0005). Steps:
1. Label our own clips with the teacher, with human correction.
2. Add SOMA/MHR synthetic renders from below.
3. Fine-tune the detector (dim light, close range) and the landmark net (edge-on, close-up) separately.
4. Re-convert to Core ML.
5. Check that the old classes have not regressed.

---

## 6. Where current sources contradict or sharpen the project's documents

1. **`synthesis.md` C7** quotes the MediaPipe docs as saying the labels "assume a mirrored image". The current docs say the opposite: "Left and right labels refer to the subject's hands, not the viewer's", and "Passing a horizontally mirrored image will invert these outputs" ([docs](https://developers.google.com/edge/mediapipe/solutions/vision/hand_landmarker)). Release 1.2.2 made this clarification ([releases](https://github.com/google-ai-edge/mediapipe/releases)). This agrees with the project's own E-0001 measurement, and the docs no longer conflict with it.
2. **`licensing.md` §5(b) and ADR-0001 D3** describe EgoHand's training data as "purchased or synthetic". That is true for EgoHand's own fine-tuning. But its backbone is initialised from SAM 3D Body (`licensing.md` §2.5), and SAM 3D Body's training mix includes **InterHand2.6M and DexYCB (both CC BY-NC 4.0)** plus Re:InterHand ([SAM 3D Body paper](https://arxiv.org/html/2602.15989v1)). The data lineage is therefore not fully commercial. Add this to counsel question 3/4.
3. **`licensing.md` §2.8** says no released Fast-HaMeR student checkpoints were found. The March 2026 paper states "The code and models are publicly available" ([arXiv 2603.16444](https://arxiv.org/html/2603.16444v1)). I did not check the repo for files. This changes nothing in practice (MANO + NC data).
4. **ADR-0001 D1** ("Apple Vision hand pose: reference only", 12 ms on a Mac): Apple replaced the hand-pose model in 2025 ([WWDC25 272](https://developer.apple.com/videos/play/wwdc2025/272/)). If the Mac measurement ran on macOS < 26, it measured the old model. Either way it is not an iPhone number. Re-measure before treating Vision as settled.
5. **ADR-0001 D3** names EgoHand as *the* teacher candidate. SAM 3D Body has the same licence family, a dedicated hand decoder, and exocentric training data. It should be validated alongside EgoHand on from-below clips, not after it.
6. **`synthesis.md` §1** says MANO licensing blocks HaMeR/WiLoR-class models. That still holds: the MANO licence page is unchanged ([license](https://mano.is.tue.mpg.de/license.html)).

---

## 7. What I could not verify

- **Apple Vision:** whether iOS 26/27 actually runs the new WWDC25 hand model behind `revision1`. No new revision is documented, and the only forum question has no answer ([forum](https://developer.apple.com/forums/thread/803595)). There is no published latency, size or accuracy for either Apple model. There is no June 2026 Vision update entry, so I could not confirm whether anything changed in iOS 27.
- **Apple Developer Program License Agreement:** not read, so whether Vision outputs may be used as training labels is unknown.
- **MediaPipe:** the param count of the *current* (2023 Tasks) Full landmark model. 1.98M comes from the 2020 paper, which may describe an older version. Qualcomm lists 2.01M for its PyTorch port ([AI Hub](https://aihub.qualcomm.com/mobile/models/mediapipe_hand)), from a third-party port and at 256×256 input. No FLOPs are published anywhere I looked.
- **RTMPose-m Hand5:** the 13.775M param figure comes only from the S2HAND paper (secondary). No mobile latency exists for the hand model; the Snapdragon 865 numbers are for body models. Hand5's dataset terms beyond COCO-WholeBody/FreiHAND/RHD (OneHand10K, Halpe) were not checked.
- **RTMW:** the "Cocktail14" composition comes from the MMPose project page. The paper snippet only says "14 datasets … 1 for hand".
- **Ultralytics Hand Keypoints licence:** the docs say CC BY-NC-SA 4.0. A search summary said AGPL-3.0. I did not open the YAML. Either way it is not commercial.
- **Ultralytics official hand weights:** only a maintainer comment (secondary) says none exist.
- **HaGRIDv2:** I read the licence PDF (pages 1–5). The paper calls it "modified CC-BY 4.0", while the repo and PDF say a reworked BY-SA. Personality/likeness rights of the photographed subjects are explicitly not granted (§2b.1); the consequence is for counsel.
- **SAM 3D Body:** hand-decoder crop size, runtime, and the licence of its hand-specific "synthetic dataset" were not found. The HF licence file is gated (GitHub copy per `licensing.md`).
- **Fast-HaMeR:** whether weights are actually on GitHub. The input resolution was not in the text I read. "42.0M params / 0.2 GFLOPs" for the MobileNet-L student is reproduced as printed and looks internally odd.
- **Hamba:** licence and weights not found. Irrelevant anyway (MANO).
- **Ego2HandsPose:** listed as CC BY 4.0 by a search summary only. No repo or licence file found, and it uses MANO fits.
- **Commercial hand-tracking SDKs** (proprietary iOS SDKs, XR vendor stacks): not surveyed.
- **iPhone feasibility of any alternative:** every "would fit in ~1 ms" judgement is ESTIMATE. No published iPhone Neural Engine number exists for any hand model other than MediaPipe's 2020 iPhone 11 GPU figures.
- **Pages that failed:** the HaGRID licence PDF via the text fetcher (read as an image instead); the arXiv abstract for MediaPipe Hands (read via the PDF); the first fetch of the Apple forum (HTTP 429, succeeded on retry); the Apple doc HTML pages (read via the JSON endpoints instead); the `revision.json` endpoint for the Swift Revision enum (404).
