import XCTest
import simd
import ACSurface
@testable import ACSurfaceVision

final class DeskOrientationTests: XCTestCase {
    private func edge(_ degrees: Double) -> DeskImage {
        var image = DeskImage(width: 280, height: 220, lo: SIMD2(-0.28, -0.22), metresPerPixel: 0.002)
        let a = degrees * .pi / 180
        for y in 0..<image.height {
            for x in 0..<image.width {
                let p = image.centre(ofPixel: x, y)
                image.green[y * image.width + x] = simd_dot(p, SIMD2(-sin(a), cos(a))) > 0.017 ? 0.85 : 0.25
            }
        }
        return image
    }

    func testRecoverDiagonalEdgesInDeskCoordinates() throws {
        for degrees in [-84.0, -43, -31, -18, 0, 14, 27, 46, 70, 90] {
            let radians = try XCTUnwrap(edge(degrees).deskEdgeAngle(), "edge at \(degrees)°")
            XCTAssertEqual((radians * 180 / .pi - degrees).remainder(dividingBy: 90), 0, accuracy: 2.5, "edge at \(degrees)°")
        }
    }

    func testNoEdgesFromBlackPaddingOrBlankDesk() {
        var desk = edge(26)
        desk.visible = desk.green.map { $0 > 0.5 }
        XCTAssertNil(desk.deskEdgeAngle())
        XCTAssertNil(DeskImage(width: 200, height: 200, lo: .zero, metresPerPixel: 0.002).deskEdgeAngle())
    }

    func testTrimOnlyAnEdgeAcrossTheNearPartOfThePicture() throws {
        let area = DeskArea(lo: SIMD2(-0.25, -0.04), hi: SIMD2(0.25, 0.18))
        XCTAssertEqual(try XCTUnwrap(edge(0).frontEdge(in: area)), 0.017, accuracy: 0.008)
        XCTAssertNil(edge(30).frontEdge(in: area))
        XCTAssertNil(edge(0).frontEdge(in: DeskArea(lo: SIMD2(-0.25, -0.2), hi: SIMD2(0.25, 0.18))))
    }
}
