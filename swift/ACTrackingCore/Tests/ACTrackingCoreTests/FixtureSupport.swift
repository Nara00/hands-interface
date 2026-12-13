import ACTrackingCore
import Foundation
import XCTest

/// Fixtures written by perception/scripts/export_swift_fixtures.py: `index.json` + float32 LE `fixtures.bin`.
final class Fixtures {
    static let shared: Fixtures = {
        do { return try Fixtures() } catch { fatalError("cannot load fixtures: \(error)") }
    }()

    let index: [String: Any]
    let blob: [Float]

    init() throws {
        guard let dir = Bundle.module.url(forResource: "Fixtures", withExtension: nil) else {
            throw NSError(domain: "Fixtures", code: 1)
        }
        let json = try Data(contentsOf: dir.appendingPathComponent("index.json"))
        index = try JSONSerialization.jsonObject(with: json) as! [String: Any]
        let data = try Data(contentsOf: dir.appendingPathComponent("fixtures.bin"))
        precondition(data.count % 4 == 0)
        blob = data.withUnsafeBytes { raw in
            (0..<(data.count / 4)).map { Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self))) }
        }
    }

    func floats(_ ref: Any?) -> [Float] {
        let r = ref as! [String: Any]
        let o = (r["o"] as! NSNumber).intValue, n = (r["n"] as! NSNumber).intValue
        return Array(blob[o..<(o + n)])
    }

    var details: [[String: Any]] { index["details"] as! [[String: Any]] }
    var runs: [[String: Any]] { index["runs"] as! [[String: Any]] }
}

func int(_ v: Any?) -> Int { (v as! NSNumber).intValue }
func ints(_ v: Any?) -> [Int] { (v as! [NSNumber]).map(\.intValue) }
func flt(_ v: Any?) -> Float { Float((v as! NSNumber).doubleValue) }
func roiFrom(_ v: [Float]) -> ROI { ROI(cx: v[0], cy: v[1], width: v[2], height: v[3], rotation: v[4]) }
func roiFrom(_ v: Any?) -> ROI { roiFrom((v as! [NSNumber]).map { Float($0.doubleValue) }) }
func rois(_ v: Any?) -> [ROI] { (v as! [Any]).map { roiFrom($0) } }

func detectionsFrom(_ flat: [Float]) -> [Detection] {
    stride(from: 0, to: flat.count, by: 19).map { o in
        var kp = SIMD16<Float>(repeating: 0)
        for k in 0..<14 { kp[k] = flat[o + 4 + k] }
        return Detection(xmin: flat[o], ymin: flat[o + 1], width: flat[o + 2], height: flat[o + 3], keypoints: kp, score: flat[o + 18])
    }
}

func simd64(_ v: [Float]) -> SIMD64<Float> {
    var s = SIMD64<Float>(repeating: 0)
    for i in 0..<min(64, v.count) { s[i] = v[i] }
    return s
}

/// Tolerances of the acceptance test.
enum Tol {
    static let normalised: Float = 1e-5
    static let pixels: Double = 1e-3
}

/// Max-abs-difference accumulator for one stage; prints a `PARITY` line used for the report.
final class Stage {
    let name: String
    let unit: String
    private(set) var count = 0
    private(set) var maxDiff: Double = 0

    init(_ name: String, unit: String = "norm") {
        self.name = name
        self.unit = unit
    }

    func add(_ a: Float, _ b: Float) { add(Double(a), Double(b)) }

    func add(_ a: Double, _ b: Double) {
        count += 1
        let d = a.isNaN && b.isNaN ? 0 : abs(a - b)
        maxDiff = max(maxDiff, d.isNaN ? .infinity : d)
    }

    func add(_ a: Detection, _ b: Detection) {
        add(a.xmin, b.xmin); add(a.ymin, b.ymin); add(a.width, b.width); add(a.height, b.height); add(a.score, b.score)
        for k in 0..<14 { add(a.keypoints[k], b.keypoints[k]) }
    }

    func add(_ a: ROI, _ b: ROI) {
        add(a.cx, b.cx); add(a.cy, b.cy); add(a.width, b.width); add(a.height, b.height); add(a.rotation, b.rotation)
    }

    /// Compares two crop->image transforms by the image points of the crop's four corners (pixels).
    func add(_ a: AffineTransform2x3, _ b: [Double], size: Int) {
        let m = AffineTransform2x3(m00: b[0], m01: b[1], m02: b[2], m10: b[3], m11: b[4], m12: b[5])
        let s = Double(size)
        for (u, v) in [(0.0, 0.0), (s, 0.0), (0.0, s), (s, s)] {
            let p = a.apply(u, v), q = m.apply(u, v)
            add(p.x, q.x); add(p.y, q.y)
        }
    }

    func check(_ tol: Double, file: StaticString = #filePath, line: UInt = #line) {
        print(String(format: "PARITY | %@ | values %d | max abs diff %.3g %@", name, count, maxDiff, unit))
        XCTAssertGreaterThan(count, 0, "\(name): nothing compared", file: file, line: line)
        XCTAssertLessThanOrEqual(maxDiff, tol, "\(name) exceeds tolerance", file: file, line: line)
    }
}
