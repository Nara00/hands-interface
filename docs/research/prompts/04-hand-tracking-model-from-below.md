# 04 - A hand model that does not lose the index finger behind the thumb

(Paste `_context.md` above this.)

**Question.** Our landmark model is MediaPipe's, trained mostly on hands seen from the front or from a
headset. From below, at 240 fps, its two worst failures are the index fingertip hidden by the thumb during a
pinch, and pinches seen from the back of the hand. What is the best route to a model that fixes these and
still runs at 240 inferences per second per hand on an iPhone's Neural Engine?

Research with sources, licences and numbers:
1. **State of the art in real-time hand pose (2022 to now)**: MediaPipe successors, RTMPose-style hand models,
   WiLoR, HaMeR, Hamba, InterHand-family two-hand models, Apple's Vision hand pose, Meta's published
   headset trackers (UmeTrack and later). For each: accuracy under self-occlusion, model size, measured or
   estimated speed on mobile NPUs, licence, and whether weights can be converted to Core ML.
2. **Fine-tuning for our viewpoint.** Datasets with hands seen from below or with heavy thumb-index occlusion
   (FreiHAND, InterHand2.6M, HO-3D, DexYCB, AssemblyHands, Ego-Exo and others: which views they contain).
   Synthetic data pipelines for hands (rendered MANO or NIMBLE hands, domain randomisation, diffusion-based
   augmentation) and how well models trained on them transfer.
3. **Self-labelling.** Using a big slow model (for example a MANO regressor) offline as a teacher on our own
   240 fps recordings to label them, then distilling into a small student. Published results for this recipe.
4. **Temporal models.** Trackers that carry state across frames (so a hidden fingertip keeps a sensible
   estimate), their cost, and how they behave at 240 fps where consecutive frames are nearly identical.
5. **Apple Neural Engine specifics**: operators and tensor shapes that stay on the engine, quantisation,
   batch of two hands, and published timings for small CNNs or transformers at 224 to 256 pixel inputs.

Deliver: three candidate plans (cheapest, balanced, most ambitious) with data needed, training cost in GPU
hours, expected gain on the two failures, and the ranked shortlist.
