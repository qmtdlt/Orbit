import AVFoundation
import Observation

@MainActor @Observable final class ReplyReader: NSObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    private let synth = AVSpeechSynthesizer()
    private let network: URLSession
    private var utterance: AVSpeechUtterance?
    private var player: AVAudioPlayer?
    private var download: Task<Void, Never>?
    private var remaining: ArraySlice<String> = []
    private var settings: SpeechPreferences?
    private var ownsAudioSession = false
    private(set) var active: String?
    var error: String?

    init(network: URLSession = MicrosoftSpeech.session) {
        self.network = network
        super.init()
        synth.delegate = self
    }

    func stop() {
        download?.cancel()
        download = nil
        player?.stop()
        player = nil
        remaining = []
        settings = nil
        utterance = nil
        active = nil
        synth.stopSpeaking(at: .immediate)
        if ownsAudioSession {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            ownsAudioSession = false
        }
    }

    func toggle(id: String, text: String, preferences: SpeechPreferences? = nil) {
        let wasActive = active == id
        stop()
        error = nil
        guard !wasActive else { return }
        let spoken = Self.spokenText(text)
        guard !spoken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        do {
            let preferences = try preferences ?? SpeechPreferences.load()
            active = id
            if preferences.microsoft {
                settings = preferences
                remaining = MicrosoftSpeech.chunks(spoken)[...]
                playNext()
            } else {
                let next = AVSpeechUtterance(string: spoken)
                utterance = next
                synth.speak(next)
            }
        } catch { fail(error) }
    }

    static func spokenText(_ markdown: String) -> String {
        guard let content = try? AttributedString(markdown: markdown) else { return markdown }
        var text = ""
        var previousBlock: Int?
        for run in content.runs {
            let block = run.presentationIntent?.components.first?.identity
            if block != previousBlock && !text.isEmpty && !text.hasSuffix("\n") {
                text.append("\n")
            }
            text.append(contentsOf: content[run.range].characters)
            previousBlock = block
        }
        return text
    }

    private func playNext() {
        guard let settings, let part = remaining.popFirst() else { stop(); return }
        download = Task {
            do {
                let audio = try await MicrosoftSpeech.audio(part, settings: settings, session: network)
                try Task.checkCancellation()
                let next = try AVAudioPlayer(data: audio)
                if !ownsAudioSession {
                    let session = AVAudioSession.sharedInstance()
                    try session.setCategory(.playback, mode: .spokenAudio)
                    try session.setActive(true)
                    ownsAudioSession = true
                }
                next.delegate = self
                player = next
                guard next.play() else { throw OrbitFailure(message: "无法播放微软返回的音频。") }
            } catch {
                if !Task.isCancelled { fail(error) }
            }
        }
    }

    private func fail(_ cause: Error) {
        stop()
        error = cause.localizedDescription
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            guard self.player === player else { return }
            if flag { playNext() } else { fail(OrbitFailure(message: "语音播放中断，请重试。")) }
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor in
            if self.player === player { fail(OrbitFailure(message: "无法解码微软返回的音频。")) }
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            if self.utterance === utterance { active = nil; self.utterance = nil }
        }
    }
}
