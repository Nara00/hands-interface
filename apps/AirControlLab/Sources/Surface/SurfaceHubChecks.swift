// The whole chain on a synthetic phone: packets made from a camera that exists only as numbers, through the
// geometry, the contact decision, the regions, the mappings and the dispatcher, whose effects are written down
// and never happen. It proves the wiring and the two rules of the hub (nothing leaves unless armed; a file's
// word is not taken); it says nothing about what a real phone will report.
import ACSurface
import ACWire
import AppKit
import Foundation
import simd
import class SwiftUI.NSHostingController

extension SurfaceHub {
    @MainActor static func selfCheck() -> [String: Any] {
        var out: [String: Any] = [:]
        var ok = true
        func check(_ name: String, _ pass: Bool, _ seen: Any = "") { out[name] = ["pass": pass, "seen": "\(seen)"]; ok = ok && pass }

        // a phone half a metre above the desk, looking 45 degrees down
        let down = Double.pi / 4
        let forward = SIMD3(0, -sin(down), -cos(down)), right = SIMD3(1.0, 0, 0), up = simd_cross(right, forward)
        var view = SurfaceView(focal: SIMD2(1400, 1400), centre: SIMD2(960, 720), size: SIMD2(1920, 1440),
                               worldFromCamera: simd_double4x4(columns: (SIMD4(right, 0), SIMD4(up, 0), SIMD4(-forward, 0), SIMD4(0, 0.5, 0, 1))),
                               plane: SIMD4(0, 1, 0, 0))
        let desk = DeskFrame.under(view)!
        /// One hand: its index fingertip at a place and height over the desk, the rest of it hovering above `hand`.
        func packet(_ seq: Int, index: (at: SIMD2<Double>, height: Double), hand: SIMD2<Double>, flags: SurfacePacket.Flags = [.hasDepth, .planeTracked, .tracking]) -> SurfacePacket {
            var lm = SIMD64<Float>(repeating: 0)
            var depths = [UInt16](repeating: 0, count: 21)
            for i in 0..<21 {
                let X = i == 8 ? desk.world(index.at, height: index.height) : desk.world(hand + SIMD2(Double(i % 5) * 0.004, 0), height: 0.07)
                let p = view.picture(of: X)!
                lm[3 * i] = Float(p.x); lm[3 * i + 1] = Float(p.y)
                depths[i] = UInt16((simd_dot(X - view.position, simd_normalize(view.forward)) * 1000).rounded())
            }
            func f(_ v: SIMD4<Double>) -> SIMD3<Float> { SIMD3(Float(v.x), Float(v.y), Float(v.z)) }
            let c = view.worldFromCamera.columns
            return SurfacePacket(seq: UInt32(seq), captureTimeNs: 0, sendTimeNs: 0, flags: flags, imageWidth: 1920, imageHeight: 1440,
                                 focal: SIMD2(1400, 1400), centre: SIMD2(960, 720), camera: [f(c.0), f(c.1), f(c.2), f(c.3)],
                                 plane: SIMD4(0, 1, 0, 0), hands: [SurfacePacket.Hand(hand: WireHand(presence: 1, handednessRaw: 1, landmarks: lm), depths: depths)])
        }

        do {
            let fit = DeskAutoFit()
            let bounds = DeskArea(lo: SIMD2(-0.3, 0.1), hi: SIMD2(0.3, 0.5))
            func stable(_ t: Double, seat: Int = 0, idle: Bool = true) -> Bool {
                fit.ready(.init(camera: view, seat: seat, area: bounds, layout: "Demo"), time: t, idle: idle)
            }
            let settling = (0...4).allSatisfy { !stable(Double($0) / 4) }
            let first = stable(1.25)
            let once = (6...14).allSatisfy { !stable(Double($0) / 4) }
            let newSeat = !stable(3.75, seat: 2) && !stable(4, seat: 2, idle: false) &&
                (17...20).allSatisfy { !stable(Double($0) / 4, seat: 2) } && stable(5.25, seat: 2)
            check("fitOncePerSteadySeat", settling && first && once && newSeat)
            let test = SurfaceModel(defaults: nil)
            let touch = SurfaceTouch(id: 1, at: SIMD2(0.08, 0.2))
            func show(_ touches: [SurfaceTouch]) { test.show(frame: SurfaceFrame(time: 1, touches: touches), regionsNow: [:]) }
            show([touch])
            test.isArmed = true
            test.startPlacing(.button, circle: false)
            show([touch])
            check("waitingForNewIndexContact", !test.isArmed && test.confirmPlacement() == nil)
            show([])
            show([SurfaceTouch(id: 5, finger: .little, at: .zero)])
            check("ignoreOtherFingers", test.fingerPlacement?.spot == nil)
            show([touch])
            show([])
            let previewOnly = test.workspace.regions.isEmpty && test.fingerPlacement?.spot == touch.at
            let placed = test.confirmPlacement()
            check("fingerPlacementNeedsConfirmation", previewOnly && placed != nil &&
                  test.workspace.regions.first?.shape.centre == touch.at && test.confirmPlacement() == nil)
            if let region = test.workspace.regions.first {
                let second = SurfaceTouch(id: 2, at: SIMD2(-0.1, 0.3))
                test.startPlacing(.button, circle: false, existing: region)
                show([second])
                check("moveSameAreaToFinger", test.confirmPlacement() == region.id &&
                      test.workspace.regions.count == 1 && simd_distance(test.workspace.regions[0].shape.centre, second.at) < 1e-9)
            }
            test.workspace.isLocked = true
            test.startPlacing(.button, circle: true)
            check("cannotPlaceWhenLocked", test.fingerPlacement == nil)
        }

        do {
            let test = SurfaceModel(defaults: nil)
            let rig = SurfaceHub(model: test, effects: .recording(into: EffectLog()))
            let before = Region(name: "Key", kind: .button, shape: .circle(centre: SIMD2(1.5, -1.5), radius: 0.03))
            test.workspace.regions = [before]
            for tick in 0...20 {
                var p = packet(tick, index: (SIMD2(0, 0.35), 0.03), hand: SIMD2(0, 0.35))
                p.hands = []
                rig.ingest(p, hostTime: Double(tick) / 10)
                test.autoFit.update(rig, idle: true, undoManager: nil)
            }
            check("cameraFitsClippedAreaWithoutClick", test.workspace.regions[0].id == before.id &&
                  test.editorFootprint().contains(test.workspace.regions[0].shape) && test.hasUnsavedLayout)
        }

        do {
            let test = SurfaceModel(defaults: nil)
            let rig = SurfaceHub(model: test, effects: .recording(into: EffectLog()))
            let angle = 0.48
            let left = SIMD2(-0.12, 0.3)
            let right = left + SIMD2(cos(angle), sin(angle)) * 0.21
            var n = 0
            func sample(_ p: SIMD2<Double>, _ height: Double) {
                for _ in 0..<12 {
                    n += 1
                    rig.ingest(packet(n, index: (p, height), hand: p), hostTime: Double(n) / 60)
                }
            }
            rig.mark(.direction)
            sample(left, 0.05)
            sample(left, -0.002)
            sample(left, 0.05)
            sample(right, 0.05)
            sample(right, -0.002)
            sample(right, 0.05)
            let aligned = test.frame.touches.first { $0.finger == .index }?.at
            let target = SIMD2(simd_dot(right, SIMD2(cos(angle), sin(angle))),
                               simd_dot(right, SIMD2(-sin(angle), cos(angle))))
            check("twoTouchesAlignAnObliqueDesk", rig.marking == nil && rig.alignedByHand &&
                  aligned.map { simd_distance($0, target) < 0.004 } == true, String(describing: aligned))
            rig.flipDesk()
            sample(right, 0.05)
            check("flipReprojectsTheSameTouch", test.frame.touches.first { $0.finger == .index }.map {
                simd_distance($0.at, -target) < 0.004 } == true)
        }

        do {
            let test = SurfaceModel(defaults: nil)
            let rig = SurfaceHub(model: test, effects: .recording(into: EffectLog()))
            var n = 0
            func sample(_ x: Double, _ height: Double, _ frames: Int) {
                let at = SIMD2(x, 0.35)
                for _ in 0..<frames {
                    n += 1
                    rig.ingest(packet(n, index: (at, height), hand: at), hostTime: Double(n) / 60)
                }
            }
            sample(0, 0.05, 8)
            test.startPlacing(.canvas, circle: false)
            sample(0, -0.002, 14)
            let placed = test.confirmPlacement() != nil
            sample(0.02, -0.002, 10)
            sample(0.02, 0.05, 24)
            check("placingFingerCannotDraw", placed && rig.canvas.liveStrokes.isEmpty && rig.canvas.strokes.isEmpty)
            sample(0, -0.002, 14)
            sample(0.02, -0.002, 10)
            sample(0.02, 0.05, 24)
            check("nextTouchCanDraw", rig.canvas.strokes.count == 1)
        }

        let pad = Region(id: "pad", name: "Trackpad", kind: .trackpad, shape: .rect(centre: SIMD2(0, 0.35), size: SIMD2(0.16, 0.10), angle: 0))
        let lamp = Region(id: "lamp", name: "Lamp", kind: .button, shape: .rect(centre: SIMD2(0.22, 0.35), size: SIMD2(0.08, 0.08), angle: 0))
        let run = Region(id: "run", name: "Run", kind: .button, shape: .rect(centre: SIMD2(-0.22, 0.35), size: SIMD2(0.08, 0.08), angle: 0))
        let paper = Region(id: "paper", name: "Paper", kind: .canvas, shape: .rect(centre: SIMD2(0, 0.55), size: SIMD2(0.24, 0.12), angle: 0))
        // (as a file from somebody else would have it: the shell mapping says it is authorised)
        let shell = Mapping(id: "m-run", target: "run", trigger: .tap(count: 1, fingers: 1), action: .shell("echo hi"), isAuthorized: true)
        let workspace = Workspace(name: "Check", regions: [pad, lamp, run, paper], mappings: [
            Mapping(id: "m-lamp", target: "lamp", trigger: .tap(count: 1, fingers: 1), action: .media(.playPause)),
            Mapping(id: "m-knock", target: "lamp", trigger: .knock(count: 1), action: .key(KeyStroke(key: 49))),
            shell,
        ])
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("surface-check-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = EffectLog()
        let model = SurfaceModel(folder: folder, defaults: nil)
        model.workspace = workspace
        let hub = SurfaceHub(model: model, effects: .recording(into: log))
        hub.frontApp = { nil }
        let live = SurfaceDeskStatus(hub: hub)
        check("everyAreaHasAChoice", DeskAreaChoice.all.map(\.kind).count == Region.Kind.allCases.count &&
              Set(DeskAreaChoice.all.map(\.kind)) == Set(Region.Kind.allCases))
        check("areaSummaries", DeskAreaChoice.summary(lamp, in: workspace).contains("Play/Pause") &&
              DeskAreaChoice.summary(pad, in: workspace).contains("scroll") &&
              DeskAreaChoice.summary(paper, in: workspace).contains("Draw"))
        check("layoutChangeNeedsSaving", model.hasUnsavedLayout && model.save() && !model.hasUnsavedLayout)
        do {
            let files = SurfaceModel(folder: folder, defaults: nil)
            files.startLayout(named: "A/B")
            let created = files.save()
            files.layStarter()
            let updated = files.save()
            let kept = files.workspace
            files.startLayout(named: "A:B")
            let refused = files.conflictingLayout == "A_B" && !files.save()
            check("similarNamesCannotOverwriteAnotherLayout", created && updated && refused &&
                  files.load("A_B") && files.workspace == kept)
        }
        check("deskStartsDisconnected", live.phone == "Phone disconnected" && live.desk == "Desk not found")
        do {
            let panel = NSHostingController(rootView: WorkspaceEditorView(model: model, authorize: { _ in false }))
            let minimum = panel.sizeThatFits(in: .zero)
            // Test with the sidebar open and space for connection and permission notices.
            let available = CGSize(width: 830, height: 530)
            let compact = panel.sizeThatFits(in: available)
            check("deskPanelFitsWithSidebar", minimum.height <= available.height && compact.height <= available.height &&
                  compact.width <= available.width, "minimum \(minimum), compact \(compact), available \(available)")
        }
        var sounds: [String] = []
        hub.playSound = { sounds.append($0) }

        var seq = 0, t = 100.0
        func feed(_ index: (SIMD2<Double>, Double), hand: SIMD2<Double>? = nil, flags: SurfacePacket.Flags = [.hasDepth, .planeTracked, .tracking]) {
            seq += 1; t += 1.0 / 60
            hub.ingest(packet(seq, index: index, hand: hand ?? index.0 - SIMD2(0, 0.08), flags: flags), hostTime: t, arrived: t)
        }
        func hover(_ at: SIMD2<Double>, frames: Int = 6) { for _ in 0..<frames { feed((at, 0.05)) } }
        // Allow the depth filter to settle and the landing dwell to finish before motion.
        let rest = -0.002
        func land(_ at: SIMD2<Double>) { for _ in 0..<10 { feed((at, rest)) } }
        /// The finger comes down at `a`, slides to `b` resting on the desk, and lifts.
        func stroke(_ a: SIMD2<Double>, _ b: SIMD2<Double>, frames: Int) {
            hover(a)
            land(a)
            for i in 0...frames { feed((a + (b - a) * (Double(i) / Double(max(frames, 1))), rest)) }
            hover(b, frames: 30)
        }

        // 1. with no desk in the packet, nothing is placed
        feed((SIMD2(0, 0.35), rest), flags: [.hasDepth])
        check("noDeskNoFingers", model.frame.touches.isEmpty && hub.status.receiving && !hub.status.deskFound)
        check("deskLookingForSurface", live.phone == "Phone connected" && live.desk == "Looking for desk")

        // 2. a finger put where the synthetic camera saw it; and nothing posted while not armed
        hover(SIMD2(-0.04, 0.35))
        land(SIMD2(-0.04, 0.35))
        let index = model.frame.touches.first { $0.finger == .index }
        let otherSide = DeskArea(lo: SIMD2(-0.17, -0.44), hi: SIMD2(0.17, -0.11))
        model.workspace.deskArea = otherSide
        check("noPreviewRejectsCropBehindPhone", model.deskPhoto.live == nil &&
              model.deskArea != otherSide && model.workspace.deskArea == otherSide &&
              index.map { model.deskArea.lo.y <= $0.at.y && $0.at.y <= model.deskArea.hi.y } == true)
        model.workspace.deskArea = nil
        check("deskShowsEachContact", live.desk == "Desk found" && live.actions == "Shown only"
              && live.seat.contains("Auto") && live.fingers.contains("5 fingers")
              && live.fingers.contains("Touching  index") && live.fingers.contains("Hovering  thumb, middle, ring, little"), live.fingers)
        check("indexShowsActiveArea", model.indexFocus == .init(target: pad.id, touching: true))
        check("fingerPlacedOnTheDesk", index.map { simd_distance($0.at, SIMD2(-0.04, 0.35)) < 0.002 && $0.isDown && abs(($0.height ?? 1) - rest) < 0.002 } ?? false,
              index.map { "at \($0.at) height \($0.height ?? -1) down \($0.isDown)" } ?? "no index finger")
        check("statusOfThePhone", abs(hub.status.cameraHeight - 0.5) < 0.001 && abs(hub.status.lookingDown - 45) < 0.1 && hub.status.hasDepth && hub.status.tracking,
              "height \(hub.status.cameraHeight) looking down \(hub.status.lookingDown)")
        for i in 0...24 { feed((SIMD2(-0.04 + 0.08 * Double(i) / 24, 0.35), rest)) }
        hover(SIMD2(0.04, 0.35), frames: 30)
        check("notArmedPostsNothing", log.posted.isEmpty && hub.posts.counts() == (0, 0, 0) && hub.ghost.x > 0.55, "posted \(log.posted.count), shown pointer at \(hub.ghost)")

        // 3. armed: the same stroke moves the pointer
        model.isArmed = true
        stroke(SIMD2(-0.04, 0.35), SIMD2(0.04, 0.35), frames: 24)
        let moves = log.posted.filter { $0.type == .mouseMoved }
        let travelled = moves.reduce(0.0) { $0 + $1.getDoubleValueField(.mouseEventDeltaX) }
        check("armedMovesThePointer", moves.count > 10 && travelled > 100 && !log.posted.contains { $0.type == .leftMouseDown }, "\(moves.count) moves, \(travelled) points")

        // 3b. the phone goes quiet while a finger drags (a tap, down again at once, and away: the left button is
        // held): the button is let go; and a finger that was only resting when the phone went quiet makes no click
        log.posted.removeAll()
        hover(SIMD2(-0.04, 0.35))
        land(SIMD2(-0.04, 0.35))
        hover(SIMD2(-0.04, 0.35), frames: 4)
        land(SIMD2(-0.04, 0.35))
        for i in 0...12 { feed((SIMD2(-0.04 + 0.04 * Double(i) / 12, 0.35), rest)) }
        func buttons() -> (down: Int, up: Int) { (log.posted.filter { $0.type == .leftMouseDown }.count, log.posted.filter { $0.type == .leftMouseUp }.count) }
        let dragging = buttons()
        hub.watch(now: t + 0.3)
        let notYet = hub.status.receiving && buttons().up == dragging.up
        hub.watch(now: t + 0.6)
        let letGo = buttons()
        check("deskClearsLostContacts", model.indexFocus == nil && model.mapTouches.isEmpty && live.phone == "Phone disconnected" && live.actions == "Armed"
              && live.fingers == "No fingers seen", live.fingers)
        check("aQuietPhoneLetsGo", dragging.down == dragging.up + 1 && notYet && !hub.status.receiving && letGo.down == dragging.down && letGo.up == letGo.down
              && model.frame.touches.isEmpty, "held: \(dragging); after 0.3 s still held: \(notYet); after 0.6 s: \(letGo), fingers shown \(model.frame.touches.count)")
        t += 1
        log.posted.removeAll()
        hover(SIMD2(0, 0.35))
        land(SIMD2(0, 0.35))
        hub.watch(now: t + 0.6)
        check("aFingerThatVanishesIsNotATap", !hub.status.receiving && buttons() == (0, 0), "buttons \(buttons())")
        t += 1

        // Keep the readback at the original point, as when two packets arrive together before the
        // window server has applied the first move. A real move elsewhere must still take precedence.
        do {
            let effects = EffectLog()
            let deskModel = SurfaceModel(folder: folder, defaults: nil)
            deskModel.wholeDeskIsTrackpad = true
            deskModel.isArmed = true
            let cursor = SurfaceHub(model: deskModel, effects: .recording(into: effects))
            cursor.frontApp = { nil }
            cursor.tuning.seat = 0
            var number = 100
            func send(_ x: Double, height: Double = -0.002, plane: Bool = true) {
                number += 1
                let p = packet(number, index: (SIMD2(x, 0.35), height), hand: SIMD2(x, 0.25),
                               flags: plane ? [.hasDepth, .planeTracked, .tracking] : [.hasDepth])
                let time = Double(number) / 60
                cursor.ingest(p, hostTime: time, arrived: time)
            }
            for _ in 0..<5 { send(0) }
            for i in 0...4 { send(0.004 * Double(i)) }
            let xs = effects.posted.filter { $0.type == .mouseMoved }.map(\.location.x)
            check("queuedMovesAddUp", xs.count >= 2 && xs.last! > 145 && zip(xs, xs.dropFirst()).allSatisfy { $0 < $1 }, xs)
            effects.pointer = CGPoint(x: 1438, y: 100)
            send(0.02)
            let edge = effects.posted.last
            check("externalPointerAndClippedDelta", edge?.location.x == 1439 && edge?.getIntegerValueField(.mouseEventDeltaX) == 1)
            effects.clear()
            let latest = number
            number -= 2
            send(0.01)
            send(0.01)
            check("oldPacketsIgnored", effects.posted.isEmpty && deskModel.frame.time == Double(latest) / 60)
            effects.clear()
            cursor.tuning.seat = 2
            for _ in 0..<4 { send(0.02) }
            // Four low readings after the seat change look like a hover dip. Stay
            // clear for over 300 ms so the next tap is a fresh approach.
            for _ in 0..<24 { send(0.02, height: 0.05) }
            check("changingSeatDoesNotMoveOrClick", effects.posted.isEmpty, effects.posted.map(\.type))

            // Retuning a possible tap must discard it, even if the finger slides before lifting.
            for _ in 0..<10 { send(0) }
            let touching = deskModel.frame.touches.contains { $0.finger == .index && $0.isDown }
            effects.clear()
            cursor.tuning.gain = 6
            send(0.012)
            send(0.022)
            let sliding = deskModel.frame.touches.first { $0.finger == .index }
            check("retuningKeepsContact", sliding?.isDown == true, String(describing: sliding))
            for _ in 0..<3 { send(0.022, height: 0.05) }
            check("retuningWaitsForLift", touching && effects.posted.isEmpty, effects.posted.map(\.type))

            func interruptDrag(_ name: String, _ interrupt: () -> Void) {
                cursor.newSender()
                effects.clear()
                effects.pointer = CGPoint(x: 500, y: 300)
                deskModel.isArmed = true
                for _ in 0..<6 { send(0, height: 0.05) }
                for _ in 0..<10 { send(0) }
                for _ in 0..<4 { send(0, height: 0.05) }
                // The return lands on the fifth low reading. Move well before
                // 100 ms of stillness turns it into a second click.
                for _ in 0..<6 { send(0) }
                for i in 1...8 { send(Double(i) * 0.004) }
                let dragging = effects.posted.last?.type == .leftMouseDragged
                effects.clear()
                interrupt()
                check(name, dragging && effects.posted.map(\.type) == [.leftMouseUp], effects.posted.map(\.type))
            }
            interruptDrag("newSenderReleasesDrag") { cursor.newSender() }
            interruptDrag("missingPlaneReleasesDrag") { send(0.032, plane: false) }
            interruptDrag("reanchoringReleasesDrag") { cursor.reanchor() }
            interruptDrag("retuningReleasesDrag") { cursor.tuning.liftMM = 23 }
            interruptDrag("disarmingReleasesDrag") { deskModel.isArmed = false; cursor.watch(now: Double(number) / 60) }
            interruptDrag("markingReleasesDrag") { cursor.mark(.setting) }
        }

        // 4. a tap on a button: its action, once
        log.posted.removeAll()
        stroke(SIMD2(0.22, 0.35), SIMD2(0.22, 0.35), frames: 5)
        let media = log.posted.filter { $0.type.rawValue == 14 }
        check("tapOnAButtonActs", media.count == 2 && model.log.contains { $0.kind == .event && $0.text.contains("Lamp") }, "\(media.count) media key events; \(model.log.suffix(2).map(\.text))")

        // A lost plane ends the drawing, but the landing delay on recovery is not a button release.
        do {
            let deskModel = SurfaceModel(folder: folder, defaults: nil)
            deskModel.workspace = workspace
            deskModel.isArmed = true
            let effects = EffectLog()
            let cursor = SurfaceHub(model: deskModel, effects: .recording(into: effects))
            cursor.frontApp = { nil }
            let tips = [SurfaceTouch(id: 1, at: lamp.shape.centre, height: rest),
                        SurfaceTouch(id: 2, at: paper.shape.centre, height: rest)]
            for i in 0..<6 { cursor.step(time: Double(i) / 60, touches: tips) }
            let down = deskModel.frame.touches.allSatisfy(\.isDown) && cursor.canvas.liveStrokes.count == 1
            cursor.ingest(packet(1, index: (.zero, rest), hand: .zero, flags: [.hasDepth]), hostTime: 6.0 / 60)
            cursor.step(time: 7.0 / 60, touches: tips)
            check("planeLossCancelsButtonsAndEndsStrokes", down && effects.posted.isEmpty && cursor.canvas.liveStrokes.isEmpty
                  && cursor.canvas.strokes.count == 1, effects.posted.map(\.type))
        }

        // 5. the same sound means what its place says: a knock over the lamp
        log.posted.removeAll()
        hover(SIMD2(0.22, 0.43), frames: 12)
        hub.hear([SoundOnset(time: t, kind: .knock)])
        hover(SIMD2(0.22, 0.43), frames: 40)
        let keys = log.posted.filter { $0.type == .keyDown }.map { $0.getIntegerValueField(.keyboardEventKeycode) }
        check("aKnockOverARegionActs", keys == [49], keys)

        // 6. what the file says about authorisation is not what decides
        stroke(SIMD2(-0.22, 0.35), SIMD2(-0.22, 0.35), frames: 5)
        let refused = model.log.last { $0.kind == .refused }
        check("theFilesYesIsNotEnough", log.ran.isEmpty && refused?.detail == "not authorised on this Mac", "\(log.ran.count) run; \(refused?.detail ?? "no refusal")")
        model.authorize(shell)
        stroke(SIMD2(-0.22, 0.35), SIMD2(-0.22, 0.35), frames: 5)
        check("thePersonsYesIs", log.ran.count == 1 && log.ran.first?.executable == "/bin/zsh" && (log.ran.first?.arguments ?? []) == ["-c", "echo hi"], log.ran.map { "\($0.executable) \($0.arguments)" })
        var edited = shell
        edited.action = .shell("echo hi; echo more")
        check("anEditNeedsAFreshYes", !model.mayRun(edited).ok && model.mayRun(shell).ok)

        // 7. a finger on the canvas draws, armed or not
        model.isArmed = false
        stroke(SIMD2(-0.06, 0.55), SIMD2(0.06, 0.57), frames: 20)
        check("aFingerOnTheCanvasDraws", hub.canvas.strokes.count == 1 && hub.canvas.liveStrokes.isEmpty, "\(hub.canvas.strokes.count) strokes")

        // 8. a workspace from a file this Mac has not seen does nothing until it is accepted
        model.save()
        let stranger = SurfaceModel(folder: folder, defaults: nil)
        let loaded = stranger.load("Check")
        let lampMapping = workspace.mappings[0]
        let before = stranger.mayRun(lampMapping), code = stranger.workspace.mappings.first { $0.id == "m-run" }
        stranger.acceptLoaded()
        check("aStrangeFileDoesNothingUntilAccepted", loaded && !before.ok && stranger.mayRun(lampMapping).ok && code?.isAuthorized == false && !stranger.mayRun(shell).ok,
              "before: \(before.why); code authorised in memory: \(code?.isAuthorized ?? true)")
        let own = SurfaceModel(folder: folder, defaults: nil)
        own.trust = model.trust
        check("itsOwnFileIsItsOwn", own.load("Check") && own.mayRun(lampMapping).ok && own.mayRun(shell).ok && own.unaccepted.isEmpty, "\(own.unaccepted.count) unaccepted")

        // Launches share a preference suite of their own, with none of the author's permissions.
        let suite = folder.lastPathComponent
        guard let defaults = UserDefaults(suiteName: suite) else { return ["pass": false, "error": "No test defaults"] }
        defer { defaults.removePersistentDomain(forName: suite) }
        do {
            let effects = EffectLog()
            func makeHub() -> SurfaceHub {
                let desk = SurfaceModel(folder: folder, defaults: defaults)
                desk.wholeDeskIsTrackpad = true
                desk.isArmed = true
                let hub = SurfaceHub(model: desk, effects: .recording(into: effects))
                hub.frontApp = { nil }
                return hub
            }
            let cursor = makeHub()
            var tick = 0
            func sample(_ mm: Double, x: Double = 0, pair: Bool = false) {
                tick += 1
                var tips = [SurfaceTouch(id: 1, at: SIMD2(x, 0), height: mm / 1000)]
                if pair { tips.append(SurfaceTouch(id: 2, finger: .middle, at: SIMD2(x, 0.03), height: mm / 1000)) }
                cursor.step(time: Double(tick) / 60, touches: tips)
            }
            let custom = DeskTuning(gain: 2, acceleration: 1, downMM: 10, liftMM: 16, seat: 3)
            for _ in 0..<6 { sample(-2) }
            cursor.tuning = custom
            for _ in 0..<6 { sample(19) }
            let lifted = cursor.model.frame.touches.first?.isDown == false
            for _ in 0..<5 { sample(12) }
            check("retuningCannotClick", lifted && cursor.model.frame.touches.first?.isDown == false && effects.posted.isEmpty)
            let saved = makeHub()
            check("deskTuningPersists", saved.tuning == custom && saved.quarterTurns == 3 && !saved.seatIsAutomatic
                  && abs(saved.contactTuning.downMargin - 0.012) < 1e-9 && abs(saved.contactTuning.upMargin - 0.018) < 1e-9)
            cursor.tuning.downMM = 13
            for _ in 0..<7 { sample(12) }
            let reclassified = cursor.model.frame.touches.first?.isDown == true
            for _ in 0..<3 { sample(50) }
            check("raisingThresholdOverHoverIsNotATap", reclassified && effects.posted.isEmpty)
            cursor.tuning = custom
            // With acceleration off, each filtered millimetre after the initial play is two points.
            for _ in 0..<12 { sample(7) }
            sample(7, x: 0.02)
            let distance = cursor.model.frame.touches[0].at.x
            let dx = effects.posted.last?.getDoubleValueField(.mouseEventDeltaX) ?? 0
            check("nextStrokeUsesNewGain", dx > 10 && abs(dx - (distance - 0.0008) * 2000) < 1, dx)
            for _ in 0..<3 { sample(50) }
            cursor.tuning = DeskTuning()
            let reset = makeHub()
            let thresholds = reset.contactTuning
            check("deskTuningRestoresDefaults", reset.seatIsAutomatic && reset.tuning.gain == 3.5 && reset.tuning.acceleration == 5
                  && reset.tuning.valid && reset.tuning.downMM == 2 && reset.tuning.liftMM == 7
                  && thresholds.restHeight == -0.002 && abs(thresholds.downMargin - 0.004) < 1e-9
                  && abs(thresholds.upMargin - 0.009) < 1e-9)
            for _ in 0..<10 { sample(-2) }
            for _ in 0..<3 { sample(50) }
            for _ in 0..<10 { sample(-2, pair: true) }
            for i in 0..<6 { sample(-2, x: Double(i) * 0.005, pair: true) }
            for _ in 0..<3 { sample(50, pair: true) }
            let counts = cursor.posts.counts()
            check("countsPostedDeskEvents", counts.moves == 1 && counts.clicks == 1 && counts.scrolls > 0
                  && counts.scrolls == effects.posted.filter { $0.type == .scrollWheel }.count, counts)
            let expired = cursor.posts.counts(now: CACurrentMediaTime() + 6)
            check("deskEventCountsExpire", expired == (0, 0, 0))
        }
        let missingValue = LaunchOptions(["AirControlLab", "--source", "net", "--workspace", "--desk-off"])
        let offFirst = LaunchOptions(["AirControlLab", "--desk-off", "--speed", "--workspace", "Stage"])
        check("missingValuesKeepLaunchFlags", missingValue.source == .network && missingValue.workspace == nil
              && missingValue.deskOff && offFirst.deskOff && offFirst.workspace == "Stage")
        func launch(_ arguments: [String] = []) -> SurfaceModel {
            let desk = SurfaceModel(folder: folder, defaults: defaults)
            desk.openAtLaunch(LaunchOptions(["AirControlLab"] + arguments).workspace)
            return desk
        }
        let first = launch()
        check("firstLaunchIsQuiet", first.workspace == Workspace(name: "Desk") && first.log.isEmpty)
        first.workspace = Workspace(name: "Other desk")
        check("lastSaveReopens", first.save() && launch().workspace == first.workspace)
        let named = launch(["--workspace", "Check"])
        check("namedWorkspaceTakesPrecedence", named.workspace.regions == workspace.regions, named.workspace.name)
        let missing = launch(["--workspace", "Missing"])
        check("missingWorkspaceLeavesAnEmptyDesk", missing.workspace == Workspace(name: "Desk") && missing.log.count == 1)
        let reopened = launch()
        check("lastOpenSurvivesAFailedOpen", reopened.workspace.name == "Check", reopened.workspace.name)
        check("launchChecksTrust", [named, reopened].allSatisfy { desk in
            desk.workspace.mappings.first(where: { $0.id == shell.id })?.isAuthorized == false
                && desk.unaccepted.contains(SurfaceTrust.mark(shell)) && !desk.mayRun(shell).ok
        })
        let damaged = FileManager.default.createFile(atPath: folder.appendingPathComponent("Check.json").path, contents: Data("{".utf8))
        let unreadable = launch()
        check("unreadableWorkspaceLeavesAnEmptyDesk", damaged && unreadable.workspace == Workspace(name: "Desk") && unreadable.log.count == 1)

        // 10. the phone is moved between sessions: the regions go with it, and two marks bring them back
        model.isArmed = true
        hub.mark(.setting)
        stroke(SIMD2(-0.10, 0.25), SIMD2(-0.10, 0.25), frames: 4)
        stroke(SIMD2(0.12, 0.28), SIMD2(0.12, 0.28), frames: 4)
        let set = model.workspace.marks ?? []
        check("marksSet", set.count == 2 && hub.marking == nil && simd_distance(set[0], SIMD2(-0.10, 0.25)) < 0.003 && simd_distance(set[1], SIMD2(0.12, 0.28)) < 0.003, set)
        view.worldFromCamera = simd_double4x4(columns: (SIMD4(1, 0, 0, 0), SIMD4(0, 1, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(-0.12, 0, 0.05, 1)))
            * simd_double4x4(simd_quatd(angle: 0.3, axis: SIMD3(0, 1, 0))) * view.worldFromCamera
        hub.reanchor()                                   // (a new session: the frame hangs from the phone where it is now)
        log.posted.removeAll()
        stroke(SIMD2(0.22, 0.35), SIMD2(0.22, 0.35), frames: 5)          // the lamp, where it really is on the desk
        let lost = log.posted.filter { $0.type.rawValue == 14 }.isEmpty
        hub.mark(.finding)
        stroke(SIMD2(-0.10, 0.25), SIMD2(-0.10, 0.25), frames: 4)
        stroke(SIMD2(0.12, 0.28), SIMD2(0.12, 0.28), frames: 4)
        log.posted.removeAll()
        stroke(SIMD2(0.22, 0.35), SIMD2(0.22, 0.35), frames: 5)
        check("twoMarksBringTheDeskBack", lost && log.posted.filter { $0.type.rawValue == 14 }.count == 2,
              "without the marks the lamp was missed: \(lost); with them: \(log.posted.filter { $0.type.rawValue == 14 }.count) media key events")

        let oldSeat = hub.quarterTurns
        hub.tuning.seat = (oldSeat + 1) % 4
        hover(SIMD2(0.22, 0.35))
        let turned = model.frame.touches.first { $0.finger == .index }?.at
        check("seatKeepsTheMarkedOrigin", turned.map { simd_distance($0, SIMD2(-0.35, 0.22)) < 0.003 } ?? false)
        hub.tuning.seat = oldSeat
        hover(SIMD2(0.22, 0.35))
        hub.tuning.seat = -1

        // 10b. the phone's app starts again (its packets count from one again): the world its camera is placed in
        // is another one, so the frame found by the marks is not kept, and the person is told
        seq = 0
        log.posted.removeAll()
        stroke(SIMD2(0.22, 0.35), SIMD2(0.22, 0.35), frames: 5)
        check("aPhoneStartedAgainGetsAFreshDesk", log.posted.filter { $0.type.rawValue == 14 }.isEmpty && model.log.contains { $0.text == "The phone started again" },
              "media key events \(log.posted.filter { $0.type.rawValue == 14 }.count)")

        // 9. the desk seen from above, and a card put on it: found where it is, by the phone's small pictures alone
        func photo(card: (centre: SIMD2<Double>, half: SIMD2<Double>)?) -> CGImage? {
            let w = 480, h = 360
            guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            ctx.setFillColor(CGColor(srgbRed: 0.55, green: 0.42, blue: 0.30, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            if let card {
                // the card's corners, where this camera sees them (pixels count down from the top; the context, up)
                let corners = [SIMD2(-1.0, -1), SIMD2(1, -1), SIMD2(1, 1), SIMD2(-1, 1)].compactMap { c -> CGPoint? in
                    view.picture(of: desk.world(card.centre + c * card.half)).map { CGPoint(x: $0.x * Double(w), y: Double(h) - $0.y * Double(h)) }
                }
                ctx.setFillColor(CGColor(srgbRed: 0.15, green: 0.45, blue: 0.85, alpha: 1))
                ctx.addLines(between: corners); ctx.closePath(); ctx.fillPath()
            }
            return ctx.makeImage()
        }
        hub.reanchor()
        // Match the empty pictures with an empty packet so the hub can learn a hand-free background.
        seq += 1; t += 1.0 / 60
        var emptyPacket = packet(seq, index: (.zero, 0.05), hand: .zero)
        emptyPacket.hands = []
        hub.ingest(emptyPacket, hostTime: t, arrived: t)
        for _ in 0..<90 { t += 1.0 / 30; if let img = photo(card: nil) { hub.picture(img, hostTime: t) } }
        hover(SIMD2(-0.25, 0.2), frames: 3)
        let emptyDesk = model.frame.objects.count
        for _ in 0..<60 { t += 1.0 / 30; if let img = photo(card: (SIMD2(0.08, 0.50), SIMD2(0.04, 0.03))) { hub.picture(img, hostTime: t) } }
        hover(SIMD2(-0.25, 0.2), frames: 3)
        let card = model.frame.objects.first
        // (the hub's frame hangs under the phone where it is now, since the last check moved it: that is where the card is asked for)
        let cardAt = DeskFrame.under(view)!.place(desk.world(SIMD2(0.08, 0.50))).at
        check("theDeskFromAbove", model.deskImage != nil && model.extent.hi.y > model.extent.lo.y, model.deskImage.map { "\($0.width) x \($0.height)" } ?? "none")
        check("aCardPutOnTheDeskIsFound", emptyDesk == 0 && model.frame.objects.count == 1 && card.map { simd_distance($0.centre, cardAt) < 0.005 && $0.identity == nil } ?? false,
              "empty desk: \(emptyDesk) things; then \(model.frame.objects.count)" + (card.map { " \(Int(simd_distance($0.centre, cardAt) * 10000) / 10) mm from where it was put, colour \($0.colour.map { "\($0)" } ?? "none")" } ?? ""))

        // Same AR session. A hand touching during a tripod move must not
        // land on a new button. The card remains on the original world desk.
        let previousView = view
        let oldBounds = model.extent
        view.worldFromCamera.columns.3.x += 0.11
        let oldPosts = log.posted.count
        func sampleCamera(_ time: Double) {
            seq += 1
            var p = packet(seq, index: (.zero, 0.05), hand: .zero)
            p.hands = []
            hub.ingest(p, hostTime: time, arrived: time)
        }
        sampleCamera(t + 0.02)
        let paused = hub.status.reframing && model.deskImage == nil && model.mapObjects.isEmpty
        for i in 1...10 { sampleCamera(t + Double(i) / 10) }
        t += 1
        for _ in 0..<12 {
            t += 0.12
            if let img = photo(card: (SIMD2(0.08, 0.50), SIMD2(0.04, 0.03))) { hub.picture(img, hostTime: t) }
            sampleCamera(t)
        }
        check("tripodReframesSameDesk", paused && !hub.status.reframing && model.deskImage != nil &&
              log.posted.count == oldPosts && simd_distance(oldBounds.lo, model.extent.lo) > 0.05 &&
              model.mapObjects.contains { simd_distance($0.centre, cardAt) < 0.006 },
              "paused \(paused), card \(model.mapObjects.map(\.centre)) expected \(cardAt)")
        view = previousView
        hub.reanchor()

        // Tracking can continue after a person turns off the optional camera preview.
        t += 3
        hover(SIMD2(-0.25, 0.2))
        hub.watch(now: t)
        check("trackingAloneExpiresPreview", hub.status.receiving && hub.phonePicture == nil && model.deskImage == nil)
        if let image = photo(card: nil) { hub.picture(image, hostTime: t) }
        let resumed = hub.phonePicture != nil && model.deskImage != nil
        hub.newSender()
        check("newPhoneCannotInheritPreview", resumed && hub.phonePicture == nil && model.deskImage == nil)

        // 11. the starter desk: in view, and nothing in it waits for a yes; it never lands on a desk that has something
        let fresh = SurfaceModel(folder: folder, defaults: nil)
        fresh.layStarter()
        let laid = fresh.workspace
        fresh.layStarter()
        let mid = (fresh.extent.lo + fresh.extent.hi) / 2
        check("theStarterDeskNeedsNoYes", laid.regions.count == 4 && laid.mappings.count == 3 && laid.mappings.allSatisfy { !$0.action.needsAuthorization && fresh.mayRun($0).ok }
              && fresh.workspace.regions.count == 4 && laid.regions.contains { $0.kind == .trackpad && $0.shape.contains(mid + SIMD2(-0.06, -0.11)) },
              "\(laid.regions.map(\.name)), \(laid.mappings.count) mappings")

        let cropped = SurfaceModel(folder: folder, defaults: nil)
        cropped.editorSetArea(DeskArea(lo: SIMD2(-0.55, -0.84), hi: SIMD2(-0.15, -0.50)))
        cropped.layStarter()
        check("starterFitsBeforeTheFirstTouch", cropped.workspace.regions.count == 4 &&
              cropped.workspace.regions.allSatisfy { cropped.editorFootprint().contains($0.shape) })
        cropped.startLayout(named: "Small desk")
        cropped.editorSetArea(DeskArea(lo: .zero, hi: SIMD2(0.12, 0.12)))
        cropped.layStarter()
        check("tinyDeskDoesNotInstallUnreachableActions", cropped.workspace.regions.isEmpty &&
              cropped.workspace.mappings.isEmpty && cropped.log.last?.kind == .refused)

        let file = RepoLocator.root()?.appendingPathComponent("apps/AirControlLab/Workspaces/Stage.json")
        let stage = file.flatMap { try? Workspace.decode(Data(contentsOf: $0)) }
        let area = ACSurface.Shape.rect(centre: mid, size: fresh.extent.hi - fresh.extent.lo, angle: 0)
        // At the demo's 32 cm height and 50° tilt, the camera must accept the saved crop.
        let tilt = 50 * Double.pi / 180
        let ahead = SIMD3(0, -sin(tilt), -cos(tilt))
        let demo = SurfaceView(focal: SIMD2(700, 700), centre: SIMD2(480, 360), size: SIMD2(960, 720),
                               worldFromCamera: simd_double4x4(columns: (SIMD4(right, 0), SIMD4(simd_cross(right, ahead), 0),
                                                                        SIMD4(-ahead, 0), SIMD4(0, 0.32, 0, 1))),
                               plane: SIMD4(0, 1, 0, 0))
        check("stageWorkspace", stage.map { w in
            guard let crop = w.deskArea, crop.usable, let frame = DeskFrame.under(demo),
                  let bounds = frame.extent(seenBy: demo),
                  let visible = DeskCoverage(bounds: DeskArea(lo: bounds.lo, hi: bounds.hi),
                                             pictureFromDesk: frame.pictureFromDesk(demo), pixels: demo.size),
                  visible.contains(crop) else { return false }
            return w.name == "Stage" && w.regions.count == 5 && w.mappings.count == 4
                && w.mappings.allSatisfy { !$0.action.needsAuthorization && !$0.isAuthorized }
                && w.regions.allSatisfy {
                    guard case .rect(let c, let size, 0) = $0.shape, simd_reduce_min(size) > 0 else { return false }
                    return area.contains(c - size / 2) && area.contains(c + size / 2)
                        && simd_reduce_min(c - size / 2 - crop.lo) >= 0 && simd_reduce_min(crop.hi - c - size / 2) >= 0
                }
        } ?? false, stage?.regions.map(\.name) ?? [])

        out["pass"] = ok
        return out
    }
}
