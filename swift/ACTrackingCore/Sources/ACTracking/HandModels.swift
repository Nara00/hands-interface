import Accelerate
import ACTrackingCore
import CoreML
import Foundation

/// Where the three converted networks live (compiled `.mlmodelc`, or `.mlpackage` to compile on load).
public struct HandModelURLs: Sendable {
    public var detector: URL
    public var landmark: URL
    /// Batch-2 variant of the landmark network: one call for two hands. Optional.
    public var landmarkBatch2: URL?

    public init(detector: URL, landmark: URL, landmarkBatch2: URL?) {
        self.detector = detector
        self.landmark = landmark
        self.landmarkBatch2 = landmarkBatch2
    }
}

public enum HandModelError: Error {
    case missingOutput(String)
    case unexpectedType(String)
}

/// One converted network with a preallocated float32 NHWC input and its outputs widened to `Float`.
///
/// The converted models take `image` as float32 and return float16 arrays (`Identity`, `Identity_1`, ...).
/// Widening float16 -> float32 is exact and is what the Python pipeline does.
final class Network {
    let model: MLModel
    let input: MLMultiArray
    let inputPointer: UnsafeMutablePointer<Float>
    private let provider: MLDictionaryFeatureProvider
    private let outputNames: [String]
    /// One buffer per output, in `outputNames` order, refilled by every `predict()`.
    private(set) var outputs: [UnsafeMutableBufferPointer<Float>]

    init(url: URL, computeUnits: MLComputeUnits, batch: Int, side: Int, outputNames: [String]) throws {
        let cfg = MLModelConfiguration()
        cfg.computeUnits = computeUnits
        let compiled = url.pathExtension == "mlmodelc" ? url : try MLModel.compileModel(at: url)
        model = try MLModel(contentsOf: compiled, configuration: cfg)
        input = try MLMultiArray(shape: [NSNumber(value: batch), NSNumber(value: side), NSNumber(value: side), 3], dataType: .float32)
        inputPointer = input.dataPointer.bindMemory(to: Float.self, capacity: batch * side * side * 3)
        provider = try MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(multiArray: input)])
        self.outputNames = outputNames
        outputs = []
        // Size the output buffers from the model description.
        for name in outputNames {
            guard let d = model.modelDescription.outputDescriptionsByName[name], let c = d.multiArrayConstraint else {
                throw HandModelError.missingOutput(name)
            }
            let n = c.shape.reduce(1) { $0 * $1.intValue }
            let buf = UnsafeMutableBufferPointer<Float>.allocate(capacity: n)
            buf.initialize(repeating: 0)
            outputs.append(buf)
        }
    }

    deinit { for b in outputs { b.deallocate() } }

    /// The prediction runs inside its own autorelease pool: Core ML returns autoreleased, IOSurface-backed
    /// output arrays, and a capture thread or command-line loop never drains a pool on its own. Without
    /// this the process dies after a few thousand calls ("Failed to allocate memory IOSurface object"),
    /// which is how it was found on the first replay of a recorded take.
    func predict() throws {
        try autoreleasepool { try predictUnpooled() }
    }

    private func predictUnpooled() throws {
        let out = try model.prediction(from: provider)
        for (k, name) in outputNames.enumerated() {
            guard let a = out.featureValue(for: name)?.multiArrayValue else { throw HandModelError.missingOutput(name) }
            try Self.copy(a, into: outputs[k], name: name)
        }
    }

    /// Copies an output array into a dense row-major `Float` buffer, honouring the array's strides.
    ///
    /// An output array is not dense on the Neural Engine: rows come back padded. Measured on this Mac
    /// (2026-12-04): the detector's [1, 2016, 18] boxes have strides [64512, 32, 1] and the two-hand
    /// landmarks [2, 63] have strides [64, 1]. Reading `dataPointer` as if it were dense gave garbage
    /// boxes, and the first Swift replay on the Neural Engine found no hand in 6,702 frames while the
    /// CPU run (dense arrays) matched the reference. Set ACTRACK_DEBUG_LAYOUT=1 to print each output's
    /// shape and strides once.
    private static let debugLayout = ProcessInfo.processInfo.environment["ACTRACK_DEBUG_LAYOUT"] != nil
    nonisolated(unsafe) private static var reported = Set<String>()

    static func copy(_ a: MLMultiArray, into dst: UnsafeMutableBufferPointer<Float>, name: String) throws {
        let shape = a.shape.map(\.intValue), strides = a.strides.map(\.intValue)
        if debugLayout, !reported.contains(name + "\(shape)") {
            reported.insert(name + "\(shape)")
            FileHandle.standardError.write("layout \(name) shape \(shape) strides \(strides) type \(a.dataType.rawValue)\n".data(using: .utf8)!)
        }
        let rank = shape.count
        let cols = shape.last ?? 1
        let rows = shape.dropLast().reduce(1, *)
        precondition(rows * cols <= dst.count, "output buffer too small for \(name)")
        // Element offset of every row start: mixed-radix walk over the leading dimensions.
        var index = [Int](repeating: 0, count: max(rank - 1, 0))
        let lastStride = strides.last ?? 1
        let base = a.dataPointer
        for r in 0..<rows {
            var off = 0
            for d in 0..<index.count { off += index[d] * strides[d] }
            let out = dst.baseAddress! + r * cols
            switch a.dataType {
            case .float16:
                let src = base.advanced(by: off * 2)
                if lastStride == 1 {
                    var s = vImage_Buffer(data: src, height: 1, width: vImagePixelCount(cols), rowBytes: cols * 2)
                    var d = vImage_Buffer(data: out, height: 1, width: vImagePixelCount(cols), rowBytes: cols * 4)
                    vImageConvert_Planar16FtoPlanarF(&s, &d, vImage_Flags(kvImageNoFlags))
                } else {
                    let p = src.bindMemory(to: Float16.self, capacity: (cols - 1) * lastStride + 1)
                    for c in 0..<cols { out[c] = Float(p[c * lastStride]) }
                }
            case .float32:
                let p = base.advanced(by: off * 4).bindMemory(to: Float.self, capacity: (cols - 1) * lastStride + 1)
                if lastStride == 1 { out.update(from: p, count: cols) } else { for c in 0..<cols { out[c] = p[c * lastStride] } }
            default:
                throw HandModelError.unexpectedType(name)
            }
            var d = index.count - 1
            while d >= 0 {
                index[d] += 1
                if index[d] < shape[d] { break }
                index[d] = 0; d -= 1
            }
        }
    }
}
