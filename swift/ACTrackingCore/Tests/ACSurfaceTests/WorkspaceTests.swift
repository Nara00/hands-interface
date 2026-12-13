import XCTest
import simd
@testable import ACSurface

final class WorkspaceTests: XCTestCase {
    func testShapesContainAndTurnWithTheirThing() {
        let r = Shape.rect(centre: SIMD2(0.1, 0.2), size: SIMD2(0.10, 0.06), angle: 0)
        XCTAssertTrue(r.contains(SIMD2(0.14, 0.22)))
        XCTAssertFalse(r.contains(SIMD2(0.16, 0.22)))
        XCTAssertEqual(r.unit(SIMD2(0.05, 0.17))!.x, 0, accuracy: 1e-9)
        XCTAssertEqual(r.unit(SIMD2(0.15, 0.23))!.y, 1, accuracy: 1e-9)
        // a quarter turn about its own centre: what was 4 cm to the right is now 4 cm away
        let t = r.moved(by: .zero, turnedBy: .pi / 2, about: SIMD2(0.1, 0.2))
        XCTAssertTrue(t.contains(SIMD2(0.1, 0.24)))
        XCTAssertFalse(t.contains(SIMD2(0.14, 0.2)))
        XCTAssertTrue(Shape.circle(centre: .zero, radius: 0.03).contains(SIMD2(0.02, 0.02)))
        let tri = Shape.polygon([SIMD2(0, 0), SIMD2(0.1, 0), SIMD2(0, 0.1)])
        XCTAssertTrue(tri.contains(SIMD2(0.02, 0.02)))
        XCTAssertFalse(tri.contains(SIMD2(0.08, 0.08)))
    }

    func testDuplicateMappingIDsAreRejected() throws {
        let tap = Trigger.tap(count: 1, fingers: 1)
        let file = try Workspace(name: "Desk", mappings: [
            Mapping(id: "same", target: "a", trigger: tap, action: .media(.playPause)),
            Mapping(id: "same", target: "b", trigger: tap, action: .key(KeyStroke(key: 49)))
        ]).encoded()
        XCTAssertThrowsError(try Workspace.decode(file))
        XCTAssertThrowsError(try JSONDecoder().decode(Workspace.self, from: file))
    }

    func testAWorkspaceSurvivesItsFile() throws {
        let pad = Region(id: "pad", name: "Trackpad", kind: .trackpad, shape: .rect(centre: SIMD2(0, 0.1), size: SIMD2(0.14, 0.09), angle: 0))
        let cap = Thing(id: "cap", name: "Bottle cap", text: nil, homeCentre: SIMD2(0.2, 0.1))
        let w = Workspace(name: "Desk", regions: [pad], things: [cap], mappings: [
            Mapping(target: "pad", trigger: .swipe(.up, fingers: 3), action: .system(.missionControl)),
            Mapping(target: "cap", trigger: .turn, drives: .volume),
            Mapping(target: Workspace.everywhere, trigger: .knock(count: 2), conditions: Condition(app: "com.apple.Music"), action: .media(.next)),
            Mapping(target: "pad", trigger: .tap(count: 2, fingers: 2), action: .shell("say hello"), isAuthorized: false),
        ])
        let back = try Workspace.decode(try w.encoded())
        XCTAssertEqual(back, w)
        XCTAssertTrue(Action.shell("x").needsAuthorization)
        XCTAssertFalse(Action.media(.next).needsAuthorization)
    }
}
