// What is needed to know a thing again after it left the desk or was moved, stored in `Thing.appearance`.
//
// A thing is known again only when exactly ONE known thing passes every test: size (area and length), colour
// (chromaticity, which a change of light does not move, and brightness within a wide band, which it does), a
// Vision feature print of its top-down picture (compared at the four quarter turns, since the thing may lie
// turned), and, when both have readable text, that text. Two known things that both pass: nobody is named, unless
// their texts tell them apart. The feature print alone never names a thing: it is one gate among four.
import Foundation
import CoreGraphics
import ImageIO
import Vision
import ACSurface
import simd

public struct Appearance: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    public var version = Appearance.currentVersion
    /// Square metres.
    public var area: Double
    /// Its oriented box: length and width, metres.
    public var length: Double
    public var width: Double
    /// Mean colour as seen (sRGB 0...1).
    public var colour: SIMD3<Double>
    /// Archived `VNFeaturePrintObservation`s of its top-down picture, long axis along the rows, turned by 0, 90,
    /// 180 and 270 degrees. Empty when Vision could not make one.
    public var prints: [Data]
    /// What was written on it. Untrusted.
    public var text: String?

    public init(area: Double, length: Double, width: Double, colour: SIMD3<Double>, prints: [Data] = [], text: String? = nil) {
        self.area = area; self.length = length; self.width = width; self.colour = colour; self.prints = prints; self.text = text
    }

    public func encoded() -> Data { (try? JSONEncoder().encode(self)) ?? Data() }

    public static func decode(_ data: Data) -> Appearance? {
        guard let a = try? JSONDecoder().decode(Appearance.self, from: data), a.version == currentVersion else { return nil }
        return a
    }

    // MARK: Comparing

    public struct Tolerances: Sendable {
        /// Area ratio, length ratio.
        public var area = 1.35
        public var length = 1.25
        /// Distance between chromaticities (r, g of R:G:B).
        public var chroma = 0.045
        /// Brightness ratio either way (light changes).
        public var brightness = 1.6
        /// Feature print distance (Vision's own scale; measured on synthetic things, see the tests).
        public var print: Float = 0.55
        /// Normalised text similarity both texts must reach when both have text.
        public var text = 0.6
        public init() {}
    }

    public struct Comparison: Sendable {
        public var sizeMatches: Bool
        public var colourMatches: Bool
        public var printDistance: Float?
        public var textSimilarity: Double?
        public var matches: Bool
    }

    public func compare(with other: Appearance, _ t: Tolerances = Tolerances()) -> Comparison {
        let sizeOK = Self.ratio(area, other.area) <= t.area && Self.ratio(length, other.length) <= t.length
        let c1 = Self.chroma(colour), c2 = Self.chroma(other.colour)
        let b1 = colour.x + colour.y + colour.z, b2 = other.colour.x + other.colour.y + other.colour.z
        let colourOK = simd_length(c1 - c2) <= t.chroma && Self.ratio(b1, b2) <= t.brightness
        var pd: Float?
        if let ref = other.prints.first.flatMap(Self.unarchive) {
            for d in prints {
                guard let p = Self.unarchive(d) else { continue }
                var x: Float = 0
                if (try? p.computeDistance(&x, to: ref)) != nil { pd = min(pd ?? .infinity, x) }
            }
        }
        var ts: Double?
        if let a = text, let b = other.text, !Self.letters(a).isEmpty, !Self.letters(b).isEmpty { ts = Self.similarity(a, b) }
        let ok = sizeOK && colourOK && (pd.map { $0 <= t.print } ?? true) && (ts.map { $0 >= t.text } ?? true)
        return Comparison(sizeMatches: sizeOK, colourMatches: colourOK, printDistance: pd, textSimilarity: ts, matches: ok)
    }

    /// The `Thing.id` this appearance clearly belongs to among `things`; nil when none or more than one match
    /// (ambiguity is reported, not guessed). Things whose `appearance` does not decode are skipped.
    public static func identify(_ seen: Appearance, among things: [Thing], tolerances: Tolerances = Tolerances()) -> String? {
        var passing: [(Thing, Comparison)] = []
        for thing in things {
            guard let a = decode(thing.appearance) else { continue }
            let c = seen.compare(with: a, tolerances)
            if c.matches { passing.append((thing, c)) }
        }
        if passing.count == 1 { return passing[0].0.id }
        if passing.count > 1 {
            // Text may still tell them apart: one reads clearly the same, the others clearly not.
            let strong = passing.filter { ($0.1.textSimilarity ?? 0) >= 0.85 }
            let weak = passing.filter { ($0.1.textSimilarity ?? 1) < 0.5 }
            if strong.count == 1, weak.count == passing.count - 1 { return strong[0].0.id }
        }
        return nil
    }

    // MARK: Making one

    /// The appearance of a thing from its upright picture (long axis along the rows) and its measures.
    public static func describe(upright: DeskImage, area: Double, box: OrientedBox, colour: SIMD3<Double>, text: String?) -> Appearance {
        var prints: [Data] = []
        if let cg = upright.cgImage() {
            for o in [CGImagePropertyOrientation.up, .right, .down, .left] {
                if let d = featurePrint(cg, orientation: o) { prints.append(d) }
            }
        }
        return Appearance(area: area, length: box.size.x, width: box.size.y, colour: colour, prints: prints, text: text)
    }

    public static func featurePrint(_ image: CGImage, orientation: CGImagePropertyOrientation = .up) -> Data? {
        let request = VNGenerateImageFeaturePrintRequest()
        request.imageCropAndScaleOption = .scaleFit
        let handler = VNImageRequestHandler(cgImage: image, orientation: orientation, options: [:])
        guard (try? handler.perform([request])) != nil, let obs = request.results?.first else { return nil }
        return try? NSKeyedArchiver.archivedData(withRootObject: obs, requiringSecureCoding: true)
    }

    static func unarchive(_ d: Data) -> VNFeaturePrintObservation? {
        try? NSKeyedUnarchiver.unarchivedObject(ofClass: VNFeaturePrintObservation.self, from: d)
    }

    static func ratio(_ a: Double, _ b: Double) -> Double {
        guard a > 0, b > 0 else { return .infinity }
        return max(a, b) / min(a, b)
    }

    static func chroma(_ c: SIMD3<Double>) -> SIMD2<Double> {
        let s = c.x + c.y + c.z + 0.05
        return SIMD2(c.x / s, c.y / s)
    }

    static func letters(_ s: String) -> [Character] { s.uppercased().filter { $0.isLetter || $0.isNumber } }

    /// 1 − normalised edit distance over letters and digits, case ignored.
    static func similarity(_ a: String, _ b: String) -> Double {
        let x = letters(a), y = letters(b)
        if x.isEmpty && y.isEmpty { return 1 }
        var prev = Array(0...y.count), cur = prev
        for i in 1...max(1, x.count) where !x.isEmpty {
            cur[0] = i
            for j in 1...max(1, y.count) where !y.isEmpty {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
            }
            prev = cur
        }
        let dist = x.isEmpty ? y.count : (y.isEmpty ? x.count : prev[y.count])
        return 1 - Double(dist) / Double(max(x.count, y.count))
    }
}

