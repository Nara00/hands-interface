import ACTrackingCore
import Darwin
import XCTest

// Counts heap allocations made by the current thread through libmalloc's `malloc_logger` hook (the
// hook MallocStackLogging uses). Only the test thread is counted.
private typealias MallocLogger = @convention(c) (UInt32, UInt, UInt, UInt, UInt, UInt32) -> Void
private var allocationCount = 0
private var countingThread: pthread_t?
private let mallocLogTypeAllocate: UInt32 = 2

private let countingLogger: MallocLogger = { type, _, _, _, _, _ in
    if type & mallocLogTypeAllocate != 0, let t = countingThread, pthread_equal(pthread_self(), t) != 0 {
        allocationCount += 1
    }
}

private func withAllocationCounting<T>(_ body: () -> T) -> (T, Int)? {
    guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "malloc_logger") else { return nil }  // RTLD_DEFAULT
    let slot = sym.assumingMemoryBound(to: Optional<MallocLogger>.self)
    guard slot.pointee == nil else { return nil }
    allocationCount = 0
    countingThread = pthread_self()
    slot.pointee = countingLogger
    let r = body()
    slot.pointee = nil
    countingThread = nil
    return (r, allocationCount)
}

final class AllocationTests: XCTestCase {
    /// Tracking-only frames (no detector) must not allocate: beginFrame, ROI and crop transform
    /// queries, submitLandmarks for every ROI, endFrame, reading the hands.
    func testTrackingOnlyPathDoesNotAllocate() throws {
        // Sanity: the hook must see an allocation we make on purpose.
        guard let (_, probe) = withAllocationCounting({ () -> Int in
            let a = [Int](repeating: 1, count: 1000)
            return a.reduce(0, +)
        }), probe >= 1 else {
            throw XCTSkip("malloc_logger hook unavailable; allocation count not measured")
        }

        let fx = Fixtures.shared
        let run = fx.runs.first { ($0["video"] as! String) == "rubik-two-hands" }!
        let w = int(run["width"]), h = int(run["height"]), n = int(run["n_frames"])
        let ranDetector = ints(run["ran_detector"]), nROIs = ints(run["n_rois"])
        let rowCounts = ints(run["det_rows_count"]), rowIndex = ints(run["det_rows_index"])
        let lmRaw = fx.floats(run["lm_raw"]), detRows = fx.floats(run["det_rows"])
        var boxes = [Float](repeating: 0, count: 2016 * 18), scores = [Float](repeating: -100, count: 2016)

        let core = HandTrackingCore(imageWidth: w, imageHeight: h)
        var roiCursor = 0, rowCursor = 0
        var trackingFrames = 0, trackingAllocations = 0, sink: Float = 0
        for f in 0..<n {
            let tracking = ranDetector[f] == 0
            if !tracking {
                _ = core.beginFrame()
                for i in 0..<boxes.count { boxes[i] = 0 }
                for i in 0..<scores.count { scores[i] = -100 }
                for r in 0..<rowCounts[f] {
                    let a = rowIndex[rowCursor + r], o = (rowCursor + r) * 19
                    for c in 0..<18 { boxes[a * 18 + c] = detRows[o + c] }
                    scores[a] = detRows[o + 18]
                }
                rowCursor += rowCounts[f]
                boxes.withUnsafeBufferPointer { b in
                    scores.withUnsafeBufferPointer { s in core.submitDetectorOutput(rawBoxes: b, rawScores: s) }
                }
            }
            let frame = { () -> Void in
                if tracking { _ = core.beginFrame() }
                lmRaw.withUnsafeBufferPointer { p in
                    for i in 0..<core.roiCount {
                        let t = core.landmarkCropTransform(at: i)
                        sink += Float(t.m02) + core.roi(at: i).cx
                        let o = (roiCursor + i) * 128
                        core.submitLandmarks(roiIndex: i, landmarks: UnsafeBufferPointer(rebasing: p[o..<o + 63]),
                                             presence: p[o + 63], handedness: p[o + 64],
                                             world: UnsafeBufferPointer(rebasing: p[o + 65..<o + 128]))
                    }
                }
                core.endFrame()
                for i in 0..<core.handCount { sink += core.hand(at: i).landmarks[0] + core.hand(at: i).handednessRaw }
                for i in 0..<core.trackedROICount { sink += core.trackedROI(at: i).cx }
            }
            XCTAssertEqual(core.roiCount, nROIs[f])
            if tracking && f > 10 {  // after warm-up
                let (_, count) = withAllocationCounting(frame)!
                trackingFrames += 1
                trackingAllocations += count
            } else {
                frame()
            }
            roiCursor += nROIs[f]
        }
        XCTAssertGreaterThan(trackingFrames, 200)
        #if DEBUG
        // Unoptimised builds allocate inside libswiftCore's unspecialised IndexingIterator.next (every
        // `for` loop over a range/array), about 175 times per two-hand frame. That is a property of -Onone,
        // not of this code; the guarantee is checked with `swift test -c release`.
        print("ALLOC | debug build | tracking-only frames \(trackingFrames) | heap allocations \(trackingAllocations) (not asserted in -Onone; run swift test -c release) | sink finite \(sink.isFinite)")
        #else
        print("ALLOC | release build | tracking-only frames \(trackingFrames) | heap allocations \(trackingAllocations) | sink finite \(sink.isFinite)")
        XCTAssertEqual(trackingAllocations, 0)
        #endif
    }
}
