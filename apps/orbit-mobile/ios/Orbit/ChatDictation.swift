import AVFoundation
import Speech
import SwiftUI

// A clip belongs to one composer. Keep the original for a retry, including
// when the network drops, but never include it in a draft or chat history.
private final class DictationClip: Sendable {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("orbit-dictation-" + UUID().uuidString + ".m4a")

    deinit { try? FileManager.default.removeItem(at: url) }

    func audio() async throws -> Data {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, size <= 20 << 20 else {
            throw OrbitFailure(message: "录音为空或超过 20 MiB。")
        }
        return try Data(contentsOf: url, options: .mappedIfSafe)
    }
}

@MainActor @Observable final class ChatDictation {
    enum Phase: Equatable {
        case idle, authorizing, recording, transcribing, recognizing, failed(String)
    }

    private(set) var phase = Phase.idle
    private(set) var levels: [CGFloat] = []
    private var recorder: AVAudioRecorder?
    private var previousAudio: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?
    private var clip: DictationClip?
    private var work: Task<Void, Never>?

    func begin(stopReading: @escaping () -> Void, onNotice: @escaping (String) -> Void) {
        guard phase == .idle else { return }
        phase = .authorizing
        work = Task {
            let permission = AVAudioApplication.shared.recordPermission
            let allowed = permission == .undetermined ? await AVAudioApplication.requestRecordPermission() : permission == .granted
            guard !Task.isCancelled else { return }
            guard allowed else {
                cancel()
                onNotice("请在系统设置中允许 Orbit 使用麦克风。")
                return
            }
            stopReading()
            do {
                try startRecording()
            } catch {
                cancel()
                onNotice("录音启动失败，请检查麦克风和可用空间。")
            }
        }
    }

    private func startRecording() throws {
        let audio = AVAudioSession.sharedInstance()
        previousAudio = (audio.category, audio.mode, audio.categoryOptions)
        try audio.setCategory(.record, mode: .default, options: [.allowBluetoothHFP])
        try audio.setActive(true)
        let file = DictationClip()
        clip = file
        let recorder = try AVAudioRecorder(url: file.url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 24_000,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 48_000
        ])
        self.recorder = recorder
        recorder.isMeteringEnabled = true
        guard recorder.prepareToRecord() else { throw OrbitFailure(message: "无法创建录音。") }
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: file.url.path)
        guard recorder.record() else { throw OrbitFailure(message: "无法开始录音。") }
        phase = .recording
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        work = Task { [weak self] in
            var samples = 0
            while !Task.isCancelled {
                guard let self, recorder.isRecording else {
                    self?.interrupt()
                    return
                }
                recorder.updateMeters()
                let level = CGFloat((recorder.averagePower(forChannel: 0) + 55) / 48)
                self.levels.append(min(1, max(0, level)))
                if self.levels.count > 128 { self.levels.removeFirst() }
                // Leave room for the M4A index written by stop().
                samples += 1
                if samples.isMultiple(of: 32),
                   let size = try? file.url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                   size >= 19 << 20 {
                    self.stopCapture()
                    self.phase = .failed("录音已达上传长度上限，已保留录制内容。")
                    return
                }
                do { try await Task.sleep(for: .milliseconds(60)) } catch { return }
            }
        }
    }

    // An explicit tap on the arrow is the only way to send automatically.
    // Retries always return an editable draft.
    func finish(using core: Connection, onDevice: Bool = false, onText: @escaping (String) -> Void) {
        guard let clip else { return }
        let retry: Bool
        switch phase {
        case .recording:
            retry = false
            guard recorder?.isRecording == true else { interrupt(); return }
            let duration = recorder?.currentTime ?? 0
            work?.cancel()
            stopCapture()
            guard duration >= 0.25 else {
                phase = .failed("录音太短，请取消后重新录音。")
                return
            }
        case .failed: retry = true
        default: return
        }
        phase = onDevice ? .recognizing : .transcribing
        work = Task {
            do {
                try Task.checkCancellation()
                let result = if onDevice {
                    try await recognize(clip)
                } else {
                    try await transcribe(clip, using: core, retry: retry)
                }
                try Task.checkCancellation()
                let text = result.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { throw OrbitFailure(message: "没有识别到语音。") }
                cancel()
                onText(text)
            } catch {
                guard !Task.isCancelled else { return }
                phase = .failed((error as? OrbitFailure)?.message ?? "转写失败，录音已保留。")
            }
        }
    }

    private func transcribe(_ clip: DictationClip, using core: Connection, retry: Bool) async throws -> String {
        do {
            if core.hostInfo["transcription"] != "1" {
                _ = try await core.refreshHost(force: retry)
            }
            try Task.checkCancellation()
            if core.hostInfo["transcription"] == "1" {
                let data = try await clip.audio()
                try Task.checkCancellation()
                return try await core.transcribe(data)
            }
        } catch is URLError {
            // Never repeat a paid upload after a transport error.
            try Task.checkCancellation()
        }
        return try await recognize(clip)
    }

    // Only ask for speech recognition permission if the phone actually needs
    // to transcribe the file. Never forward the backup recording to Apple.
    private func recognize(_ clip: DictationClip) async throws -> String {
        phase = .recognizing
        var status = SFSpeechRecognizer.authorizationStatus()
        if status == .notDetermined {
            status = await withCheckedContinuation { reply in
                SFSpeechRecognizer.requestAuthorization { reply.resume(returning: $0) }
            }
        }
        try Task.checkCancellation()
        guard status == .authorized else {
            throw OrbitFailure(message: "使用本机识别需要在系统设置中允许语音识别。")
        }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")),
              recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
            throw OrbitFailure(message: "本机中文识别不可用，请连接电脑后重试。")
        }
        let request = SFSpeechURLRecognitionRequest(url: clip.url)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.contextualStrings = ["Orbit", "Codex", "Antigravity", "GitHub", "Tailscale", "SwiftUI", "OpenAI", "commit", "push"]
        let (results, sink) = AsyncThrowingStream<String, Error>.makeStream()
        let recognition = recognizer.recognitionTask(with: request) { result, error in
            if let result, result.isFinal {
                sink.yield(result.bestTranscription.formattedString)
                sink.finish()
            } else if error != nil {
                sink.finish(throwing: OrbitFailure(message: "本机未能识别这段录音。"))
            }
        }
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(75)) } catch { return }
            sink.finish(throwing: OrbitFailure(message: "本机识别超时。"))
        }
        defer {
            timeout.cancel()
            recognition.cancel()
            withExtendedLifetime(recognizer) {}
        }
        var iterator = results.makeAsyncIterator()
        return try await iterator.next() ?? ""
    }

    private func stopCapture() {
        recorder?.stop()
        recorder = nil
        if let (category, mode, options) = previousAudio {
            let audio = AVAudioSession.sharedInstance()
            try? audio.setActive(false, options: .notifyOthersOnDeactivation)
            try? audio.setCategory(category, mode: mode, options: options)
            previousAudio = nil
        }
    }

    func interrupt() {
        switch phase {
        case .idle, .failed: return
        case .authorizing: cancel()
        case .recording, .transcribing, .recognizing:
            work?.cancel()
            stopCapture()
            phase = .failed("语音输入已中断，录音已保留。")
        }
    }

    func cancel() {
        work?.cancel()
        work = nil
        stopCapture()
        clip = nil
        levels = []
        phase = .idle
    }
}

