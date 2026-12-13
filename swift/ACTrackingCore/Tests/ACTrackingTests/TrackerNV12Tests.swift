// The whole tracker on real camera footage: NV12 buffers straight from the decoder (real plane padding,
// real 4:2:0 chroma) against the RGB path on the same frames reconstructed with the reference formulae.
// Needs a local capture and the converted models, which stay out of version control; skipped without them.
//   AC_NV12_CLIP=<video.mp4>  (default data/captures/air-flash/video.mp4)  AC_NV12_START_S=<seconds> (default 20)
import ACTracking
import ACTrackingCore
import AVFoundation
import CoreML
import XCTest

/// Mirrors `StreamRunner.pixelSource` of the phone app (apps/ACProbe/Sources/StreamProbe.swift).
func nv12Source(_ pb: CVPixelBuffer, matrix: YCbCrMatrix) -> PixelSource? {
    let fmt = CVPixelBufferGetPixelFormatType(pb)
    guard fmt == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange || fmt == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
          CVPixelBufferGetPlaneCount(pb) == 2,
          let y = CVPixelBufferGetBaseAddressOfPlane(pb, 0), let c = CVPixelBufferGetBaseAddressOfPlane(pb, 1) else { return nil }
    return .nv12(y: UnsafePointer(y.assumingMemoryBound(to: UInt8.self)), yBytesPerRow: CVPixelBufferGetBytesPerRowOfPlane(pb, 0),
                 cbcr: UnsafePointer(c.assumingMemoryBound(to: UInt8.self)), cbcrBytesPerRow: CVPixelBufferGetBytesPerRowOfPlane(pb, 1),
                 width: CVPixelBufferGetWidthOfPlane(pb, 0), height: CVPixelBufferGetHeightOfPlane(pb, 0),
                 fullRange: fmt == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, matrix: matrix)
}

extension NV12Image {
    /// Copies a locked decoder buffer, keeping its row strides.
    init(_ pb: CVPixelBuffer, conv: Conversion) {
        self.init(w: CVPixelBufferGetWidthOfPlane(pb, 0), h: CVPixelBufferGetHeightOfPlane(pb, 0), conv: conv, yCode: 0, cb: 0, cr: 0,
                  yBpr: CVPixelBufferGetBytesPerRowOfPlane(pb, 0), cBpr: CVPixelBufferGetBytesPerRowOfPlane(pb, 1))
        let yp = CVPixelBufferGetBaseAddressOfPlane(pb, 0)!.assumingMemoryBound(to: UInt8.self)
        let cp = CVPixelBufferGetBaseAddressOfPlane(pb, 1)!.assumingMemoryBound(to: UInt8.self)
        y = Array(UnsafeBufferPointer(start: yp, count: yBpr * h))
        c = Array(UnsafeBufferPointer(start: cp, count: cBpr * ch))
    }
}

final class TrackerNV12Tests: XCTestCase {
    func testTrackerOnDecodedNV12MatchesRGBPath() throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let env = ProcessInfo.processInfo.environment
        let clip = env["AC_NV12_CLIP"].map { URL(fileURLWithPath: $0) } ?? repo.appendingPathComponent("data/captures/air-flash/video.mp4")
        let models = repo.appendingPathComponent("models/coreml")
        let det = models.appendingPathComponent("det_fp16_b1.mlpackage"), lm = models.appendingPathComponent("lm_fp16_b1.mlpackage")
        let lm2 = models.appendingPathComponent("lm_fp16_b2.mlpackage")
        for u in [clip, det, lm, lm2] where !FileManager.default.fileExists(atPath: u.path) {
            throw XCTSkip("needs \(u.lastPathComponent) (local data, not in version control)")
        }

        let asset = AVURLAsset(url: clip)
        let track = try XCTUnwrap(asset.tracks(withMediaType: .video).first)
        let reader = try AVAssetReader(asset: asset)
        let start = Double(env["AC_NV12_START_S"] ?? "20") ?? 20
        reader.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600), duration: CMTime(seconds: 0.25, preferredTimescale: 600))
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange])
        out.alwaysCopiesSampleData = false
        reader.add(out)
        XCTAssertTrue(reader.startReading())

        let size = track.naturalSize
        let w = Int(size.width), h = Int(size.height)
        func tracker() throws -> HandTracker {
            try HandTracker(models: HandModelURLs(detector: det, landmark: lm, landmarkBatch2: lm2), computeUnits: .cpuOnly,
                            imageWidth: w, imageHeight: h, maxHands: 2)
        }
        let a = try tracker(), b = try tracker()
        var frames = 0, sameCount = 0, compared = 0, handsSeen = 0
        var sumPx = 0.0, maxPx = 0.0
        var matrixName = ""
        while let sb = out.copyNextSampleBuffer(), let pb = CMSampleBufferGetImageBuffer(sb) {
            let m = CVBufferCopyAttachment(pb, kCVImageBufferYCbCrMatrixKey, nil) as? String
            let matrix: YCbCrMatrix = m == (kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String) ? .bt601 : .bt709
            matrixName = m ?? "none"
            CVPixelBufferLockBaseAddress(pb, .readOnly)
            let full = CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            let src = try XCTUnwrap(nv12Source(pb, matrix: matrix))
            try a.process(src)
            let rgb = NV12Image(pb, conv: Conversion(matrix: matrix, fullRange: full)).reconstructed()
            CVPixelBufferUnlockBaseAddress(pb, .readOnly)
            try rgb.px.withUnsafeBufferPointer { p in
                try b.process(.rgb8(base: p.baseAddress!, width: rgb.w, height: rgb.h, bytesPerRow: rgb.bpr))
            }
            frames += 1
            handsSeen += a.core.handCount
            guard a.core.handCount == b.core.handCount else { continue }
            sameCount += 1
            for i in 0..<a.core.handCount {
                // pair each NV12 hand with the nearest RGB hand (order may differ)
                let ha = a.core.hand(at: i).landmarks
                var best = Double.infinity
                for j in 0..<b.core.handCount {
                    let hb = b.core.hand(at: j).landmarks
                    var s = 0.0
                    for k in 0..<21 {
                        let dx = Double(ha[3 * k] - hb[3 * k]) * Double(w), dy = Double(ha[3 * k + 1] - hb[3 * k + 1]) * Double(h)
                        s += (dx * dx + dy * dy).squareRoot()
                    }
                    best = min(best, s / 21)
                }
                sumPx += best; maxPx = max(maxPx, best); compared += 1
            }
        }
        print(String(format: "tracker NV12 vs RGB on %@ (%dx%d, matrix %@): %d frames, hands seen %d, same hand count %d, mean landmark distance %.2f px, worst frame %.2f px",
                     clip.lastPathComponent, w, h, matrixName, frames, handsSeen, sameCount, compared > 0 ? sumPx / Double(compared) : 0, maxPx))
        XCTAssertGreaterThan(frames, 30)
        XCTAssertGreaterThan(handsSeen, 0, "no hand in the chosen clip segment; pick another AC_NV12_START_S")
        XCTAssertGreaterThanOrEqual(Double(sameCount), 0.95 * Double(frames))
        XCTAssertLessThan(sumPx / Double(max(compared, 1)), 1.5, "NV12 and RGB landmarks disagree on average")
    }
}
