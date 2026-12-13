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
    private var core: Connection?
    private var prepared: Task<Data, Error>?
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
        prepared?.cancel()
        prepared = nil
        core = nil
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

    func toggle(id: String, text: String, core: Connection? = nil, preferences: SpeechPreferences? = nil) {
        let wasActive = active == id
        stop()
        error = nil
        guard !wasActive else { return }
        let spoken = Self.spokenText(text)
        guard !spoken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        do {
            let preferences = try preferences ?? SpeechPreferences.load()
            active = id
            switch preferences.provider {
            case .openAI, .microsoft:
                settings = preferences
                self.core = core
                remaining = Self.chunks(spoken, openAI: preferences.provider == .openAI)[...]
                playNext()
            case .system:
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

    static func chunks(_ text: String, openAI: Bool = false) -> [String] {
        let breaks = CharacterSet(charactersIn: "。！？.!?\n")
        var parts: [String] = []
        var rest = text[...]
        while !rest.isEmpty {
            // Start playback promptly and keep each subsequent request bounded.
            let limit = openAI ? (parts.isEmpty ? 64 : 160) : 600
            var prefix = rest.prefix(limit)
            // Core counts Unicode scalars. Keep compound emoji together.
            if openAI {
                var count = 0
                prefix = prefix.prefix { character in
                    count += character.unicodeScalars.count
                    return count <= 512
                }
                if prefix.isEmpty { prefix = rest.prefix(1) }
            }
            var end = prefix.endIndex
            if end != rest.endIndex, let cut = prefix.rangeOfCharacter(from: breaks, options: .backwards)
                ?? prefix.rangeOfCharacter(from: .whitespaces, options: .backwards) {
                end = cut.upperBound
            }
            let part = rest[..<end].trimmingCharacters(in: .whitespacesAndNewlines)
            if !part.isEmpty { parts.append(part) }
            rest = rest[end...]
        }
        return parts
    }

    private func prepare(_ part: String, settings: SpeechPreferences) -> Task<Data, Error> {
        Task { [core, network] in
            try Task.checkCancellation()
            if settings.provider == .openAI {
                guard let core else { throw OrbitFailure(message: "请先连接配置了 OpenAI 语音的电脑。") }
                return try await core.speech(part, voice: settings.openAIVoice)
            }
            return try await MicrosoftSpeech.audio(part, settings: settings, session: network)
        }
    }

    private func playNext() {
        guard let settings, let part = remaining.popFirst() else { stop(); return }
        let clip = prepared ?? prepare(part, settings: settings)
        prepared = clip
        download = Task {
            do {
                let audio = try await clip.value
                try Task.checkCancellation()
                prepared = nil
                let next = try AVAudioPlayer(data: audio)
                if !ownsAudioSession {
                    let session = AVAudioSession.sharedInstance()
                    try session.setCategory(.playback, mode: .spokenAudio)
                    try session.setActive(true)
                    ownsAudioSession = true
                }
                next.delegate = self
                player = next
                guard next.play() else { throw OrbitFailure(message: "无法播放朗读音频。") }
                // Only one passage ahead. stop() cancels pending synthesis as well as playback.
                if settings.provider == .openAI, let upcoming = remaining.first {
                    prepared = prepare(upcoming, settings: settings)
                }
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
            if self.player === player { fail(OrbitFailure(message: "无法解码朗读音频。")) }
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            if self.utterance === utterance { active = nil; self.utterance = nil }
        }
    }
}
