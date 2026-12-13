import XCTest
import simd
@testable import ACSurface

final class DeskAreaTests: XCTestCase {
    func testWorkspaceKeepsAnOptionalDeskArea() throws {
        let legacy = try Workspace(name: "Desk").encoded()
        let original = try XCTUnwrap(Workspace.decode(legacy))
        XCTAssertFalse(String(decoding: legacy, as: UTF8.self).contains("deskArea"))
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: legacy) as? [String: Any])
        json["deskArea"] = ["lo": [-0.22, -0.63], "hi": [0.28, -0.32]]
        let saved = try XCTUnwrap(Workspace.decode(JSONSerialization.data(withJSONObject: json)))
        XCTAssertNil(original.deskArea)
        XCTAssertEqual(saved.deskArea, DeskArea(lo: SIMD2(-0.22, -0.63), hi: SIMD2(0.28, -0.32)))
        XCTAssertNotEqual(original, saved)
        XCTAssertEqual(try Workspace.decode(saved.encoded()), saved)
    }

    func testFitTakesTheNearSideAndCentresAcrossTheSeat() throws {
        let full = DeskArea(lo: SIMD2(-0.55, -0.90), hi: SIMD2(0.55, -0.09))
        let area = try XCTUnwrap(DeskCoverage(visible: full.corners)).fitted()
        XCTAssertEqual(area.lo.x, -0.30, accuracy: 1e-8)
        XCTAssertEqual(area.lo.y, -0.90, accuracy: 1e-8)
        XCTAssertEqual(area.hi.x, 0.30, accuracy: 1e-8)
        XCTAssertEqual(area.hi.y, -0.50, accuracy: 1e-8)
    }

    func testTrueMaximumInATrapezoidAndTurnedSquare() throws {
        // Width at the near edge is 0.1 + y. Area is (0.1 + y) * (0.5 - y).
        let trapezoid = try XCTUnwrap(DeskCoverage(visible: [
            SIMD2(-0.05, 0), SIMD2(0.05, 0), SIMD2(0.3, 0.5), SIMD2(-0.3, 0.5)
        ]))
        let area = trapezoid.fitted()
        XCTAssertTrue(trapezoid.contains(area))
        XCTAssertEqual(area.lo.y, 0.2, accuracy: 1e-6)
        XCTAssertEqual(area.size.x, 0.3, accuracy: 1e-6)
        XCTAssertEqual(area.size.y, 0.3, accuracy: 1e-6)

        let diamond = try XCTUnwrap(DeskCoverage(visible: [SIMD2(0, -0.25), SIMD2(0.25, 0), SIMD2(0, 0.25), SIMD2(-0.25, 0)]))
        let square = diamond.fitted()
        XCTAssertTrue(diamond.contains(square))
        XCTAssertEqual(square.size.x, 0.25, accuracy: 1e-6)
        XCTAssertEqual(square.size.y, 0.25, accuracy: 1e-6)
        XCTAssertNil(DeskCoverage(visible: [.zero, SIMD2(1, 1), SIMD2(2, 2)]))
    }

    func testAllSeatsKeepEveryCornerInsideThePreviewEvenAtTheHorizon() throws {
        for angle in [50.0, 23.0] {
            let down = angle * .pi / 180
            let forward = SIMD3(0.0, -sin(down), -cos(down)), right = SIMD3(1.0, 0, 0)
            let camera = simd_double4x4(columns: (SIMD4(right, 0), SIMD4(simd_cross(right, forward), 0),
                                                 SIMD4(-forward, 0), SIMD4(0, 0.30, 0, 1)))
            let view = SurfaceView(focal: SIMD2(700, 700), centre: SIMD2(480, 360), size: SIMD2(960, 720),
                                   worldFromCamera: camera, plane: SIMD4(0, 1, 0, 0))
            for seat in 0..<4 {
                let frame = try XCTUnwrap(DeskFrame.under(view, quarterTurns: seat))
                let (lo, hi) = try XCTUnwrap(frame.extent(seenBy: view))
                let coverage = try XCTUnwrap(DeskCoverage(bounds: DeskArea(lo: lo, hi: hi),
                                                      pictureFromDesk: frame.pictureFromDesk(view), pixels: view.size))
                let crop = coverage.fitted()
                XCTAssertTrue(crop.usable && coverage.contains(crop))
                XCTAssertGreaterThan(crop.size.x * crop.size.y, 0.10)
                XCTAssertLessThanOrEqual(crop.size.x, 0.600001)
                XCTAssertLessThanOrEqual(crop.size.y, 0.400001)
                for p in crop.corners {
                    let pixel = try XCTUnwrap(view.picture(of: frame.world(p))) * view.size
                    XCTAssertGreaterThanOrEqual(simd_reduce_min(pixel), 0.999)
                    XCTAssertGreaterThanOrEqual(simd_reduce_min(view.size - pixel), 0.999)
                }
            }
        }
    }

    func testMovingACropPreservesSizeAndSlidesAlongTheCameraBoundary() throws {
        let camera = try XCTUnwrap(DeskCoverage(visible: [SIMD2(-0.2, 0), SIMD2(0.2, 0), SIMD2(0.4, 0.4), SIMD2(-0.4, 0.4)]))
        let start = DeskArea(lo: SIMD2(-0.12, 0.1), hi: SIMD2(0.12, 0.3))
        let free = camera.translated(start, by: SIMD2(-0.04, 0.03))
        XCTAssertEqual(free.lo.x, -0.16, accuracy: 1e-9)
        XCTAssertEqual(free.hi.y, 0.33, accuracy: 1e-9)
        let slide = camera.translated(start, by: SIMD2(0.23, 0))
        XCTAssertEqual(slide.hi.x, 0.27, accuracy: 1e-9)
        XCTAssertEqual(slide.lo.y, 0.14, accuracy: 1e-9)
        let corner = camera.translated(start, by: SIMD2(-1, 1))
        XCTAssertEqual(corner.lo.x, -0.3, accuracy: 1e-9)
        XCTAssertEqual(corner.hi.y, 0.4, accuracy: 1e-9)
        for area in [free, slide, corner] {
            XCTAssertTrue(camera.contains(area))
            XCTAssertLessThan(simd_distance(start.size, area.size), 1e-9)
        }
        XCTAssertEqual(camera.translated(start, by: SIMD2(.nan, 1)), start)
    }

    func testDraggingAnEdgeOrCornerKeepsTheAnchorAndStopsAtThePicture() throws {
        let camera = try XCTUnwrap(DeskCoverage(visible: [SIMD2(-0.2, 0), SIMD2(0.2, 0), SIMD2(0.4, 0.4), SIMD2(-0.4, 0.4)]))
        let crop = DeskArea(lo: SIMD2(-0.12, 0.1), hi: SIMD2(0.12, 0.3))
        let wider = camera.resized(crop, side: SIMD2(1, 0), by: SIMD2(0.8, 0.7))
        XCTAssertTrue(camera.contains(wider))
        XCTAssertEqual(wider.lo, crop.lo)
        XCTAssertEqual(wider.hi.x, 0.25, accuracy: 1e-8)
        XCTAssertEqual(wider.hi.y, crop.hi.y)
        let smaller = camera.resized(crop, side: SIMD2(-1, 1), by: SIMD2(0.04, -0.5))
        XCTAssertEqual(smaller.lo.x, -0.08, accuracy: 1e-9)
        XCTAssertEqual(smaller.lo.y, crop.lo.y)
        XCTAssertEqual(smaller.hi.x, crop.hi.x)
        XCTAssertEqual(smaller.size.y, 0.12, accuracy: 1e-9)
    }
}
