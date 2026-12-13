import SwiftUI

/// Air Control hardware probe.
///
/// Driven from the host with launch arguments, e.g.
///   xcrun devicectl device process launch --console --device <id> dev.aircontrol.ACProbe -- formats coreml
/// Probes run in the order given, print one `ACPROBE_JSON {...}` line each, then the app exits
/// (unless `stay` is passed). With no arguments it only shows the available probes.
@main
struct ACProbeApp: App {
    @StateObject private var model = ProbeModel()

    var body: some Scene {
        WindowGroup {
            ScrollView {
                Text(model.log).font(.system(size: 11, design: .monospaced)).frame(maxWidth: .infinity, alignment: .leading).padding()
            }
            .safeAreaInset(edge: .top) {
                if !model.surfaceStatus.isEmpty {
                    Text(model.surfaceStatus).font(.callout.monospacedDigit()).padding(8)
                }
            }
            .onAppear {
                UIApplication.shared.isIdleTimerDisabled = true
                model.start()
            }
        }
    }
}

final class ProbeModel: ObservableObject {
    @Published var log = "ACProbe\n"
    @Published var surfaceStatus = ""
    private var started = false

    func append(_ s: String) {
        DispatchQueue.main.async { self.log += s + "\n" }
    }

    func start() {
        guard !started else { return }
        started = true
        Report.log = { [weak self] s in self?.append(s) }
        // Keep the current line visible even when the Mac cannot read the phone's files.
        SurfaceProbe.showStatus = { [weak self] s in
            DispatchQueue.main.async { self?.surfaceStatus = s }
        }
        let args = Array(CommandLine.arguments.dropFirst())
        guard !args.isEmpty else {
            append("no probe requested. probes: formats | coreml[:filter] | capture:<spec> | stream[:<spec>] | surface[:<spec>] | stay")
            return
        }
        Thread.detachNewThread {
            // Thread.qualityOfService cannot be changed once a thread runs; set the class on the pthread itself.
            pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
            var stay = false
            for arg in args {
                let parts = arg.split(separator: ":", maxSplits: 1).map(String.init)
                switch parts[0] {
                case "formats":
                    FormatProbe.run()
                case "coreml":
                    CoreMLBench.run(spec: .parse(parts.count > 1 ? parts[1] : nil))
                case "capture":
                    CaptureProbe.run(spec: parts.count > 1 ? parts[1] : "")
                case "stream":
                    StreamProbe.run(spec: parts.count > 1 ? parts[1] : "")
                case "surface":
                    SurfaceProbe.run(spec: parts.count > 1 ? parts[1] : "")
                case "surface-stop":
                    SurfaceProbe.publish("stopped", "Desk stopped")
                case "stay":
                    stay = true
                case "run":
                    if parts.count > 1 { Report.runID = parts[1] }
                default:
                    Report.note("unknown probe \(arg)")
                }
            }
            Report.done()
            Report.note("ACPROBE_DONE")
            if !stay {
                Thread.sleep(forTimeInterval: 0.5)
                exit(0)
            }
        }
    }
}
