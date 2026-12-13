import AVFoundation

/// Enumerates what AVFoundation actually exposes to a third-party app on this device.
/// Needs no camera permission: discovery and format tables are readable without it.
enum FormatProbe {
    static func fourcc(_ v: FourCharCode) -> String {
        let bytes = [UInt8((v >> 24) & 0xff), UInt8((v >> 16) & 0xff), UInt8((v >> 8) & 0xff), UInt8(v & 0xff)]
        return String(bytes: bytes, encoding: .ascii) ?? String(v)
    }

    static func describe(_ d: AVCaptureDevice) -> [String: Any] {
        var formats: [[String: Any]] = []
        for (i, f) in d.formats.enumerated() {
            let dims = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            var stab: [Int] = []
            for m in [AVCaptureVideoStabilizationMode.off, .standard, .cinematic, .cinematicExtended] where f.isVideoStabilizationModeSupported(m) {
                stab.append(m.rawValue)
            }
            formats.append([
                "index": i,
                "width": Int(dims.width), "height": Int(dims.height),
                "fourcc": fourcc(CMFormatDescriptionGetMediaSubType(f.formatDescription)),
                "fps_ranges": f.videoSupportedFrameRateRanges.map { [$0.minFrameRate, $0.maxFrameRate] },
                "binned": f.isVideoBinned,
                "fov_deg": f.videoFieldOfView,
                "gdc_fov_deg": f.geometricDistortionCorrectedVideoFieldOfView,
                "min_exposure_s": f.minExposureDuration.seconds, "max_exposure_s": f.maxExposureDuration.seconds,
                "min_iso": f.minISO, "max_iso": f.maxISO,
                "multicam": f.isMultiCamSupported,
                "hdr": f.isVideoHDRSupported,
                "max_zoom": Double(f.videoMaxZoomFactor),
                "depth_formats": f.supportedDepthDataFormats.count,
                "autofocus_system": f.autoFocusSystem.rawValue,
                "stabilization_modes": stab,
                "color_spaces": f.supportedColorSpaces.map { $0.rawValue },
            ])
        }
        return [
            "name": d.localizedName,
            "type": d.deviceType.rawValue,
            "position": d.position == .back ? "back" : (d.position == .front ? "front" : "unspecified"),
            "is_virtual": d.isVirtualDevice,
            "constituents": d.constituentDevices.map { $0.deviceType.rawValue },
            "min_focus_distance_mm": d.minimumFocusDistance,
            "lens_aperture": d.lensAperture,
            "has_torch": d.hasTorch,
            "lock_lens_position_supported": d.isLockingFocusWithCustomLensPositionSupported,
            "custom_exposure_supported": d.isExposureModeSupported(.custom),
            "gdc_supported": d.isGeometricDistortionCorrectionSupported,
            "n_formats": d.formats.count,
            "formats": formats,
        ]
    }

    static func run() {
        let types: [AVCaptureDevice.DeviceType] = [
            .builtInWideAngleCamera, .builtInUltraWideCamera, .builtInTelephotoCamera,
            .builtInDualCamera, .builtInDualWideCamera, .builtInTripleCamera,
            .builtInTrueDepthCamera, .builtInLiDARDepthCamera,
        ]
        let session = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .unspecified)
        let devices = session.devices.map(describe)
        var multicam: [[String]] = []
        if AVCaptureMultiCamSession.isMultiCamSupported {
            multicam = session.supportedMultiCamDeviceSets.map { $0.map { "\($0.deviceType.rawValue)@\($0.position == .back ? "back" : "front")" }.sorted() }
        }
        Report.emit("formats", [
            "camera_authorization": AVCaptureDevice.authorizationStatus(for: .video).rawValue,
            "devices": devices,
            "multicam_supported": AVCaptureMultiCamSession.isMultiCamSupported,
            "multicam_device_sets": multicam,
        ])
    }
}
