# Air Control — Hand model that keeps the index finger when the thumb hides it

The best route is to keep a MediaPipe-sized student network (about 2M parameters) on the Neural Engine and retrain it on your own under-desk 240 fps footage. Label that footage offline with a big teacher plus a second camera view (the MacBook's own camera), and add three outputs the current model lacks: per-joint visibility, a direct "contact" (pinch) head, and a small recurrent state. Swapping in a bigger off-the-shelf model will not get you there: none of the accurate ones (HaMeR, WiLoR, Hamba) comes close to 240 Hz on a phone, and all of them are tied to non-commercial licences.

## TL;DR
- **No off-the-shelf model solves this at 240 Hz.** The heavy SOTA models (HaMeR around 671M parameters, Hamba with a 630M-parameter backbone, WiLoR built on ViT) run at about 27–30 FPS even on a desktop GPU or an M4 Neural Engine. On occluded joints they are still only about half as accurate as on visible ones (HaMeR PCK@0.05 is 33.2 occluded vs 62.9 visible on HInt-NewDays). They are good teachers, not runtime models.
- **What works in the literature is teacher labels on your own domain, then a student.** AssemblyHands: adding 405K auto-labelled images cut single-view error from 28.35 to 21.92 mm. MediaPipe: adding 100K synthetic images cut landmark error from 16.1% to 13.4% of palm size.\[1\] Fast-HaMeR: distilled students land 0.4 mm behind a 671M-parameter teacher.\[2\] For your two failures the gains will come from **labels that encode where the hidden fingertip really is** (multi-view and temporal), not from a bigger backbone.
- **Licensing is the main business risk.** MANO, FreiHAND, HO-3D, DexYCB, InterHand2.6M, AssemblyHands and HOT3D hand labels are all non-commercial, and WiLoR weights are CC-BY-NC-ND. Paths that are safe for a product: your own captures labelled by Apache-licensed models (MediaPipe) plus multi-view triangulation; Meta's MHR body model (permissive commercial licence) and SAM 3D Body (SAM License, commercial use allowed); a Meshcapade commercial MANO licence; or Ego-Exo4D, whose licence agreement covers commercial use with restrictions that you should verify.

## Key Findings

**What is documented**
- MediaPipe Hands sets the speed bar. Its 2020 paper reports these landmark models (iPhone 11 latency):\[3\]

| Model | Parameters | Error (MSE) | iPhone 11 |
|---|---|---|---|
| Light | 1M | 11.83 | 1.1 ms |
| Full | 1.98M | 10.05 | 5.3 ms |
| Heavy | 4.02M | 9.817 | 7.5 ms |

  The current Hand Landmarker (full) takes 192×192 or 224×224 input in float16 and ships as a 7.8 MB bundle. Its model card puts mean error at about 10% of palm size and says error grows toward the fingertips and on occluded joints.\[4\]\[5\]
- At 240 Hz you have **4.17 ms per frame for both hands**. On iPhone 12's Neural Engine at 224 px, Apple's MobileOne-S0 runs in 0.79 ms and S1 (4.8M parameters) in 0.89 ms.\[6\]\[7\] Backbones up to about 2× MediaPipe Full therefore fit on a recent iPhone Pro. That last point is my inference; you need to measure it.
- Temporal models measurably help under occlusion. Deformer (Fu et al., ICCV 2023) "significantly outperforms state-of-the-art methods by 10%, and is more robust to occlusions (over 14%)"; the authors also note that fingertip vertices have "disproportionately higher errors than those around the palm". A secondary review reports DexYCB error of 5.22 mm at 25–50% occlusion and 6.34 mm at 75–100%. UmeTrack (Meta, SIGGRAPH Asia 2022) trains jitter and **pinch** losses end to end; in the paper, adding the pinch loss raised pinch precision from 92.2% to 97.3%, ahead of the multi-stage baseline's 96.5% precision / 95.0% recall. In Meta's HOT3D tests, UmeTrack's error falls from 13.4 to 9.5 mm (UmeTrack data) and from 15.4 to 10.9 mm (HOT3D data) going from one view to two.\[8\]
- A whole HaMeR (ViT-H + MANO) already runs as one Core ML program on the Neural Engine. In the community repo "fasterhamer", that is about 30 FPS end to end for two hands on a fanless M4 MacBook Air, with 6-bit palettised weights. Outputs stay within 1 mm of the PyTorch reference.\[9\] **Offline labelling on your own Mac is therefore practical.**

**What I infer**
- **The thumb-over-index failure cannot be fixed by "seeing better".** The fingertip is physically not visible. The model has to (a) know it is occluded, (b) carry a prior from earlier frames, and (c) be trained on labels where the hidden tip is placed correctly. Single-image training on front-view datasets teaches it to "draw a plausible straight finger", which is exactly what you observe.
- **The 1 cm gap vs. contact ambiguity is a labelling problem, not a landmark problem.** Distance in landmark space saturates at about 0.17 hand sizes in both cases. A dedicated contact classifier trained on contact/no-contact labels (UmeTrack's pinch loss is the precedent) is the right tool.\[10\]

## Details

### 1. State of the art (2022–2026) for your constraints

| Model | Type / size | Occlusion evidence | Speed | Licence | Core ML / ANE |
|---|---|---|---|---|---|
| **MediaPipe Hand Landmarker** (Google; origin is the 2020 MediaPipe Hands paper) | 2D+relative-depth regressor, ~2M params, 224 px | ~10% palm-size error; worse at fingertips and occlusion (model card) | 5.3 ms iPhone 11 (Full); 17.12 ms CPU / 12.27 ms GPU on Pixel 6 for the full pipeline\[3\]\[4\] | Apache-2.0 code; trained partly on a commercial rigged hand model\[3\] | Yes (you already run it) |
| **RTMPose-m hand** (OpenMMLab, 2023) | SimCC (1-D classification) head, 256×256, 2.581 GFLOPs\[11\]\[12\] | 81.5 PCK@0.2 on COCO-WholeBody-Hand, 96.4 on Hand5\[12\] | No published Neural Engine timing; RTMPose-s body runs 70+ FPS on a Snapdragon 865\[13\] | Apache-2.0 weights, but trained on Hand5 (includes FreiHAND, research-only)\[14\]\[15\] | ONNX provided; convertible (inference) |
| **HaMeR** (CVPR 2024) | ViT-H + transformer head → MANO;\[2\] 671M params\[2\] | HInt PCK@0.05 occluded 33.2/42.6/33.1 vs visible 62.9/66.5/59.1 (NewDays/VISOR/Ego4D)\[16\] | 27 FPS on RTX 4060 Ti (Fast-HaMeR); ~30 FPS for 2 hands on the M4 Neural Engine (fasterhamer)\[2\]\[9\] | Depends on MANO (non-commercial); trained on many non-commercial datasets | Yes (fasterhamer), but far too slow for 240 Hz |
| **WiLoR** (CVPR 2025) | DarkNet detector + ViT refiner → MANO; 2M-image in-the-wild training set\[17\]\[18\] | SOTA on FreiHAND/HO3D; detector more robust to partial occlusion than BlazePalm (third-party claim)\[17\] | Detector only: 138 FPS (Proposed-M) / 175 FPS (Proposed-S) on RTX 4090 per the WiLoR paper ("over than 130 FPS"); full-pipeline speed not given | **Models CC-BY-NC-ND**; MANO; Ultralytics\[19\] | MLX port exists (ViT-H)\[20\] |
| **Hamba** (NeurIPS 2024) | Graph-guided bi-scanning Mamba decoder; 630M-param backbone\[21\] | FreiHAND PA-MPVPE 5.3 mm, F@15 0.992 (with test-time augmentation)\[22\]\[23\] | Not mobile | Not verified; MANO-dependent | Mamba scan ops are a poor ANE fit (inference) |
| **Fast-HaMeR** (2026) | HaMeR distilled into ConvNeXt/MobileViT/ResNet/MobileNet\[2\] | HO-3D PA-MPJPE: teacher 7.7 mm, ConvNeXt-L student 8.1 mm; MobileViT-S 9.5 → 9.0 mm with output distillation\[2\] | 1.48× teacher FPS at 35% size\[2\]\[24\] | Code public; MANO | Plausible, but still too big for 240 Hz |
| **Apple Vision hand pose** (`VNDetectHumanHandPoseRequest`, WWDC20) | 21 landmarks, default max 2 hands\[25\] | Apple warns that partially occluded hands near the frame edges are not guaranteed to work; no published accuracy\[26\] | No published latency | Closed, OS-bundled | Not fine-tunable; useful only as a free extra opinion |
| **UmeTrack** (Meta) | Multi-view, temporal, end-to-end, with pinch loss\[10\] | MPJPE 9.4 mm separate hands / 10.5 mm hand-hand vs 9.9 / 10.8 mm for Meta's 2020 multi-stage tracker (UmeTrack paper, Table 3) | ~10 ms for 4 images (96×96 monochrome) on a PC with a GTX 2080 Super (paper) | Paper only; I found no released weights | N/A; the design is the useful part |
| **SAM 3D Body + MHR** (Meta, Nov 2025) | Full body with a hand decoder; DINOv3-H+ (840M) or ViT-H\[27\] | Meta itself says it is still weak on hand poses\[28\] | Server-class | **SAM License allows commercial use; MHR permissive commercial licence**\[29\]\[30\] | Teacher candidate only |

Interacting-hands models from the InterHand family (InterNet, DIGIT, RenderIH's TransHand) solve hand-hand occlusion, not thumb-over-index self-occlusion. They inherit InterHand2.6M's CC-BY-NC licence.\[31\] For you they are low priority.

### 2. Data for your viewpoint, and licences

| Dataset | Views relevant to "from below" | Occlusion content | Licence | Commercial? |
|---|---|---|---|---|
| FreiHAND | Multi-camera studio, single hands, some objects | Moderate | Research only\[32\]\[33\] | **No** |
| InterHand2.6M | Multi-camera studio dome, 2.6M frames; likely includes low angles (not verified) | Heavy hand-hand | CC-BY-NC 4.0 (Re:InterHand's paper lists CC BY-NC-ND; conflicting statements)\[34\]\[35\]\[36\] | **No** |
| HO-3D v2/v3 | Multi-camera, hand-object | Heavy object occlusion | Academic only, no commercial use "in any way or form"\[37\] | **No** |
| DexYCB | Multi-camera tabletop grasps | Heavy object occlusion | CC BY-NC 4.0 | **No** |
| AssemblyHands | 8 exocentric + 4 egocentric monochrome cameras; 3.0M images (490K egocentric)\[1\]\[38\] | Heavy, hand-object | CC BY-NC 4.0 | **No** |
| HOT3D (Meta) | Egocentric Aria + Quest 3; 3.7M+ images; 19 subjects\[39\] | Hand-object | Sequences CC BY-SA, **hand annotations CC BY-NC-SA**\[40\] | **No** (for hand labels) |
| Ego-Exo4D | Ego + exocentric cameras | Activities | Licence agreement that covers research *and commercial* use, with redistribution limits\[41\] | **Possibly**; read the purpose clause |
| RenderIH (synthetic) | Free camera; 1M images, 100K poses\[42\] | Two-hand interaction | MANO-based | **No** without a MANO licence |

None of these datasets is dominated by a camera at desk level looking straight up at palms 20–45 cm away. The closest are dome or multi-camera studio captures. **Your own capture is unavoidable.**

**Synthetic data: documented transfer results**
- MediaPipe Hands: real+synthetic gives 13.4% error, vs 16.1% real-only and 25.7% synthetic-only.\[3\]
- RenderIH: pretraining on synthetic data drops error from 6.76 to 5.79 mm, and with all synthetic data plus 10% of the real data it matches training on all real data.\[42\]\[43\]
- The CVPR 2025 synthetic-to-real gap study found that benchmark-matched synthetic sets (SynFrei) transfer better than RenderIH: 1.41 vs 1.76 cm cross-dataset PA-MPJPE. Gains plateau around 8× the real set's size (8×32,560 images). Texture diversity via NIMBLE matters.\[44\]
- Synthetic transfers best when camera geometry and pose distribution match the target. For you, that means rendering **from below, with pinches and near-pinches**, including 0–15 mm thumb-index gaps labelled exactly. Synthetic is the only cheap source of exact "1 cm apart vs touching" ground truth.
- **Commercial-safe rig:** MANO/NIMBLE-based pipelines inherit non-commercial terms. The SMPL licence explicitly bans using the model "to train methods/algorithms/neural networks/etc. for commercial use". Alternatives:\[45\]
  - Meta's MHR, which includes hands, under a permissive commercial licence;\[30\]
  - your own Blender hand rig (MediaPipe used a commercial rigged hand model);\[3\]
  - a Meshcapade commercial licence.\[46\] heise online reported on 19 Feb 2026 that Epic Games bought Meshcapade (deal announced 18 Feb 2026, price undisclosed); no change to SMPL licence terms has been published, so verify current terms.

### 3. Self-labelling (big teacher → small student)

Documented results:
- **AssemblyHands:** a multi-view teacher, refined iteratively, labelled a set 21× larger than the manual one. Label error fell from 27.55 mm (the old egocentric tracker) to 4.20 mm. A single-view ResNet-50 student trained on manual plus auto labels reached 21.92 mm, vs 28.35 mm with manual labels only.\[1\]
- **Fast-HaMeR:** output-level distillation helps small students modestly (MobileViT-S 9.5 → 9.0 mm). It sometimes *hurts* MobileNet (9.2 → up to 10.4 mm with feature distillation).\[2\] Expect small gains from distillation alone.\[2\]
- **Liu et al., CVPR 2021 (hand-object):** a teacher pseudo-labelled 84,063 video frames, filtered with spatial and temporal consistency checks (IoU ≥ 0.6, bone and joint-angle limits, temporal smoothness), and the student was retrained. The authors report "a large gain" on HO-3D and better transfer to FPHA and FreiHAND.\[47\] I did not verify the exact before/after numbers.
- **Spurr et al. (label propagation):** about −2.5 mm MPJPE on Mini-HO-3D (from search snippets; not checked against the full table).\[48\]

The takeaway: **multi-view triangulation is the strongest teacher**. A single heavy model is weaker, because it fails on exactly the frames you care about. Occluded joints in HaMeR are about half as accurate as visible ones.

Applied to your rig (inference):
- Record with the iPhone at 240 fps from below **and** the MacBook camera from above and in front at the same time. Sync with a clap or flash, and calibrate once with a checkerboard.
- When the thumb hides the index tip from below, the Mac camera usually sees it, and vice versa for palm-up pinches.
- Triangulate 2D keypoints from both views using MediaPipe/Apple Vision (commercially usable) plus HaMeR/WiLoR (research only). Then fill short gaps with a bidirectional (offline) smoother. Offline you can look into the future, so a fingertip hidden for 800 ms gets a label from both ends of the gap.
- Contact labels: have users pinch hard vs hover at a 1 cm gap on cue during capture. For stronger ground truth, add a thin conductive-tape contact circuit on the fingertips during *capture sessions only*. That violates "no extra hardware" only at training time, not in the product.

### 4. Temporal models at 240 fps

- **Deformer** fuses neighbouring frames, but is a server-class transformer. **TempCLR** shows that time-contrastive pretraining on unlabelled video yields smoother and more occlusion-robust reconstructions.\[49\]\[50\]\[51\] **UmeTrack** shows that temporal fusion plus a pinch loss can be trained end to end.\[10\]
- At 240 fps, consecutive frames are nearly redundant, and your occlusions last 25–800 ms (6–192 frames). A window of a few frames buys nothing. You need **long, cheap state**: a GRU of 64–128 units on top of per-frame features or keypoints, running at 240 Hz, costs microseconds (inference).
- Train it with synthetic occlusion dropout: randomly mask the index tip for 6–200 frames so the network learns to hold a plausible estimate and lower its visibility score.
- Keep your Kalman filter, but make it **visibility-aware**. When the student says "index tip occluded", stop trusting the measured tip and propagate the tip in the hand's local frame. This alone should kill most of the "finger drawn straight over the middle finger" glitches (inference).

### 5. Neural Engine specifics

- Apple's own guidance (from "Deploying Transformers on the Apple Neural Engine"): use a **4D channels-first (B, C, 1, S)** layout. Replace linear layers with 1×1 convs, avoid reshapes and transposes, and express attention as an einsum that maps to batched matmul. ReLU was the best latency/accuracy activation in the MobileOne study.\[7\]\[52\]\[53\]
- Prefer plain conv backbones with reparameterisation (MobileOne, RepVGG-style) and simple heads. 1-D SimCC or direct regression heads beat heavy heatmap decoders on the Neural Engine (inference).
- No source publishes Mamba or graph-scan ops staying on the Neural Engine. Treat them as CPU/GPU fallbacks.
- Published Neural Engine timings at 224 px:

| Model | Hardware | Latency |
|---|---|---|
| MobileOne-S0 | iPhone 12 | 0.79 ms\[7\] |
| MobileOne-S1 | iPhone 12 | 0.89 ms\[7\] |
| MobileOne-S4 | iPhone 12 | 1.86 ms\[7\] |
| EfficientFormer-L1 | iPhone 13 mini | 1.18 ms\[54\] |
| EfficientFormerV2-S2 | iPhone 13 mini | 1.42 ms\[54\] |

  Recent Pro chips should be faster (not measured here).
- **Two hands:** run batch = 2 in one Core ML call, or tile the two crops into one 2×W image. Measure both in Xcode's Core ML performance report, because Neural Engine scheduling of batches is undocumented.
- **Quantisation:** fp16 is the safe default. 8-bit weight palettisation usually costs little (fasterhamer ran 6-bit on ViT-H within 1 mm). A third-party Neural Engine port noted that int8 per-channel can "wreck" some networks.\[55\] Validate fingertip error specifically, not mean error.

## Three candidate plans

| | **A. Cheapest** | **B. Balanced (recommended)** | **C. Most ambitious** |
|---|---|---|---|
| Model | Keep MediaPipe landmark net; fine-tune it and add visibility + contact heads | MobileOne-S1/S2-class student (≤5M params, 224 px), SimCC or regression head + visibility + contact head + GRU state | Own teacher (ViT-B/L, MHR-based hand head) + temporal student with UmeTrack-style pinch loss |
| Data | 30–60 min of your 240 fps footage (~100K hand crops after subsampling), labelled by HaMeR on the Mac + temporal gap-filling | 5–10 h of synced iPhone (below) + Mac (above) capture from 20–40 people; multi-view triangulated labels; cued pinch/hover contact labels; ~1–3M crops | B + 1–2M rendered from-below images with exact 0–15 mm gap labels (MHR or own rig), domain randomisation |
| Training cost (estimate) | 10–30 GPU-hours; labelling ~free on an M-series Mac at ~30 FPS | 100–300 GPU-hours + ~1 week of capture | 1,000–3,000 GPU-hours + rendering + 2–3 months of engineering |
| Expected gain, thumb-over-index (estimate) | Moderate: visibility flag + Kalman hold removes most visible glitches; the landmark itself still guesses | Large: occluded-tip labels from the second view + long temporal state; expect the "straight finger" artefact to become rare and short | Largest, plus a true 3D hand with depth that does not depend on palm size |
| Expected gain, palm-up pinches (estimate) | Small to moderate (the teacher is also weak on dorsal views) | Large: the Mac camera sees the palm side during capture | Large |
| Expected gain, 1 cm vs contact (estimate) | Moderate with a contact head | Large (dedicated labels) | Largest (synthetic exact gaps) |
| Commercial status | **Research-only** if HaMeR labels ship in the product | Commercial-safe if you label with MediaPipe/Apple Vision + triangulation and use HaMeR/WiLoR only for evaluation | Safe with MHR/own rig; avoid MANO-based datasets |

## Ranked shortlist

1. **Visibility-aware tracking with no new model.** Detect the "index collinear with middle" signature and the jump in index-tip position. Treat it as an occlusion: hold the pinch state and propagate the tip in the hand frame. *Effect:* most 25–800 ms glitches stop reaching the UI. *Effort:* days. *Main risk:* false holds when the index really straightens.
2. **Synced iPhone + MacBook capture rig and offline labeller.** Triangulate both views, fill gaps with bidirectional smoothing, record cued pinch-vs-hover sessions. *Effect:* creates the only data that matches your viewpoint, and it is commercially clean. *Effort:* 1–2 weeks. *Main risk:* calibration and sync drift; the Mac camera's view of the hands is limited by lid angle.
3. **Plan B student** (MobileOne-class + visibility + contact head + GRU), trained on item 2 and distilled from HaMeR/WiLoR only during research. *Effect:* a large drop in both target failures, still under 4.17 ms for two hands (inference; benchmark early). *Effort:* 4–8 weeks, 100–300 GPU-hours. *Main risk:* the Neural Engine falls back to CPU on some op. Profile on day one with a dummy model of the same graph.
4. **Commercial-safe synthetic set from below** (MHR or own rig), targeted at near-pinch gaps and dorsal views. *Effect:* exact contact ground truth; the documented 10–20% error reductions when mixed with real data. *Effort:* 4–6 weeks. *Main risk:* synthetic-to-real gap; mitigate by matching the camera geometry and the iPhone 0.5× lens distortion.
5. **Own large teacher (Plan C)**, only if 1–4 plateau. *Main risk:* cost and time for a gain that 2–3 may already deliver.

## Caveats

- **Measured by others vs estimated.** Neural Engine timings for RTMPose-hand, MobileOne-class hand students and batch-of-two on current iPhone Pro chips are **not published**. All my 240 Hz feasibility statements are estimates from iPhone 12/13 classification timings. GPU-hour figures and "expected gain" levels are my estimates, not sourced numbers.
- **Weaker sources.** Deformer's occlusion-bucket numbers come from a secondary review, and WiLoR's 138–175 FPS (from the WiLoR paper) covers the detector only, not the full pipeline. Fast-HaMeR (2026) and fasterhamer are recent and have little independent replication.
- **Licences.** Using non-commercial models (HaMeR's MANO dependency, WiLoR CC-BY-NC-ND) to *generate training labels* for a commercial product is a legal grey area.\[19\] The SMPL family licence explicitly forbids training networks for commercial use.\[45\] Get counsel before shipping anything derived from them.
- **Ego-Exo4D.** Its commercial-use language comes from the official getting-started page, but I did not read the full agreement.\[41\]
- **Hard physical limit.** A fingertip fully hidden from the only runtime camera can only be *inferred*. No model on this hardware will "see" it. At runtime you have one view; the second view (Mac camera) is a training-time asset, though you could also try it at runtime when the lid angle allows.

## Sources

1. <https://arxiv.org/pdf/2304.12301>
2. <https://arxiv.org/pdf/2603.16444>
3. <https://arxiv.org/pdf/2006.10214>
4. [Hand landmarks detection guide | Google AI Edge | Google AI for Developers](https://ai.google.dev/edge/mediapipe/solutions/vision/hand_landmarker)
5. [How MediaPipe AI Nail Biting Detection Works](https://stopbiting.today/blog/mediapipe-ai-detection-explained)
6. [MobileOne: An Improved One millisecond Mobile Backbone Pavan Kumar Anasosalu](https://arxiv.org/pdf/2206.04040)
7. [MobileOne: An Improved One millisecond Mobile Backbone](https://www.alphaxiv.org/abs/2206.04040)
8. [HOT3D: Hand and Object Tracking in 3D from Egocentric Multi-View Videos](https://arxiv.org/pdf/2411.19167)
9. [GitHub - VimalMollyn/fasterhamer · GitHub](https://github.com/VimalMollyn/fasterhamer)
10. [UmeTrack: Unified multi-view end-to-end hand tracking for VR](https://dl.acm.org/doi/fullHtml/10.1145/3550469.3555378)
11. [RTMPose: Real-Time Multi-Person Pose Estimation based on MMPose Tao Jiang Peng](https://arxiv.org/pdf/2303.07399)
12. [mmpose/projects/rtmpose at main · open-mmlab/mmpose · GitHub](https://github.com/open-mmlab/mmpose/tree/main/projects/rtmpose)
13. [(PDF) RTMPose: Real-Time Multi-Person Pose Estimation based on MMPose](https://www.researchgate.net/publication/369233598_RTMPose_Real-Time_Multi-Person_Pose_Estimation_based_on_MMPose)
14. [mmpose/projects/rtmpose/README.md at main · open-mmlab/mmpose · GitHub](https://github.com/open-mmlab/mmpose/blob/main/projects/rtmpose/README.md)
15. [fastforks/rtmpose · Hugging Face](https://huggingface.co/fastforks/rtmpose)
16. [Reconstructing Hands in 3D with Transformers](https://paperswithcode.com/paper/reconstructing-hands-in-3d-with-transformers)
17. [Vision-Based Hand Shadowing for Robotic Manipulation via Inverse Kinematics](https://arxiv.org/pdf/2603.11383)
18. [WiLoR: End-to-end 3D Hand Localization and Reconstruction in-the-wild](https://hyper.ai/en/papers/2409.12259)
19. [GitHub - rolpotamias/WiLoR: WiLoR: End-to-end 3D hand localization and reconstruction in-the-wild · GitHub](https://github.com/rolpotamias/WiLoR)
20. [lyonsno/wilor-mlx · Hugging Face](https://huggingface.co/lyonsno/wilor-mlx)
21. [Hamba: Single-view 3D Hand Reconstruction with Graph-guided Bi-Scanning Mamba](https://proceedings.neurips.cc/paper_files/paper/2024/file/03e9a69e5b686c316a07d73f0cf5e225-Paper-Conference.pdf)
22. [NeurIPS Poster Hamba: Single-view 3D Hand Reconstruction with Graph-guided Bi-Scanning Mamba](https://neurips.cc/virtual/2024/poster/93574)
23. [Hamba: Одноракурсная 3D-реконструкция руки с графоуправляемой бисканирующей Mamba](https://www.alphaxiv.org/ru/abs/2407.09646)
24. [(PDF) Fast-HaMeR: Boosting Hand Mesh Reconstruction using Knowledge Distillation](https://www.researchgate.net/publication/402612226_Fast-HaMeR_Boosting_Hand_Mesh_Reconstruction_using_Knowledge_Distillation)
25. [Detect Body and Hand Pose with Vision](https://wwdcnotes.com/documentation/wwdc20-10653-detect-body-and-hand-pose-with-vision/)
26. [Detect Body and Hand Pose with Vision - WWDC20 - Videos - Apple Developer](https://developer.apple.com/videos/play/wwdc2020/10653/)
27. [Meta's SAM 3D Body Turns a Single Photo Into a Riggable Human Mesh](https://alphasignal.ai/model/meta-s-sam-3d-body-turns-a-single-photo-into-a-riggable-human-mesh)
28. [SAM 3D: Meta presents models for 3D reconstruction from everyday images](https://3druck.com/en/programs/sam-3d-meta-presents-models-for-3d-reconstruction-from-everyday-images-22152061/)
29. [SAM 3D Online: Try Meta's SAM 3D Objects in Your Browser](https://www.3daistudio.com/Models/SAM-3D)
30. [Introducing SAM 3D: Powerful 3D Reconstruction for Physical World Images](https://ai.meta.com/blog/sam-3d/)
31. [GitHub - zc-alexfan/digit-interacting: \[3DV 2021 Oral\] Estimating two strongly interacting hand poses using Probabilistic Per-pixel Part Segmentation. · GitHub](https://github.com/zc-alexfan/digit-interacting)
32. [GitHub - lmb-freiburg/freihand: A dataset for estimation of hand pose and shape from single color images. · GitHub](https://github.com/lmb-freiburg/freihand)
33. [HandVQA: Diagnosing and Improving Fine-Grained Spatial Reasoning about Hands in Vision-Language Models](https://arxiv.org/pdf/2603.26362)
34. [NeuralAnnot: Neural Annotator for 3D Human Mesh Training Sets](https://arxiv.org/pdf/2011.11232)
35. [A Dataset of Relighted 3D Interacting Hands](https://arxiv.org/html/2310.17768.pdf)
36. [InterHand2.6M/README.md at main · facebookresearch/InterHand2.6M · GitHub](https://github.com/facebookresearch/InterHand2.6M/blob/main/README.md)
37. [GitHub - shreyashampali/ho3d: A dataset for pose estimation of hand when interacting with object and severe occlusions. · GitHub](https://github.com/shreyashampali/ho3d)
38. [AssemblyHands: Towards Egocentric Activity Understanding via 3D Hand Pose Estimation](https://openaccess.thecvf.com/content/CVPR2023/papers/Ohkawa_AssemblyHands_Towards_Egocentric_Activity_Understanding_via_3D_Hand_Pose_Estimation_CVPR_2023_paper.pdf)
39. [Meta’s Project Aria: Use Cases and Development Opportunities](https://chierhu.medium.com/metas-project-aria-use-cases-and-development-opportunities-3734532afb4c)
40. [HOT3D Dataset License Agreement](https://www.projectaria.com/datasets/hot3D/license/)
41. [Getting Started | Ego-Exo4D Documentation](https://docs.ego-exo4d-data.org/getting-started/)
42. [RenderIH: A Large-scale Synthetic Dataset for 3D Interacting Hand Pose Estimation](https://arxiv.org/html/2309.09301.pdf)
43. [\[2309.09301\] RenderIH: A Large-scale Synthetic Dataset for 3D Interacting Hand Pose Estimation](https://arxiv.org/abs/2309.09301)
44. [Analyzing the Synthetic-to-Real Domain Gap in 3D Hand Pose Estimation](https://openaccess.thecvf.com/content/CVPR2025/papers/Zhao_Analyzing_the_Synthetic-to-Real_Domain_Gap_in_3D_Hand_Pose_Estimation_CVPR_2025_paper.pdf)
45. [SMPL-Model License - Max-Planck-Gesellschaft](https://smpl.is.tue.mpg.de/modellicense.html)
46. [wiki/wiki/SMPL.md at main · Meshcapade/wiki · GitHub](https://github.com/Meshcapade/wiki/blob/main/wiki/SMPL.md)
47. <https://arxiv.org/pdf/2106.05266>
48. [Semi-Supervised 3D Hand Shape and Pose Estimation with Label Propagation](https://arxiv.org/pdf/2111.15199)
49. [Deformer: Dynamic Fusion Transformer for Robust Hand Pose Estimation Qichen Fu1](https://arxiv.org/pdf/2303.04991)
50. [TempCLR: Reconstructing Hands via Time-Coherent Contrastive Learning](https://arxiv.org/html/2209.00489)
51. [\[2209.00489\] TempCLR: Reconstructing Hands via Time-Coherent Contrastive Learning](https://ar5iv.labs.arxiv.org/html/2209.00489)
52. [Deploying Transformers on the Apple Neural Engine - Apple Machine Learning Research](https://machinelearning.apple.com/research/neural-engine-transformers)
53. [MobileI2V: Fast and High-Resolution Image-to-Video on Mobile Devices](https://arxiv.org/pdf/2511.21475)
54. [MobileViG: Graph-Based Sparse Attention for Mobile Vision Applications](https://arxiv.org/pdf/2307.00395)
55. [GitHub - Aseel1206/radxa-cubie-a7a-npu-mediapipe-hands: MediaPipe palm detector + hand landmarks on the Radxa Cubie A7A (Allwinner A733) NPU: converted .nb files, conversion scripts, benchmarks · GitHub](https://github.com/Aseel1206/radxa-cubie-a7a-npu-mediapipe-hands)
