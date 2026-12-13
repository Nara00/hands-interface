import Foundation

enum SourceKind: String, CaseIterable, Identifiable {
    case replay, camera, network
    var id: String { rawValue }
    var title: String {
        switch self {
        case .replay: return "Replay"
        case .camera: return "Mac camera"
        case .network: return "iPhone"
        }
    }
    var symbol: String {
        switch self {
        case .replay: return "film.stack"
        case .camera: return "web.camera"
        case .network: return "iphone.gen3.radiowaves.left.and.right"
        }
    }
}

/// A producer of hand packets. Implementations push into the pipeline from their own thread; `start`/`stop`
/// are called on the main thread. Status properties are main-thread observable.
@MainActor protocol HandSource: AnyObject {
    var kind: SourceKind { get }
    /// One line for the UI ("Playing air-flash", "Waiting for iPhone…", "Camera permission denied").
    var status: String { get }
    var isActive: Bool { get }
    func start(pipeline: HandPipeline)
    func stop()
}
