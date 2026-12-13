// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ACTrackingCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "ACTrackingCore", targets: ["ACTrackingCore"]),
        .library(name: "ACTracking", targets: ["ACTracking"]),
        .library(name: "ACWire", targets: ["ACWire"]),
        .library(name: "ACInteraction", targets: ["ACInteraction"]),
        .library(name: "ACSurface", targets: ["ACSurface"]),
        .library(name: "ACSurfaceVision", targets: ["ACSurfaceVision"]),
        .executable(name: "actrack-replay", targets: ["actrack-replay"]),
        .executable(name: "acwire-send", targets: ["acwire-send"]),
    ],
    targets: [
        // Pure logic: no images, no Core ML. Bit-exact port of the Python specification.
        .target(name: "ACTrackingCore"),
        // Image path: crops from camera or decoded frames, Core ML calls, the per-frame sequence.
        .target(name: "ACTracking", dependencies: ["ACTrackingCore", "ACWire"]),
        // Wire format between the sensor (iPhone) and the host (Mac), and recorded streams.
        .target(name: "ACWire"),
        // Pointer, pinch and two-hand gestures from the packet stream. No UI, no networking.
        .target(name: "ACInteraction", dependencies: ["ACWire"]),
        // The desk as an interface: what a surface sensor reports, regions and things, the trackpad made of a
        // piece of desk, mappings and actions. Pure logic: no camera, no microphone, no UI, nothing posted.
        .target(name: "ACSurface", dependencies: ["ACWire"]),
        // Surface Mode's eyes: the desk seen from above, what was put on it (empty-desk model), stable ids, the turn of
        // a thing, knowing a thing again, its text. Vision, Core Image, Accelerate; no camera, no UI.
        .target(name: "ACSurfaceVision", dependencies: ["ACSurface"]),
        // macOS tool: one frame in, one record out, so the Python benchmark can drive the Swift tracker
        // on recorded footage exactly as it drives every other tracker.
        .executableTarget(name: "actrack-replay", dependencies: ["ACTracking"]),
        // macOS tool: replays a recorded track over the network, to exercise the host without a phone.
        .executableTarget(name: "acwire-send", dependencies: ["ACWire"]),
        // macOS tool: a measuring host. Logs when each packet reached the network stack and the program.
        .executableTarget(name: "acwire-recv", dependencies: ["ACWire"]),
        // macOS tool: a recorded Surface session through the geometry and the contact decision; a CSV of every
        // fingertip and a summary to set the thresholds by.
        .executableTarget(name: "acsurface-dump", dependencies: ["ACSurface", "ACWire"]),
        // macOS tool: a recorded packet stream through the interaction engine; prints the events as JSON.
        .executableTarget(name: "acrec-stats", dependencies: ["ACInteraction", "ACWire"]),
        .testTarget(
            name: "ACTrackingCoreTests",
            dependencies: ["ACTrackingCore"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(name: "ACTrackingTests", dependencies: ["ACTracking", "ACTrackingCore"]),
        .testTarget(name: "ACInteractionTests", dependencies: ["ACInteraction", "ACWire"]),
        .testTarget(name: "ACSurfaceTests", dependencies: ["ACSurface", "ACWire"]),
        .testTarget(name: "ACSurfaceVisionTests", dependencies: ["ACSurfaceVision", "ACSurface"]),
    ]
)
