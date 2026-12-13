import ACSurface
import XCTest

final class DeskSetupInputTests: XCTestCase {
    func testGridUsesSameSeatsAndGaps() {
        for size in [SIMD2(0.75, 0.32), SIMD2(0.39, 0.88)] {
            let desk = DeskArea(lo: -size / 2, hi: size / 2)
            for n in 1...6 {
                let cells = DeskSetupGrid.cells(count: n, in: desk)
                XCTAssertEqual(cells.count, n)
                for (i, cell) in cells.enumerated() {
                    XCTAssertEqual(DeskSetupGrid.hit((cell.lo + cell.hi) / 2, cells: cells), i)
                    XCTAssertTrue(cell.usable)
                }
                if n > 3 { XCTAssertGreaterThan(cells.first!.lo.y, cells.last!.hi.y) }
                XCTAssertNil(DeskSetupGrid.hit(desk.lo, cells: cells))
            }
        }
    }

    func testOneChoicePerPressEvenAcrossTrackingBlink() {
        var press = DeskSetupPress()
        let finger = SurfaceTouch(id: 1, at: SIMD2(0.02, 0.13))
        XCTAssertNil(press.update([finger], time: 0))
        XCTAssertNil(press.update([], time: 0.1))
        XCTAssertNil(press.update([], time: 0.22))
        XCTAssertNil(press.update([finger], time: 0.3))
        XCTAssertEqual(press.update([finger], time: 0.5), finger.at)
        XCTAssertNil(press.update([], time: 0.55))
        XCTAssertNil(press.update([finger], time: 0.59))
        XCTAssertNil(press.update([finger], time: 1))
        XCTAssertTrue(press.waitingForLift)
    }

    func testOnlyOneSteadyHandOpensSetup() {
        var hold = DeskSetupHold()
        var tips = [Finger.index, .middle, .ring, .little].enumerated().map {
            SurfaceTouch(id: $0.offset, finger: $0.element, at: SIMD2(Double($0.offset) * 0.02, 0.2))
        }
        tips[0].hand = 1
        for i in 0...15 { XCTAssertFalse(hold.update(tips, time: Double(i) / 10)) }
        tips[0].hand = 0
        for i in 16...27 { XCTAssertFalse(hold.update(tips, time: Double(i) / 10)) }
        XCTAssertTrue(hold.update(tips, time: 2.8))
    }
}