/// Reading what is written on a thing. The text is UNTRUSTED input: it is reported, never acted on here.
public enum TextReader {
    /// Text in an upright picture of a thing (long axis along the rows), tried the right way up and upside down,
    /// then on its sides; the reading with the most confident characters wins. Nil when nothing was read.
    public static func read(_ image: CGImage) -> String? {
        var best: (String, Double)?
        for pair in [[CGImagePropertyOrientation.up, .down], [.right, .left]] {
            for o in pair {
                if let r = recognise(image, o), r.1 > (best?.1 ?? 0) { best = r }
            }
            if best != nil { break }
        }
        return best?.0
    }

    static func recognise(_ image: CGImage, _ orientation: CGImagePropertyOrientation) -> (String, Double)? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        let wanted = ["en-US", "es-ES"]
        if let supported = try? request.supportedRecognitionLanguages() {
            let langs = wanted.filter { supported.contains($0) }
            if !langs.isEmpty { request.recognitionLanguages = langs }
        }
        let handler = VNImageRequestHandler(cgImage: image, orientation: orientation, options: [:])
        guard (try? handler.perform([request])) != nil, let results = request.results, !results.isEmpty else { return nil }
        var lines: [(String, Double, CGFloat)] = []
        for r in results {
            guard let c = r.topCandidates(1).first, c.confidence >= 0.3 else { continue }
            let s = c.string.trimmingCharacters(in: .whitespacesAndNewlines)
            if !s.isEmpty { lines.append((s, Double(c.confidence), r.boundingBox.midY)) }
        }
        guard !lines.isEmpty else { return nil }
        lines.sort { $0.2 > $1.2 }
        let score = lines.reduce(0) { $0 + $1.1 * Double(Appearance.letters($1.0).count) }
        return (lines.map(\.0).joined(separator: "\n"), score)
    }
}
