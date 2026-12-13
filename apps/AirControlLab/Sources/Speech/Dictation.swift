import AVFoundation
import Foundation
import Speech

/// What a speech recogniser is doing.
enum DictationState: Equatable {
    case idle
    /// Waiting for the person to answer the microphone or speech-recognition prompt.
    case askingPermission
    case listening
    /// It will not listen, and why (in words the person can act on).
    case unavailable(String)
}

/// A recogniser as the rest of the app sees it, so that what is built on it (the Reader's notes, typing into other
/// apps later) can be checked with a scripted stand-in. All on the main thread.
@MainActor protocol SpeechRecognizing: AnyObject {
    var state: DictationState { get }
    /// Start listening. `onText` gets the whole text heard so far each time it changes, and `true` once it is final
    /// (the recogniser decided it is over, or failed after hearing something). Starting again stops the earlier
    /// session; its callback is never called again.
    func start(onText: @escaping (String, Bool) -> Void)
    /// Stop listening now. No callback after this.
    func stop()
}

/// Dictation on this Mac only: `SFSpeechRecognizer` with `requiresOnDeviceRecognition`, fed by `AVAudioEngine`.
///
/// * Audio never goes to a server: where the language has no on-device model, it does not start and says why.
/// * Language: the system's; en-US when the system's language has no recogniser at all.
/// * The microphone and speech-recognition prompts appear only from `start` (a person asking to dictate), never at
///   launch; in an automated run (`--selftest`, `--snapshot`, `--quit`) it does not start at all.
@MainActor @Observable final class Dictation: SpeechRecognizing {
    static let shared = Dictation()

    private(set) var state: DictationState = .idle
    /// The recogniser's language (BCP 47), once one was chosen.
    private(set) var language = ""

    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var request: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var task: SFSpeechRecognitionTask?
    @ObservationIgnored private var onText: ((String, Bool) -> Void)?
    /// Bumped by every start and stop: callbacks of an earlier session are dropped.
    @ObservationIgnored private var session = 0
    @ObservationIgnored private var heard = ""

    private init() {}

    static var isAutomatedRun: Bool {
        let o = LaunchOptions.current
        return o.selftest != nil || o.snapshot != nil || o.quit
    }

    /// The system language's recogniser, or en-US's when the system language has none.
    static func recognizer() -> SFSpeechRecognizer? {
        SFSpeechRecognizer(locale: Locale.current) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    }

    func start(onText: @escaping (String, Bool) -> Void) {
        stop()
        session += 1
        let s = session
        self.onText = onText
        heard = ""
        guard !Self.isAutomatedRun else { state = .unavailable("Dictation does not start in an automated run."); return }
        guard let recognizer = Self.recognizer() else { state = .unavailable("Speech recognition is not available on this Mac."); return }
        language = recognizer.locale.identifier
        let name = Locale.current.localizedString(forIdentifier: language) ?? language
        guard recognizer.supportsOnDeviceRecognition else {
            state = .unavailable("Dictation in \(name) is not installed on this Mac, and Air Control does not send your voice to a server. "
                                 + "Turn on Dictation in System Settings › Keyboard to download it.")
            return
        }
        state = .askingPermission
        Self.authorize { [weak self] reason in
            guard let self, self.session == s else { return }
            if let reason { self.state = .unavailable(reason); return }
            guard recognizer.isAvailable else { self.state = .unavailable("Speech recognition is busy or off right now."); return }
            self.begin(recognizer, session: s)
        }
    }

    func stop() {
        session += 1
        onText = nil
        if let engine {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
        }
        request?.endAudio()
        task?.cancel()
        engine = nil; request = nil; task = nil
        if state != .idle { state = .idle }
    }

    // MARK: -

    /// Speech recognition, then the microphone; asks for what is not decided yet. `done(nil)` when both are allowed.
    private static func authorize(_ done: @escaping @MainActor (String?) -> Void) {
        func microphone() {
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized: done(nil)
            case .notDetermined:
                AVCaptureDevice.requestAccess(for: .audio) { ok in
                    DispatchQueue.main.async { MainActor.assumeIsolated { done(ok ? nil : Self.micDenied) } }
                }
            default: done(micDenied)
            }
        }
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: microphone()
        case .notDetermined:
            SFSpeechRecognizer.requestAuthorization { status in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        if status == .authorized { microphone() } else { done(Self.speechDenied) }
                    }
                }
            }
        default: done(speechDenied)
        }
    }
    private static let speechDenied = "Speech recognition is not allowed for Air Control Lab (System Settings › Privacy & Security › Speech Recognition)."
    private static let micDenied = "The microphone is not allowed for Air Control Lab (System Settings › Privacy & Security › Microphone)."

    private func begin(_ recognizer: SFSpeechRecognizer, session s: Int) {
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true          // never a server
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { state = .unavailable("There is no microphone input."); return }
        input.installTap(onBus: 0, bufferSize: 1024, format: format, block: Self.tap(request))
        engine.prepare()
        do { try engine.start() } catch {
            input.removeTap(onBus: 0)
            state = .unavailable("The microphone did not start: \(error.localizedDescription)")
            return
        }
        self.engine = engine
        self.request = request
        task = recognizer.recognitionTask(with: request, resultHandler: Self.results { [weak self] text, final, failure in
            self?.deliver(text, final: final, failure: failure, session: s)
        })
        state = .listening
    }

    private func deliver(_ text: String?, final: Bool, failure: String?, session s: Int) {
        guard s == session else { return }
        if let text, text != heard { heard = text; onText?(text, false) }
        guard final else { return }
        let callback = onText
        let heardSomething = !heard.isEmpty
        stop()
        if heardSomething { callback?(heard, true) } else {
            callback?("", true)
            if let failure { state = .unavailable(failure) }
        }
    }

    /// Off the main thread: the audio tap.
    nonisolated private static func tap(_ request: SFSpeechAudioBufferRecognitionRequest) -> AVAudioNodeTapBlock {
        { buffer, _ in request.append(buffer) }
    }

    /// Off the main thread: the recogniser's results, handed to the main thread.
    nonisolated private static func results(_ deliver: @escaping @MainActor (String?, Bool, String?) -> Void)
        -> (SFSpeechRecognitionResult?, Error?) -> Void {
        { result, error in
            let text = result?.bestTranscription.formattedString
            let final = (result?.isFinal ?? false) || error != nil
            let failure = error.map { ($0 as NSError).localizedDescription }
            DispatchQueue.main.async { MainActor.assumeIsolated { deliver(text, final, failure) } }
        }
    }
}
