"""Model conversion: MediaPipe ``.task`` -> TFLite graph -> PyTorch -> Core ML.

``tflite_extract`` and ``tflite_torch`` are adapted from the ``fasthands`` project
(https://github.com/VimalMollyn/Mediapipe-Hands-PyTorch-CoreML, MIT licence,
Copyright (c) Vimal Mollyn). Only the original Google weights are ever converted.
"""
