import AVFoundation
import Speech
import SwiftUI

@MainActor @Observable final class ChatDictation {
    enum Phase { case idle, authorizing, recording, finishing }
    private(set) var phase = Phase.idle
    private(set) var preview = ""
    var cancelling = false

    var hint: String {
        switch phase {
        case .idle: ""
        case .authorizing: "请允许麦克风和语音识别"
        case .recording: cancelling ? "松开取消" : "松开转文字，上滑取消"
        case .finishing: "正在整理文字…"
        }
    }

    private var sessionID = UUID()
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognition: SFSpeechRecognitionTask?
    private var recognizer: SFSpeechRecognizer?
    private var previousAudio: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?
    private var finishTimeout: Task<Void, Never>?
    private var completedWhileHolding = false
    private var onText: ((String) -> Void)?
    private var onNotice: ((String) -> Void)?

    func begin(stopReading: () -> Void, onText: @escaping (String) -> Void, onNotice: @escaping (String) -> Void) {
        guard phase == .idle else { return }
        let id = UUID()
        sessionID = id
        self.onText = onText
        self.onNotice = onNotice

        let microphone = AVAudioApplication.shared.recordPermission
        let speech = SFSpeechRecognizer.authorizationStatus()
        guard microphone == .granted, speech == .authorized else {
            phase = .authorizing
            Task {
                let micAllowed = microphone == .undetermined ? await AVAudioApplication.requestRecordPermission() : microphone == .granted
                guard sessionID == id else { return }
                var status = speech
                if micAllowed && status == .notDetermined {
                    status = await withCheckedContinuation { reply in
                        SFSpeechRecognizer.requestAuthorization { reply.resume(returning: $0) }
                    }
                }
                guard sessionID == id else { return }
                fail(micAllowed && status == .authorized ? "权限已开启，请重新按住输入框说话。" : "语音输入需要麦克风和语音识别权限，请在系统设置中为 Orbit 开启。")
            }
            return
        }

        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")), recognizer.isAvailable else {
            fail("系统中文语音识别暂不可用，请稍后再试。")
            return
        }
        stopReading()
        do {
            let audio = AVAudioSession.sharedInstance()
            previousAudio = (audio.category, audio.mode, audio.categoryOptions)
            try audio.setCategory(.record, mode: .measurement)
            try audio.setActive(true)

            let engine = AVAudioEngine()
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                throw OrbitFailure(message: "当前麦克风不可用，请检查音频输入。")
            }
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
            request.shouldReportPartialResults = true
            request.contextualStrings = ["Orbit", "Codex", "GitHub", "commit", "push"]
            Self.installMicrophoneTap(input, format: format, request: request)
            self.engine = engine
            self.request = request
            self.recognizer = recognizer
            recognition = recognizer.recognitionTask(with: request) { [weak self] result, error in
                let text = result?.bestTranscription.formattedString
                let final = result?.isFinal == true
                Task { @MainActor in
                    guard let self, self.sessionID == id, !self.completedWhileHolding else { return }
                    if let text { self.preview = text }
                    if final {
                        self.stopCapture()
                        if self.phase == .finishing { self.commit() }
                        else { self.completedWhileHolding = true }
                    } else if error != nil {
                        self.fail("语音识别中断或未听清，请重新按住说话。")
                    }
                }
            }
            engine.prepare()
            try engine.start()
            phase = .recording
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        } catch {
            fail(error.localizedDescription)
        }
    }

    // The audio engine invokes the tap on its render thread.
    private nonisolated static func installMicrophoneTap(_ input: AVAudioInputNode, format: AVAudioFormat,
                                                         request: SFSpeechAudioBufferRecognitionRequest) {
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
        }
    }

    func release(cancelled: Bool) {
        guard phase == .recording else { return }
        if cancelled { cancel(); return }
        if completedWhileHolding { commit(); return }
        phase = .finishing
        stopCapture()
        let id = sessionID
        finishTimeout = Task {
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            if sessionID == id { commit() }
        }
    }

    private func commit() {
        let text = preview.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { fail("没有识别到文字，请重新按住说话。"); return }
        let deliver = onText
        cancel()
        deliver?(text)
    }

    private func fail(_ message: String) {
        let notify = onNotice
        cancel()
        notify?(message)
    }

    private func stopCapture() {
        if let engine {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
            self.engine = nil
            request?.endAudio()
        }
        if let (category, mode, options) = previousAudio {
            let audio = AVAudioSession.sharedInstance()
            try? audio.setActive(false, options: .notifyOthersOnDeactivation)
            try? audio.setCategory(category, mode: mode, options: options)
            previousAudio = nil
        }
    }

    func cancel() {
        sessionID = UUID()
        finishTimeout?.cancel()
        finishTimeout = nil
        stopCapture()
        recognition?.cancel()
        recognition = nil
        request = nil
        recognizer = nil
        onText = nil
        onNotice = nil
        completedWhileHolding = false
        cancelling = false
        preview = ""
        phase = .idle
    }
}

// The text field stays mounted for keyboard focus. This surface only handles
// touches while the empty composer is unfocused.
struct DictationTouchSurface: UIViewRepresentable {
    let type: () -> Void
    let begin: () -> Void
    let drag: (Bool) -> Void
    let release: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap))
        let hold = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.hold(_:)))
        hold.minimumPressDuration = 0.35
        tap.require(toFail: hold)
        view.addGestureRecognizer(tap)
        view.addGestureRecognizer(hold)
        return view
    }
    func updateUIView(_ view: UIView, context: Context) { context.coordinator.surface = self }

    @MainActor final class Coordinator: NSObject {
        var surface: DictationTouchSurface
        private var startY: CGFloat = 0
        init(_ surface: DictationTouchSurface) { self.surface = surface }
        @objc func tap() { surface.type() }
        @objc func hold(_ gesture: UILongPressGestureRecognizer) {
            let y = gesture.location(in: gesture.view?.window).y
            switch gesture.state {
            case .began: startY = y; surface.begin()
            case .changed: surface.drag(y < startY - 48)
            case .ended: surface.release(y < startY - 48)
            case .cancelled, .failed: surface.release(true)
            default: break
            }
        }
    }
}
