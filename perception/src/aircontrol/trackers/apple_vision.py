"""Apple Vision ``VNDetectHumanHandPoseRequest`` (2D joints + per-joint confidence)."""

from __future__ import annotations

import time

import cv2
import numpy as np

from ..types import HandObservation, HandTracker, TrackerInfo, TrackerOutput


class AppleVisionTracker(HandTracker):
    """Vision's hand-pose request, fed a reused BGRA ``CVPixelBuffer``.

    The request is stateless (no ROI tracking is exposed), so every frame is a full
    detection. Compute placement is chosen by the OS.
    """

    def __init__(self, name: str = "apple-vision", max_hands: int = 2):
        import Quartz
        import Vision

        self._Q = Quartz
        self._V = Vision
        self._request = Vision.VNDetectHumanHandPoseRequest.alloc().init()
        self._request.setMaximumHandCount_(max_hands)
        self._pixel_buffer = None
        self._pb_size = None
        V = Vision
        self._joint_keys = [
            V.VNHumanHandPoseObservationJointNameWrist,
            V.VNHumanHandPoseObservationJointNameThumbCMC, V.VNHumanHandPoseObservationJointNameThumbMP,
            V.VNHumanHandPoseObservationJointNameThumbIP, V.VNHumanHandPoseObservationJointNameThumbTip,
            V.VNHumanHandPoseObservationJointNameIndexMCP, V.VNHumanHandPoseObservationJointNameIndexPIP,
            V.VNHumanHandPoseObservationJointNameIndexDIP, V.VNHumanHandPoseObservationJointNameIndexTip,
            V.VNHumanHandPoseObservationJointNameMiddleMCP, V.VNHumanHandPoseObservationJointNameMiddlePIP,
            V.VNHumanHandPoseObservationJointNameMiddleDIP, V.VNHumanHandPoseObservationJointNameMiddleTip,
            V.VNHumanHandPoseObservationJointNameRingMCP, V.VNHumanHandPoseObservationJointNameRingPIP,
            V.VNHumanHandPoseObservationJointNameRingDIP, V.VNHumanHandPoseObservationJointNameRingTip,
            V.VNHumanHandPoseObservationJointNameLittleMCP, V.VNHumanHandPoseObservationJointNameLittlePIP,
            V.VNHumanHandPoseObservationJointNameLittleDIP, V.VNHumanHandPoseObservationJointNameLittleTip,
        ]
        self.info = TrackerInfo(
            name=name, family="apple-vision-hand-pose", runtime="apple-vision",
            compute="system-chosen", precision="unknown", provides=("landmark_conf", "handedness"),
            max_hands=max_hands, license="Apple OS framework (no redistributable weights)",
            notes=f"request revision {self._request.revision()}; stateless per-frame detection")

    def reset(self) -> None:
        pass

    def _buffer_for(self, w: int, h: int):
        Q = self._Q
        if self._pb_size != (w, h):
            attrs = {Q.kCVPixelBufferIOSurfacePropertiesKey: {}}
            err, pb = Q.CVPixelBufferCreate(None, w, h, Q.kCVPixelFormatType_32BGRA, attrs, None)
            if err != 0 or pb is None:
                raise RuntimeError(f"CVPixelBufferCreate failed: {err}")
            self._pixel_buffer, self._pb_size = pb, (w, h)
        return self._pixel_buffer

    def process(self, frame_rgb: np.ndarray, t_capture_s: float) -> TrackerOutput:
        Q, V = self._Q, self._V
        t0 = time.perf_counter()
        h, w = frame_rgb.shape[:2]
        pb = self._buffer_for(w, h)
        Q.CVPixelBufferLockBaseAddress(pb, 0)
        try:
            bpr = Q.CVPixelBufferGetBytesPerRow(pb)
            base = Q.CVPixelBufferGetBaseAddress(pb)
            dst = np.frombuffer(base.as_buffer(bpr * h), dtype=np.uint8).reshape(h, bpr)[:, : w * 4].reshape(h, w, 4)
            cv2.cvtColor(frame_rgb, cv2.COLOR_RGB2BGRA, dst=dst)
        finally:
            Q.CVPixelBufferUnlockBaseAddress(pb, 0)
        t1 = time.perf_counter()
        handler = V.VNImageRequestHandler.alloc().initWithCVPixelBuffer_options_(pb, None)
        ok, err = handler.performRequests_error_([self._request], None)
        t2 = time.perf_counter()
        if not ok:
            raise RuntimeError(f"Vision request failed: {err}")

        hands = []
        for obs in self._request.results() or []:
            pts, perr = obs.recognizedPointsForJointsGroupName_error_(
                V.VNHumanHandPoseObservationJointsGroupNameAll, None)
            if pts is None:
                continue
            # A joint Vision did not recognise comes back with confidence 0 and a location that means
            # nothing; it is stored as NaN so no metric or overlay mistakes it for a prediction.
            xy = np.full((21, 2), np.nan, dtype=np.float32)
            conf = np.zeros(21, dtype=np.float32)
            for i, key in enumerate(self._joint_keys):
                p = pts.get(key)
                if p is None:
                    continue
                conf[i] = p.confidence()
                if conf[i] > 0:
                    loc = p.location()
                    xy[i] = (loc.x * w, (1.0 - loc.y) * h)  # Vision: normalised, origin bottom-left
            if not np.isfinite(xy).any():
                continue
            chirality = obs.chirality()
            label = {V.VNChiralityLeft: "Left", V.VNChiralityRight: "Right"}.get(chirality)
            hands.append(HandObservation(landmarks_px=xy, presence=float(obs.confidence()),
                                         landmark_conf=conf, handedness=label))
        t3 = time.perf_counter()
        return TrackerOutput(
            hands=hands,
            timings_ms={"preprocess": (t1 - t0) * 1e3, "pipeline": (t2 - t1) * 1e3,
                        "post": (t3 - t2) * 1e3, "total": (t3 - t0) * 1e3},
            ran_detector=True)
