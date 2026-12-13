import XCTest
import simd
@testable import ACSurface

final class DeskFootprintTests: XCTestCase {
    func testControlsComeToTheNearSideFromAllFourSeats() throws {
        let forward = SIMD3(0.0, -sin(0.75), -cos(0.75))
        let right = SIMD3(1.0, 0, 0)
        let camera = simd_double4x4(columns: (SIMD4(right, 0), SIMD4(simd_cross(right, forward), 0),
                                             SIMD4(-forward, 0), SIMD4(0, 0.31, 0, 1)))
        let view = SurfaceView(focal: SIMD2(1400, 1400), centre: SIMD2(960, 720), size: SIMD2(1920, 1440),
                               worldFromCamera: camera, plane: SIMD4(0, 1, 0, 0))
        for seat in 0..<4 {
            let frame = try XCTUnwrap(DeskFrame.under(view, quarterTurns: seat))
            let (lo, hi) = try XCTUnwrap(frame.extent(seenBy: view))
            let footprint = DeskFootprint(lo: lo, hi: hi)
            // Stage spans 30 by 29 cm, all on the positive y side of the phone.
            let stage = Shape.rect(centre: SIMD2(0, 0.275), size: SIMD2(0.30, 0.29), angle: 0)
            let moved = try XCTUnwrap(footprint.bring([stage]).get().first)
            XCTAssertTrue(footprint.contains(moved))
            XCTAssertEqual(moved.area, stage.area, accuracy: 1e-10)
            XCTAssertEqual(moved.centre.x, (lo.x + hi.x) / 2, accuracy: 1e-10)
            XCTAssertLessThan(moved.centre.y, (lo.y + hi.y) / 2)
            XCTAssertGreaterThan(moved.centre.y - 0.145, lo.y + 0.02)
            if seat == 2 { XCTAssertFalse(footprint.contains(stage)) }
        }
    }

    func testUniformFitPreservesTurnAndSpacingDownToSeventyPercent() throws {
        // These three controls span exactly one metre, including the turned rectangle.
        let layout: [Shape] = [.circle(centre: SIMD2(0.1, 0), radius: 0.1),
                               .polygon([SIMD2(0.4, 0), SIMD2(0.5, 0.1), SIMD2(0.6, 0)]),
                               .rect(centre: SIMD2(0.9, 0), size: SIMD2(0.1, 0.2), angle: .pi / 2)]
        for scale in [0.85, 0.70] {
            let desk = DeskFootprint(lo: .zero, hi: SIMD2(scale + 0.04, 0.5))
            let result = try desk.bring(layout).get()
            XCTAssertEqual(result.count, 3)
            XCTAssertTrue(result.allSatisfy(desk.contains))
            XCTAssertEqual(result[2].centre.x - result[0].centre.x, 0.8 * scale, accuracy: 1e-9)
            for (before, after) in zip(layout, result) {
                XCTAssertEqual(after.area, before.area * scale * scale, accuracy: 1e-9)
            }
            guard case .rect(_, _, let angle) = result[2] else { return XCTFail("Lost the rectangle") }
            XCTAssertEqual(angle, .pi / 2)
        }
        let narrow = DeskFootprint(lo: .zero, hi: SIMD2(0.739, 0.5))
        guard case .failure(let reason) = narrow.bring(layout) else { return XCTFail("Below 70%") }
        XCTAssertTrue(reason.localizedDescription.contains("70%"))
    }

    func testSlopingPictureEdgesAndPartialVisibility() throws {
        let desk = DeskFootprint(lo: .zero, hi: SIMD2(1, 1), visible: [
            SIMD2(0.45, 0), SIMD2(0.55, 0), SIMD2(0, 1), SIMD2(1, 1), SIMD2(0.5, 0.5)
        ])
        let region = Shape.rect(centre: SIMD2(0.5, 0.15), size: SIMD2(0.3, 0.2), angle: 0)
        XCTAssertFalse(desk.contains(region))
        XCTAssertFalse(desk.contains(.circle(centre: SIMD2(0.5, 0.1), radius: 0.09)))
        let moved = try XCTUnwrap(desk.bring([region]).get().first)
        XCTAssertTrue(desk.contains(moved))
        XCTAssertEqual(moved.area, region.area, accuracy: 1e-9)
        XCTAssertLessThan(moved.centre.y, 0.5)
    }
}