struct ChatDictationBar: View {
    let dictation: ChatDictation
    let accent: Color
    let canSend: Bool
    let stop: () -> Void
    let send: () -> Void
    let recognizeLocally: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if case let .failed(message) = dictation.phase {
                Text(message).font(.footnote).foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14).padding(.top, 6)
            }
            HStack(spacing: 2) {
                Button(action: dictation.cancel) {
                    Image(systemName: "xmark").font(.body.weight(.medium))
                        .frame(width: 32, height: 32).background(.quaternary, in: Circle())
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("取消语音输入")
                switch dictation.phase {
                case .recording:
                    RecordingWaveform(dictation: dictation, accent: accent)
                    Button(action: stop) {
                        Image(systemName: "stop.fill").font(.subheadline)
                            .frame(width: 32, height: 32).background(.quaternary, in: Circle())
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel("停止录音并转成草稿")
                    Button(action: send) {
                        Image(systemName: "arrow.up").font(.title3.weight(.semibold))
                            .foregroundStyle(Color(uiColor: .systemBackground))
                            .frame(width: 32, height: 32)
                            .background(canSend ? accent : Color(uiColor: .tertiaryLabel), in: Circle())
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel("转写后发送")
                    .disabled(!canSend)
                case .failed:
                    Spacer(minLength: 0)
                    Button("本机识别", action: recognizeLocally)
                        .frame(minHeight: 44).padding(.horizontal, 8)
                    Button("重试转写", action: stop)
                        .fontWeight(.semibold).foregroundStyle(accent)
                        .frame(minHeight: 44).padding(.horizontal, 10)
                case .authorizing, .transcribing, .recognizing:
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(progressLabel).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity).padding(.trailing, 44)
                case .idle:
                    EmptyView()
                }
            }
            .font(.subheadline)
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 2)
    }

    private var progressLabel: String {
        switch dictation.phase {
        case .authorizing: "正在开启麦克风…"
        case .recognizing: "正在本机识别…"
        default: "正在转文字…"
        }
    }
}

private struct RecordingWaveform: View {
    let dictation: ChatDictation
    let accent: Color

    var body: some View {
        let levels = dictation.levels
        Canvas { context, size in
            let count = min(128, max(1, Int(size.width / 5)))
            let step = size.width / CGFloat(count)
            var bars = Path()
            for column in 0..<count {
                let index = levels.count - count + column
                let level = index < 0 ? 0 : levels[index]
                let height = 3 + level * (size.height - 3)
                let rect = CGRect(x: (CGFloat(column) + 0.5) * step - 1, y: (size.height - height) / 2,
                                  width: 2, height: height)
                bars.addRoundedRect(in: rect, cornerSize: CGSize(width: 1, height: 1))
            }
            context.fill(bars, with: .foreground)
        }
        .frame(maxWidth: .infinity).frame(height: 28)
        .foregroundStyle(accent.opacity(0.85))
        .accessibilityLabel("正在录音")
    }
}
