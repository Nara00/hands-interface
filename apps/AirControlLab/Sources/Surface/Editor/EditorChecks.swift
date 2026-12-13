// The workspace editor's pure parts, checked without a window: metres to points and back, handles and what
// dragging them does to a turned rectangle, snapping, the words for every trigger, action and drive, the
// triggers each kind of target offers, and that changing an authorised action's text takes its yes away.
import ACSurface
import ACSurfaceVision
import CoreGraphics
import Foundation
import simd
import struct SwiftUI.Path

enum EditorChecks {
    @MainActor static func run() -> [String: Any] {
        var out: [String: Any] = [:]
        var ok = true
        func check(_ name: String, _ pass: Bool, _ seen: Any = "") { out[name] = ["pass": pass, "seen": "\(seen)"]; ok = ok && pass }
        func near(_ a: Double, _ b: Double, _ eps: Double = 1e-9) -> Bool { abs(a - b) <= eps }
        func near(_ a: EditorPoint, _ b: EditorPoint, _ eps: Double = 1e-9) -> Bool { simd_length(a - b) <= eps }
        func f(_ v: Double) -> String { String(format: "%.4f", v) }

        // The phone's link in words: never sent, sending, stopped (with how long), sending again.
        do {
            var link = PhoneLink()
            link.see(receiving: false, now: 10)
            let never = link.words(now: 50)
            link.see(receiving: true, now: 60)
            let sending = link.stoppedAt == nil
            link.see(receiving: false, now: 100)
            let stopped = link.words(now: 140), later = link.words(now: 100 + 300)
            link.see(receiving: true, now: 500)
            check("aPhoneThatStoppedSaysSoAndForHowLong", never.head == "Waiting for iPhone" && sending
                  && stopped.head == "iPhone stopped sending" && stopped.advice.hasPrefix("Nothing for 40 s")
                  && later.advice.hasPrefix("Nothing for 5 min") && link.stoppedAt == nil, "\(never) \(stopped) \(later)")
        }

        // What the desk sees of its objects, in words: seen with its angle (clockwise positive), under a hand,
        // without a direction, lost among look-alikes, not there; and the things nobody named.
        do {
            let cup = Thing(name: "Cup 1"), card = Thing(name: "Card"), lid = Thing(name: "Lid"), gone = Thing(name: "Gone")
            func object(_ id: Int, _ identity: String?, angle: Double? = 0, covered: Bool = false) -> SurfaceObject {
                var o = SurfaceObject(id: id, identity: identity, outline: [], centre: .zero, angle: angle, isCovered: covered)
                o.isSettled = true; o.hasAppearance = true
                return o
            }
            var twin = object(5, nil), other = object(6, nil), fresh = object(7, nil)
            twin.isAmbiguous = true; other.isAmbiguous = true; fresh.isSettled = false
            let seen = [object(1, cup.id, angle: -0.6109), object(2, card.id, covered: true), object(3, lid.id, angle: nil), object(4, nil), fresh]
            let lines = ObjectSight.lines(objects: seen, things: [cup, card, lid, gone])
            let alike = ObjectSight.lines(objects: [twin, other], things: [cup])
            check("objectsSeenInWords", lines.map(\.state) == ["seen, 35°", "under a hand", "seen, no direction: a turn cannot be read", "not seen"]
                  && lines.map(\.ok) == [true, true, false, false]
                  && alike == [ObjectSight.Line(name: "Cup 1", state: "one of 2 look-alikes: cannot tell which", ok: false)]
                  && ObjectSight.strangers(objects: seen) == "1 thing you can add, 1 still being looked at"
                  && ObjectSight.strangers(objects: [twin, other]) == "2 things you can add", lines.map(\.state))
        }

        // A place marked for objects: what lies outside it is not shown, offered or counted; a control already
        // named counts anywhere; with no place marked, or the area deleted, the whole desk counts again.
        do {
            let desk = SurfaceModel(defaults: nil)
            let named = SurfaceObject(id: 1, identity: "cup", outline: [], centre: SIMD2(0.5, 0.5))
            let inside = SurfaceObject(id: 2, outline: [], centre: SIMD2(0.01, 0.31)), outside = SurfaceObject(id: 3, outline: [], centre: SIMD2(0.5, 0.31))
            func shown() -> [Int] {
                desk.show(frame: SurfaceFrame(time: 1, objects: [named, inside, outside]), regionsNow: [:])
                return desk.mapObjects.map(\.id)
            }
            let whole = shown()
            let id = desk.editorMarkObjectZone() ?? ""
            desk.editorSetShape(region: id, display: .rect(centre: SIMD2(0, 0.3), size: SIMD2(0.2, 0.2), angle: 0), pose: nil)
            let marked = shown(), again = desk.editorMarkObjectZone()
            let file = (try? desk.workspace.encoded()).flatMap { try? Workspace.decode($0) }
            desk.editorDeleteRegion(id)
            check("objectsCountOnlyInTheMarkedPlace", whole == [1, 2, 3] && marked == [1, 2] && again == id && desk.workspace.regions.isEmpty
                  && file?.objectZone == id && shown() == [1, 2, 3], marked)
        }

        // "When turned" on a seen object's card: one choice gives the object the app's name, the Turn rule and
        // the pair of rules that binds it to the app; an object without a direction is left alone.
        do {
            let desk = SurfaceModel(defaults: nil)
            desk.appearanceOf = { Data([UInt8($0)]) }
            var lid = SurfaceObject(id: 1, outline: [], centre: .zero, angle: 0), disc = SurfaceObject(id: 2, outline: [], centre: .zero)
            lid.hasAppearance = true; disc.hasAppearance = true
            desk.show(frame: SurfaceFrame(time: 1, objects: [lid, disc]), regionsNow: [:])
            let none = desk.editorMakeDial(objectID: 2, .apps)
            let made = desk.editorMakeDial(objectID: 1, .windows(app: "com.google.Chrome", name: "Chrome"))
            let rules = desk.workspace.mappings.filter { $0.target == made?.id && $0.trigger == .turn }
            check("oneChoiceMakesAnObjectAnAppsDial", none == nil && desk.workspace.things.map(\.name) == ["Chrome"]
                  && rules.map(\.conditions.app) == ["com.google.Chrome", nil]
                  && rules.first?.drives == .objectSteps(ObjectSteps(.windows, trigger: .turn))
                  && rules.last?.action == .launch(bundleID: "com.google.Chrome"), rules.map(\.title))
        }

        // Activity in plain words: "shown only" is spelt out, anything else is left alone, and the empty bar
        // says where a gesture will show.
        check("activitySaysWhenAGestureWasNotSent", DeskActivityBar.plain("shown only").contains("not sent")
              && DeskActivityBar.plain("Accessibility is off") == "Accessibility is off" && DeskActivityBar.plain("").isEmpty
              && DeskActivityBar.waiting(armed: false).contains("nothing is sent") && !DeskActivityBar.waiting(armed: true).contains("off"))

        // "Next window" is the Mac's own shortcut: a Spanish keyboard's (key 39), the US one without the
        // setting, Shift added for the window before. (That a button offers both: the inspector's own check.)
        do {
            let spanish: [String: Any] = ["27": ["enabled": true, "value": ["parameters": [65535, 39, 1_048_576], "type": "standard"]]]
            check("nextWindowIsThisMacsOwnShortcut",
                  EditorKeys.nextWindow(settings: spanish) == KeyStroke(key: 39, modifiers: [.command])
                  && EditorKeys.nextWindow(back: true, settings: spanish) == KeyStroke(key: 39, modifiers: [.command, .shift])
                  && EditorKeys.nextWindow(settings: [:]) == KeyStroke(key: 50, modifiers: [.command]),
                  EditorKeys.nextWindow(settings: spanish).title)
        }

        // metres <-> points, both ways, for several extents and views
        let extents: [(EditorPoint, EditorPoint)] = [(EditorPoint(-0.30, 0), EditorPoint(0.30, 0.45)), (EditorPoint(0, 0), EditorPoint(1.2, 0.3)),
                                                 (EditorPoint(-0.1, -0.2), EditorPoint(0.1, 0.6))]
        let sizes = [CGSize(width: 900, height: 600), CGSize(width: 400, height: 900), CGSize(width: 1280, height: 300)]
        var worst = 0.0, aspectWorst = 0.0, upOK = true, fitOK = true
        for (lo, hi) in extents {
            for s in sizes {
                let m = EditorDeskMapper(lo: lo, hi: hi, size: s, inset: 20)
                for u in stride(from: 0.0, through: 1.0, by: 0.25) {
                    for v in stride(from: 0.0, through: 1.0, by: 0.25) {
                        let p = lo + (hi - lo) * EditorPoint(u, v)
                        worst = max(worst, simd_length(m.desk(m.view(p)) - p))
                        let q = CGPoint(x: 20 + Double(s.width - 40) * u, y: 20 + Double(s.height - 40) * v)
                        let back = m.view(m.desk(q))
                        worst = max(worst, hypot(Double(back.x - q.x), Double(back.y - q.y)) / m.scale)
                    }
                }
                let a = Double(m.rect.width / m.rect.height), want = (hi.x - lo.x) / (hi.y - lo.y)
                aspectWorst = max(aspectWorst, abs(a / want - 1))
                // y away from the person is up the screen; the near-left corner is at the rect's bottom-left
                let nearLeft = m.view(lo), farRight = m.view(hi)
                upOK = upOK && farRight.y < nearLeft.y && farRight.x > nearLeft.x
                    && abs(nearLeft.x - m.rect.minX) < 1e-6 && abs(nearLeft.y - m.rect.maxY) < 1e-6
                // fills one side of the space it was given and is centred in the other
                fitOK = fitOK && m.rect.minX >= 20 - 1e-6 && m.rect.maxX <= s.width - 20 + 1e-6 && m.rect.minY >= 20 - 1e-6 && m.rect.maxY <= s.height - 20 + 1e-6
                    && (abs(m.rect.width - (s.width - 40)) < 1e-6 || abs(m.rect.height - (s.height - 40)) < 1e-6)
                    && abs(m.rect.midX - s.width / 2) < 1e-6 && abs(m.rect.midY - s.height / 2) < 1e-6
            }
        }
        check("metresToPointsAndBack", worst < 1e-9, "worst error \(worst) m over \(extents.count * sizes.count) mappings")
        check("aspectKeptAndYUp", aspectWorst < 1e-9 && upOK && fitOK, "aspect error \(aspectWorst), y up \(upOK), fit and centred \(fitOK)")

        do {
            let crop = DeskArea(lo: EditorPoint(-0.21, -0.75), hi: EditorPoint(0.29, -0.45))
            let full = EditorDeskMapper(lo: EditorPoint(-0.55, -0.9), hi: EditorPoint(0.55, -0.09), size: sizes[0])
            let box = full.viewRect(crop)
            let radius = AirControls.minDiameter / 2
            check("cropEdgesAndCorners", full.areaSide(at: full.view(crop.lo), area: crop, radius: radius) == SIMD2(-1, -1)
                  && full.areaSide(at: CGPoint(x: box.midX, y: box.minY - 22), area: crop, radius: radius) == SIMD2(0, 1)
                  && full.areaSide(at: CGPoint(x: box.midX, y: box.midY), area: crop, radius: radius) == .zero
                  && full.areaSide(at: CGPoint(x: box.maxX + radius + 1, y: box.midY), area: crop, radius: radius) == nil)
            let map = EditorDeskMapper(lo: crop.lo, hi: crop.hi, size: sizes[0], inset: 30)
            func place(_ x: Double, _ y: Double) -> EditorPoint { map.desk(map.view(EditorPoint(x, y))) }
            let drawn = EditorGeometry.drawn(from: place(-0.102, -0.703), to: place(0.103, -0.598), circle: false, snapping: true)
            if let drawn {
                let moved = EditorGeometry.moved(drawn, by: place(0.023, -0.62) - place(0, -0.65), snapping: true)
                let resized = EditorGeometry.resized(moved, .side(1, 0), to: place(0.147, -0.62), snapping: true)
                check("croppedDeskKeepsCentimetreGrid", near(map.points(0.1), map.rect.width / 5)
                      && near(moved.centre, EditorPoint(0.02, -0.62)) && near(resized.area, 0.023))
            } else { check("croppedDeskKeepsCentimetreGrid", false) }
        }

        do {
            var desk = DeskImage(width: 200, height: 100, lo: .zero, metresPerPixel: 0.001)
            let block = DeskArea(lo: EditorPoint(0.03, 0.02), hi: EditorPoint(0.06, 0.07)).corners
            func clean(_ hands: [[EditorPoint]], _ previous: EditorDeskLayer?) -> EditorDeskLayer? {
                EditorDeskLayer.cleaned(desk, hands: hands, people: nil, fromDesk: matrix_identity_double3x3, previous: previous)
            }
            func pixel(_ layer: EditorDeskLayer?, _ x: Int, _ channel: Int) -> UInt8? {
                guard let image = layer?.image, let data = image.dataProvider?.data,
                      let bytes = CFDataGetBytePtr(data) else { return nil }
                return bytes[50 * image.bytesPerRow + 4 * x + channel]
            }
            let first = clean([block], nil)
            let clear = clean([], first)
            desk.red = [Float](repeating: 1, count: 200 * 100)
            let next = clean([block], clear)
            check("cleanPhotoKeepsBlackAndFadesOnlyUnknownPixels", pixel(first, 45, 3) == 0 && pixel(first, 150, 3) == 255
                  && pixel(next, 45, 3) == 255 && pixel(next, 45, 0) == 0 && pixel(next, 150, 0) == 255)
        }

        let outline = [EditorPoint(0, 0), EditorPoint(0, 0.05), EditorPoint(0.05, 0)]
        let unknown = SurfaceObject(id: 1, outline: outline, centre: .zero)
        var moving = SurfaceObject(id: 2, outline: outline, centre: .zero)
        moving.isSettled = false
        let covered = SurfaceObject(id: 3, outline: outline, centre: .zero, isCovered: true)
        var named = SurfaceObject(id: 4, identity: "card", outline: outline, centre: .zero, isCovered: true)
        named.isSettled = false
        func visible(_ show: Bool) -> [Int] {
            EditorDesk.visibleObjects([unknown, moving, covered, named], things: [Thing(id: "card", name: "Card")],
                                      showUnrecognised: show).map(\.id)
        }
        // A thing the size of a control is outlined without asking; clutter (here 3 cm and 30 cm across) only when asked.
        func sized(_ id: Int, _ metres: Double) -> SurfaceObject {
            SurfaceObject(id: id, outline: [.zero, SIMD2(metres, 0), SIMD2(metres, 0.01), SIMD2(0, 0.01)], centre: .zero)
        }
        let scene = [sized(7, 0.03), sized(8, 0.10), sized(9, 0.30)]
        func outlined(_ show: Bool) -> [Int] { EditorDesk.visibleObjects(scene, things: [], showUnrecognised: show).map(\.id) }
        // (the unknown card is 7 cm across: a control's size, so it is outlined without being asked for)
        check("onlySettledUnknowns", visible(false) == [4, 1] && visible(true) == [4, 1])
        check("clutterIsNotOfferedAsAControl", outlined(false) == [8] && outlined(true) == [7, 8, 9]
              && ObjectSight.strangers(objects: scene) == "1 thing you can add, 2 other things", outlined(false))

        var labels = EditorDeskLabels(bounds: CGRect(x: 0, y: 0, width: 200, height: 160))
        let point = CGPoint(x: 10, y: 10), pill = CGSize(width: 112, height: 38)
        let boxes = (0..<20).compactMap { labels.place(pill, near: point, unknown: $0 > 1) }
        check("crowdedLabelsStayApart", boxes.count == 2 && !boxes[0].intersects(boxes[1]) && boxes.allSatisfy { labels.bounds.contains($0) })

        do {
            var names = EditorDeskLabels(bounds: CGRect(x: 0, y: 0, width: 200, height: 160))
            let control = Path(CGRect(x: 40, y: -8, width: 50, height: 34))
            let size = CGSize(width: 42, height: 18)
            let first = names.inside(control, size: size)
            check("regionNameStaysInsideVisibleSlice", names.inside(control, size: pill) == nil
                  && first.map { names.bounds.contains($0) && control.boundingRect.contains($0) } == true
                  && names.inside(control, size: size) == nil)
        }

        do {
            let desk = SurfaceModel(defaults: nil)
            let undo = UndoManager()
            let button = Region(name: "Play", kind: .button, shape: .circle(centre: EditorPoint(0, 0.3), radius: 0.05))
            let bar = Region(name: "Volume", kind: .slider, shape: .rect(centre: EditorPoint(0, 0.2), size: EditorPoint(0.2, 0.05), angle: 0))
            let action = Mapping(target: button.id, trigger: .touchDown, action: .shell("echo check"))
            desk.workspace = Workspace(name: "Map", regions: [button, bar], mappings: [action], isLocked: true)
            desk.show(extent: EditorPoint(-0.55, -0.9), EditorPoint(0.55, -0.09))
            let crop = DeskArea(lo: EditorPoint(-0.08, -0.85), hi: EditorPoint(0.32, -0.51))
            desk.editorSetArea(crop)
            desk.editorBringControls(undoManager: undo)
            check("lockedLayoutStaysPut", !undo.canUndo && desk.workspace.regions == [button, bar] && desk.workspace.deskArea == nil)
            desk.workspace.isLocked = false
            desk.editorSetArea(crop)
            let start = desk.workspace
            undo.groupsByEvent = false
            undo.beginUndoGrouping()
            desk.editorBringControls(undoManager: undo)
            undo.endUndoGrouping()
            let moved = desk.workspace
            // Before the move both areas are outside the crop and the row names them; after it, none is.
            let lostBefore = { desk.workspace = start; return desk.editorOutOfView() }()
            desk.workspace = moved
            check("outOfViewNamesWhatTheButtonBringsBack", lostBefore == ["Play", "Volume"] && desk.editorOutOfView().isEmpty
                  && OutOfViewRow.message(lostBefore).hasPrefix("Play, Volume are outside")
                  && OutOfViewRow.message(["Trackpad"]).hasPrefix("Trackpad is outside"), lostBefore)
            check("bringUsesOnlyTheCrop", moved.regions.allSatisfy { desk.editorFootprint().contains($0.shape) }
                  && near(moved.regions[0].shape.centre.x, 0.12) && desk.workspace.deskArea == crop)
            check("moveOnlyChangesShapes", moved.regions.allSatisfy { $0.shape.centre.y < -0.5 }
                  && moved.mappings == start.mappings && !desk.mayRun(action).ok && undo.canUndo)
            undo.undo()
            let restored = desk.workspace == start
            undo.redo()
            check("moveUndoesAsOneEdit", restored && desk.workspace == moved)
        }

        do {
            let model = SurfaceModel(defaults: nil)
            let undo = UndoManager()
            undo.groupsByEvent = false
            let first = EditorPoint(-0.14, 0.12)
            let last = EditorPoint(0.08, 0.28)
            func point(_ p: EditorPoint?, down: Bool = true) {
                let touches = p.map { [SurfaceTouch(id: 8, at: $0, isDown: down)] } ?? []
                model.show(frame: SurfaceFrame(time: 1, touches: touches), regionsNow: [:])
            }
            model.isArmed = true
            model.startPlacing(.slider, circle: false, quick: .volume, twoCorners: true)
            point(first)
            point(last)
            let single = model.fingerPlacement?.anchor == first && model.confirmPlacement() == nil
            point(nil)
            point(first + EditorPoint(0.001, 0.04))
            let refused = model.fingerPlacement?.warning != nil && model.fingerPlacement?.spot == nil
            point(nil)
            point(last, down: false)
            let preview = model.fingerPlacement?.preview(model.frame.touches)
            point(last)
            let pinned = model.fingerPlacement?.shape
            check("cornerPlacementNeedsTwoDistinctLandings", single && refused && pinned == preview &&
                  !model.isArmed && model.workspace.regions.isEmpty && model.workspace.mappings.isEmpty)
            undo.beginUndoGrouping()
            let areaID = model.confirmPlacement(undoManager: undo)
            undo.endUndoGrouping()
            let result = model.workspace
            let action = result.mappings.first
            check("twoCornersSetExactSizeAndAction", areaID != nil && result.regions.count == 1 &&
                  result.regions.first?.shape == pinned && action?.target == areaID && action?.drives == .volume &&
                  near(pinned?.area ?? 0, 0.22 * 0.16) && !model.isArmed)
            undo.undo()
            let removed = model.workspace.regions.isEmpty && model.workspace.mappings.isEmpty
            undo.redo()
            check("undoRestoresAreaWithItsAction", removed && model.workspace == result)
            if let areaID {
                undo.beginUndoGrouping()
                model.editorDeleteRegion(areaID, undoManager: undo)
                undo.endUndoGrouping()
                let deleted = model.workspace.regions.isEmpty && model.workspace.mappings.isEmpty
                undo.undo()
                check("deleteAreaUndoesWithItsAction", deleted && model.workspace == result)
                model.startLayout(named: "Desk")
                model.workspace = result
                undo.redo()
                check("undoCannotCrossLayoutSessions", model.workspace == result)
            }
            let builtIns = QuickArea.allCases.allSatisfy { item in
                let desk = SurfaceModel(defaults: nil)
                let shape = ACSurface.Shape.circle(centre: first, radius: 0.03)
                let one = desk.editorPlace(item.kind, shape: shape, quick: item)
                let two = desk.editorPlace(item.kind, shape: shape, quick: item)
                let ids = desk.workspace.regions.map(\.id)
                let mappings = desk.workspace.mappings
                let names = Set(desk.workspace.regions.map(\.name))
                desk.workspace.isLocked = true
                let blocked = desk.editorPlace(item.kind, shape: shape, quick: item) == nil
                return blocked && one != nil && two != nil && one != two && names.count == 2 &&
                    mappings.map(\.target) == ids && mappings.allSatisfy { !$0.action.needsAuthorization }
            }
            check("quickAreasHaveUniqueNamesAndSafeMappings", builtIns)
            let camera = EditorDeskPhoto()
            let bounds = DeskArea(lo: EditorPoint(-0.6, -0.6), hi: EditorPoint(0.6, 0.6))
            let projection = simd_double3x3(columns: (SIMD3(800, 600, 0), SIMD3(600, -800, 0), SIMD3(480, 360, 1)))
            camera.checkCrop(in: bounds, projection: projection, pixels: EditorPoint(960, 720))
            let fitted = camera.area(for: nil)
            check("trackingOnlyCropHasNoBlindCorners", fitted.map { camera.visible?.contains($0) == true &&
                  $0.size.x <= 0.601 && $0.size.y <= 0.401 && $0.usable } == true && camera.live == nil)
        }

        // handles on a turned rectangle
        let m = EditorDeskMapper(lo: EditorPoint(-0.30, 0), hi: EditorPoint(0.30, 0.45), size: CGSize(width: 900, height: 700), inset: 30)
        let a30 = Double.pi / 6
        let rect = ACSurface.Shape.rect(centre: EditorPoint(0.05, 0.2), size: EditorPoint(0.12, 0.08), angle: a30)
        let hs = EditorGeometry.handles(rect, m)
        let hitsOwn = hs.allSatisfy { EditorGeometry.hit(rect, m, at: $0.1) == $0.0 }
        let body = EditorGeometry.hit(rect, m, at: m.view(EditorPoint(0.05, 0.2)))
        let outside = EditorGeometry.hit(rect, m, at: m.view(EditorPoint(-0.25, 0.4)))
        // the far-right corner is where the turned frame puts it
        let corner = hs.first { $0.0 == .side(1, 1) }?.1 ?? .zero
        let want = m.view(EditorPoint(0.05, 0.2) + EditorGeometry.rotate(EditorPoint(0.06, 0.04), a30))
        check("handlesOnATurnedRectangle", hs.count == 9 && hitsOwn && body == .body && outside == nil && hypot(corner.x - want.x, corner.y - want.y) < 1e-6,
              "\(hs.count) handles, each hits itself \(hitsOwn), centre \(String(describing: body)), outside \(String(describing: outside))")

        // resizing a turned rectangle by a corner: the opposite corner stays, the turn stays
        let farRight = EditorPoint(0.05, 0.2) + EditorGeometry.rotate(EditorPoint(0.06, 0.04), a30)
        let nearLeft = EditorPoint(0.05, 0.2) + EditorGeometry.rotate(EditorPoint(-0.06, -0.04), a30)
        let dragTo = farRight + EditorGeometry.rotate(EditorPoint(0.03, 0.02), a30)
        let r1 = EditorGeometry.resized(rect, .side(1, 1), to: dragTo, snapping: false)
        if case .rect(let c, let size, let a) = r1 {
            let stays = c + EditorGeometry.rotate(EditorPoint(-size.x / 2, -size.y / 2), a)
            check("resizeTurnedByCorner", near(stays, nearLeft, 1e-9) && near(size.x, 0.15) && near(size.y, 0.10) && near(a, a30),
                  "size \(f(size.x)) x \(f(size.y)), angle \(f(a)), anchor moved \(simd_length(stays - nearLeft))")
        } else { check("resizeTurnedByCorner", false, "not a rectangle") }
        // an edge changes one side only; past the opposite edge it stops at the minimum
        let rightMid = EditorPoint(0.05, 0.2) + EditorGeometry.rotate(EditorPoint(0.06, 0), a30)
        let r2 = EditorGeometry.resized(rect, .side(1, 0), to: rightMid + EditorGeometry.rotate(EditorPoint(0.02, 0.05), a30), snapping: false)
        let r3 = EditorGeometry.resized(rect, .side(-1, 0), to: rightMid + EditorGeometry.rotate(EditorPoint(0.2, 0), a30), snapping: false)
        if case .rect(let c2, let s2, _) = r2, case .rect(let c3, let s3, _) = r3 {
            let leftEdge = EditorPoint(0.05, 0.2) + EditorGeometry.rotate(EditorPoint(-0.06, 0), a30)
            let left2 = c2 + EditorGeometry.rotate(EditorPoint(-s2.x / 2, 0), a30)
            let right3 = c3 + EditorGeometry.rotate(EditorPoint(s3.x / 2, 0), a30)
            check("resizeByEdgeAndMinimum", near(s2.x, 0.14) && near(s2.y, 0.08) && near(left2, leftEdge) && near(s3.x, EditorGeometry.minSize) && near(right3, rightMid),
                  "edge: \(f(s2.x)) x \(f(s2.y)); past the far edge: width \(f(s3.x))")
        } else { check("resizeByEdgeAndMinimum", false, "not a rectangle") }
        // snapping rounds the sizes to the centimetre
        if case .rect(_, let s4, _) = EditorGeometry.resized(rect, .side(1, 1), to: farRight + EditorGeometry.rotate(EditorPoint(0.0137, 0.0061), a30), snapping: true) {
            check("resizeSnapsToCentimetres", near(s4.x, 0.13, 1e-9) && near(s4.y, 0.09, 1e-9), "\(f(s4.x)) x \(f(s4.y))")
        } else { check("resizeSnapsToCentimetres", false, "not a rectangle") }

        // turning: the far side faces the mouse; 15-degree steps unless Option
        let c0 = EditorPoint(0.05, 0.2)
        let t1 = EditorGeometry.turned(rect, to: c0 + EditorPoint(-0.1, 0), snapping: false)       // mouse to the left: a quarter turn
        let t2 = EditorGeometry.turned(rect, to: c0 + EditorGeometry.rotate(EditorPoint(0, 0.1), 0.40), snapping: true)  // 22.9 degrees -> 30
        let t3 = EditorGeometry.turned(rect, to: c0 + EditorGeometry.rotate(EditorPoint(0, 0.1), 0.40), snapping: false)
        var angles: [Double] = []
        for s in [t1, t2, t3] { if case .rect(_, _, let a) = s { angles.append(a) } }
        check("turnByHandle", angles.count == 3 && near(angles[0], .pi / 2, 1e-9) && near(angles[1], .pi / 6, 1e-9) && near(angles[2], 0.40, 1e-9),
              angles.map(f).joined(separator: " "))
        // the turning handle sits beyond the far edge, along the turned frame
        let rh = EditorGeometry.handles(rect, m).first { $0.0 == .rotate }?.1 ?? .zero
        let rhDesk = m.desk(rh) - c0
        let rhLocal = EditorGeometry.rotate(rhDesk, -a30)
        check("turnHandleAboveFarEdge", abs(rhLocal.x) < 1e-6 && rhLocal.y > 0.04, "local \(f(rhLocal.x)), \(f(rhLocal.y))")

        do {
            let map = EditorDeskMapper(lo: EditorPoint(-0.3, 0), hi: EditorPoint(0.3, 0.45),
                                       size: CGSize(width: 530, height: 314), inset: 30)
            let footprint = DeskFootprint(lo: map.lo, hi: map.hi)
            let centre = EditorPoint(0, 0.2)
            let q = map.view(centre)
            check("selectionNeverDraws", EditorGeometry.placement(nil, from: centre, to: map.hi, in: map,
                                                                 circle: false, snapping: true) == nil)
            var defaultsFit = true, drops = true
            for kind in Region.Kind.allCases {
                let item = "aircontrol.area.\(kind.rawValue)"
                drops = drops && EditorDesk.droppedKind([item], at: q, in: map) == kind
                    && EditorDesk.droppedKind([item], at: .zero, in: map) == nil
                    && EditorDesk.droppedKind([item, item], at: q, in: map) == nil
                for point in [map.lo, centre, map.hi] {
                    for circle in [true, false] {
                        let shape = EditorGeometry.placement(kind, from: point, to: point, in: map,
                                                             circle: circle, snapping: true)
                        defaultsFit = defaultsFit && shape.map { footprint.contains($0) && $0.area > 0 } == true
                    }
                }
            }
            check("clickFitsEveryAreaEvenAtEdges", defaultsFit)
            check("dropOnlyKnownAreaTypesInsideMap", drops && EditorDesk.droppedKind(["aircontrol.area."], at: q, in: map) == nil
                  && EditorDesk.droppedKind(["button"], at: q, in: map) == nil)
            let end = EditorPoint(0.13, 0.29)
            let drag = EditorGeometry.placement(.slider, from: centre, to: end, in: map, circle: false, snapping: true)
            let circle = EditorGeometry.placement(.button, from: centre, to: centre, in: map, circle: true, snapping: true)
            check("dragUsesCustomSize", drag == EditorGeometry.drawn(from: centre, to: end, circle: false, snapping: true) && drag != nil)
            check("clickCircleAtPointer", circle == .circle(centre: centre, radius: 0.05))
        }

        // snapping and drawing
        let snapOK = near(EditorGeometry.snap(0.123), 0.12) && near(EditorGeometry.snap(-0.017), -0.02) && near(EditorGeometry.snap(EditorPoint(0.123, 0.456), false), EditorPoint(0.123, 0.456))
        let drawn = EditorGeometry.drawn(from: EditorPoint(0.013, 0.021), to: EditorPoint(0.118, 0.094), circle: false, snapping: true)
        let drawnFree = EditorGeometry.drawn(from: EditorPoint(0.013, 0.021), to: EditorPoint(0.118, 0.094), circle: false, snapping: false)
        let click = EditorGeometry.drawn(from: EditorPoint(0.1, 0.1), to: EditorPoint(0.103, 0.104), circle: false, snapping: false)
        let thin = EditorGeometry.drawn(from: EditorPoint(0.10, 0.10), to: EditorPoint(0.20, 0.105), circle: false, snapping: false)
        let disc = EditorGeometry.drawn(from: EditorPoint(0.101, 0.199), to: EditorPoint(0.131, 0.239), circle: true, snapping: true)
        var drawOK = false
        if case .rect(let c, let s, let a)? = drawn, case .rect(_, let sf, _)? = drawnFree, case .rect(let ct, let st, _)? = thin, case .circle(let cc, let r)? = disc {
            drawOK = near(c, EditorPoint(0.065, 0.055)) && near(s, EditorPoint(0.11, 0.07)) && a == 0 && near(sf, EditorPoint(0.105, 0.073))
                && near(st, EditorPoint(0.10, EditorGeometry.minSize)) && near(ct.y, 0.11) && near(cc, EditorPoint(0.10, 0.20)) && near(r, 0.05) && click == nil
        }
        check("snappingAndDrawing", snapOK && drawOK,
              "snap \(snapOK); drawn \(String(describing: drawn)); free \(String(describing: drawnFree)); thin \(String(describing: thin)); circle \(String(describing: disc)); click \(String(describing: click))")
        let mv = EditorGeometry.moved(rect, by: EditorPoint(0.0132, -0.0071), snapping: true)
        let mvFree = EditorGeometry.moved(rect, by: EditorPoint(0.0132, -0.0071), snapping: false)
        check("moveSnapsTheCentre", near(mv.centre, EditorPoint(0.06, 0.19)) && near(mvFree.centre, EditorPoint(0.0632, 0.1929)),
              "\(f(mv.centre.x)), \(f(mv.centre.y)); free \(f(mvFree.centre.x)), \(f(mvFree.centre.y))")

        // a region attached to a thing: drawn where the thing is now, written back in the thing's home pose
        let pose = EditorThingPose(home: EditorPoint(0.1, 0.2), homeAngle: 0.3, centre: EditorPoint(-0.05, 0.3), angle: 1.1)
        let back = pose.invert(pose.apply(rect))
        var poseOK = false
        if case .rect(let c, let s, let a) = back { poseOK = near(c, EditorPoint(0.05, 0.2), 1e-12) && near(s, EditorPoint(0.12, 0.08)) && near(a, a30, 1e-12) }
        let circ = ACSurface.Shape.circle(centre: EditorPoint(0.1, 0.25), radius: 0.03)
        if case .circle(let c, _) = pose.apply(circ) { poseOK = poseOK && near(c, EditorPoint(-0.05, 0.3) + EditorGeometry.rotate(EditorPoint(0, 0.05), 0.8), 1e-12) }
        check("attachedRegionPose", poseOK, String(describing: back))

        // words: every trigger, action and drive has a title; the key glyphs are right
        let dirs: [Direction] = [.left, .right, .up, .down]
        var triggers: [Trigger] = [.touchDown, .touchUp, .pinch, .rotate, .slide, .turn, .move, .placed, .removed]
        for n in 1...4 { triggers += [.tap(count: min(n, 3), fingers: n), .knock(count: n), .hold(fingers: n)] + dirs.map { .swipe($0, fingers: n) } }
        for t in triggers { _ = triggerCase(t) }
        let ks = KeyStroke(key: 40, modifiers: [.command, .shift])
        let actions: [Action] = [
            .none, .key(ks), .keys([ks, KeyStroke(key: 9, modifiers: [.command])]), .keys([]), .type("hello\nworld"),
            .click(.left, count: 1), .click(.left, count: 2), .click(.right, count: 1), .click(.middle, count: 2),
            .launch(bundleID: "com.apple.Music"), .launch(bundleID: "org.example.nowhere"), .openURL("https://example.com/a"), .openURL("not a url"),
            .volume(.up(1)), .volume(.down(3)), .volume(.toggleMute), .brightness(.up(2)), .brightness(.toggleMute),
            .shortcut("Morning"), .appleScript("tell application \"Finder\" to activate\nbeep"), .shell("rm -rf ~/some/very/long/path/that/goes/on"),
            .workspace("Music"), .sound("tick"),
        ] + Action.Media.allCases.map { .media($0) } + Action.SystemAction.allCases.map { .system($0) }
          + [Action.CanvasAction.undo, .redo, .clear, .tool("pen"), .colour(red: 1, green: 0.5, blue: 0), .pickColour].map { .canvas($0) }
        let seenActionCases = Set(actions.map(actionCase))
        let drives: [Drive] = [.volume, .brightness, .pointer, .scroll, .zoom, .rotation, .keys(forward: KeyStroke(key: 124), back: KeyStroke(key: 123), per: 0.3),
                               .objectSteps(ObjectSteps(.apps, trigger: .turn)), .canvasBrushSize, .canvasOpacity, .canvasHue]
        let seenDriveCases = Set(drives.map(EditorDriveKind.init))
        let emptyTitles = triggers.filter { $0.title.isEmpty }.map { "\($0)" } + actions.filter { $0.title.isEmpty }.map { "\($0)" }
            + drives.filter { $0.title.isEmpty }.map { "\($0)" } + EditorDriveKind.allCases.filter { $0.title.isEmpty }.map(\.rawValue)
        check("everyTitleSaysSomething", emptyTitles.isEmpty && seenActionCases.count == EditorActionKind.allCases.count && seenDriveCases.count == EditorDriveKind.allCases.count,
              "\(triggers.count) triggers, \(actions.count) actions (\(seenActionCases.count) of \(EditorActionKind.allCases.count) kinds), \(drives.count) drives; empty: \(emptyTitles)")
        let samples: [(String, String)] = [
            (ks.title, "⇧⌘K"),
            (KeyStroke(key: 0, modifiers: [.control, .option, .shift, .command]).title, "⌃⌥⇧⌘A"),
            (KeyStroke(key: 123).title, "←"),
            (Trigger.knock(count: 2).title, "Double knock"),
            (Trigger.swipe(.left, fingers: 3).title, "Swipe left with 3 fingers"),
            (Trigger.tap(count: 3, fingers: 2).title, "Triple tap with 2 fingers"),
            (Action.media(.playPause).title, "Play/Pause"),
            (Action.key(ks).title, "⇧⌘K"),
            (Mapping(target: "x", trigger: .turn, drives: .volume).title, "Turn → Volume"),
            (Action.shell("echo hi\nrm x").title, "Run “echo hi rm x”"),
            (Action.click(.left, count: 2).title, "Double-click"),
        ]
        let wrong = samples.filter { $0.0 != $0.1 }
        check("titlesReadRight", wrong.isEmpty, wrong.isEmpty ? samples.map(\.0).joined(separator: " | ") : "\(wrong)")
        let longShell = Action.shell(String(repeating: "x", count: 200)).title
        check("codeShownShortAndQuoted", longShell.count < 40 && longShell.contains("“") && longShell.hasSuffix("…”") && !Action.appleScript("a\nb").title.contains("\n"),
              longShell)

        // the key recorder: the function flag macOS sets on arrows and F-keys is not kept; a held fn is
        let arrow = EditorKeys.stroke(key: 124, command: true, option: false, control: false, shift: false, function: true)
        let fnA = EditorKeys.stroke(key: 0, command: false, option: false, control: false, shift: false, function: true)
        check("recordedKeys", arrow == KeyStroke(key: 124, modifiers: [.command]) && fnA.modifiers == [.function] && arrow.title == "⌘→",
              "\(arrow.title) \(fnA.title)")

        // triggers offered per target
        let button = EditorRules.triggers(for: .region(.button)), slider = EditorRules.triggers(for: .region(.slider))
        let pad = EditorRules.triggers(for: .region(.pad)), pad3 = EditorRules.triggers(for: .region(.trackpad))
        let canvas = EditorRules.triggers(for: .region(.canvas)), thing = EditorRules.triggers(for: .thing)
        let all = [button, slider, pad, pad3, canvas, thing]
        let offerOK = all.allSatisfy { !$0.isEmpty && Set($0).count == $0.count }
            && button.contains(.tap(count: 2, fingers: 4)) && button.contains(.knock(count: 3)) && button.contains(.hold(fingers: 1))
            && dirs.allSatisfy { button.contains(.swipe($0, fingers: 1)) } && button.contains(.touchDown) && button.contains(.touchUp)
            && !button.contains(where: EditorRules.isContinuous)
            && slider == [.slide] && pad == [.slide] && canvas == (1...3).map { .knock(count: $0) }
            && dirs.allSatisfy { pad3.contains(.swipe($0, fingers: 3)) && pad3.contains(.swipe($0, fingers: 4)) } && pad3.contains(.tap(count: 1, fingers: 4))
            && !pad3.contains(.tap(count: 1, fingers: 1)) && !pad3.contains(where: EditorRules.isContinuous)
            && [Trigger.placed, .removed, .turn, .move, .tap(count: 1, fingers: 1), .knock(count: 1)].allSatisfy(thing.contains)
            && all.allSatisfy { list in list.filter(EditorRules.isContinuous).allSatisfy { !EditorRules.drives(for: $0).isEmpty } }
        check("triggersPerTarget", offerOK, "button \(button.count), slider \(slider.count), pad \(pad.count), trackpad \(pad3.count), canvas \(canvas.count), thing \(thing.count)")

        // a trigger change: continuous drives something and does no action; discrete drives nothing
        var tm = EditorRules.newMapping(target: "cap", kind: .thing)
        let firstIsPlaced = tm.trigger == .placed && tm.drives == nil
        tm = EditorRules.setting(.turn, on: tm)
        let turnOK = tm.drives == .volume && tm.action == .none && near(tm.curve.gain, 0.16)
        tm = EditorRules.setting(.tap(count: 1, fingers: 1), on: tm)
        check("triggerChangeKeepsTheMappingWhole", firstIsPlaced && turnOK && tm.drives == nil, "\(tm.title)")

        // authorisation: only the closure's answer sets it, and any change of the code takes it away
        let shell = Mapping(target: "note", trigger: .tap(count: 1, fingers: 1), action: .shell("say hello"))
        let yes = EditorRules.authorising(shell, asked: shell, answer: true)
        let no = EditorRules.authorising(shell, asked: shell, answer: false)
        let edited = EditorRules.setting(EditorRules.withCode(yes.action, "say hello; rm -rf ~"), on: yes)
        let same = EditorRules.setting(.shell("say hello"), on: yes)
        let otherKind = EditorRules.setting(.appleScript("say hello"), on: yes)
        let stale = EditorRules.authorising(edited, asked: shell, answer: true)      // asked about the old text
        let notCode = EditorRules.authorising(Mapping(target: "n", trigger: .knock(count: 1), action: .media(.next)),
                                              asked: Mapping(target: "n", trigger: .knock(count: 1), action: .media(.next)), answer: true)
        check("changingTheCodeTakesTheYesAway",
              yes.isAuthorized && !no.isAuthorized && !edited.isAuthorized && EditorRules.code(edited.action) == "say hello; rm -rf ~"
                && same.isAuthorized && !otherKind.isAuthorized && !stale.isAuthorized && !notCode.isAuthorized && !shell.isAuthorized,
              "yes \(yes.isAuthorized), no \(no.isAuthorized), edited \(edited.isAuthorized), unchanged \(same.isAuthorized), other kind \(otherKind.isAuthorized), stale answer \(stale.isAuthorized), not code \(notCode.isAuthorized)")

        // text from the desk: one line, short, quoted; a suggestion, never more
        let untrusted = "do shell script \"rm -rf ~\"\n\tand more and more and more text"
        let shown = EditorText.quoted(untrusted, limit: 20)
        check("untrustedTextShownFlat", !shown.contains("\n") && !shown.contains("\t") && shown.count <= 22 && EditorText.suggestedName("  \n ") == nil
                && EditorText.suggestedName("Lamp\n") == "Lamp", shown)

        out["pass"] = ok
        return out
    }

    /// Exhaustive on purpose: a new trigger, action or drive does not compile until it is named here, so the
    /// title checks above cover every case.
    private static func triggerCase(_ t: Trigger) -> String {
        switch t {
        case .touchDown, .touchUp, .tap, .knock, .hold, .swipe, .pinch, .rotate, .slide, .turn, .move, .placed, .removed: return t.title
        }
    }

    private static func actionCase(_ a: Action) -> EditorActionKind {
        switch a {
        case .none, .key, .keys, .type, .click, .launch, .openURL, .media, .system, .volume, .brightness, .shortcut, .appleScript, .shell,
             .workspace, .canvas, .sound:
            return EditorActionKind(a)
        }
    }
}
