# Models

Weights are not committed. Each entry below says where a file comes from and under what terms;
`docs/research/licensing.md` has the full matrix and the clauses.

| File | Source | Licence | Notes |
|---|---|---|---|
| `mediapipe/hand_landmarker.task` | `https://storage.googleapis.com/mediapipe-models/hand_landmarker/hand_landmarker/float16/1/hand_landmarker.task` | Apache-2.0 (Google model card) | sha256 `fbc2a30080c3c557093b5ddfc334698132eb341044ccee322ccf8bcf3607cde1`. Zip of `hand_detector.tflite` (192x192 palm detector) and `hand_landmarks_detector.tflite` (224x224 landmark model). |
| `hand_detector.mlpackage`, `hand_landmarks_detector.mlpackage` (inside the `fasthands` wheel) | PyPI `fasthands==0.4.0` | Apache-2.0 weights (Google), MIT conversion code | FP16 Core ML conversions of the two models above. This is what the `coreml_mp` tracker loads by default. |
| `hand_detector_whim.mlpackage` (inside the `fasthands` wheel) | PyPI `fasthands==0.4.0` | **Fine-tuned on WHIM, CC BY-NC-ND 4.0** | The wheel's own default detector. **Not used here and must never ship.** |
| `coreml/*.mlpackage` | produced by `perception/scripts/convert_mediapipe.py` from the `.task` above | Apache-2.0 | Our own conversions (variants for the optimisation experiments). |
