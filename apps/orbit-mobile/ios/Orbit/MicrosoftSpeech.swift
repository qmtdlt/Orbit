import Foundation

struct SpeechVoice: Codable, Equatable, Identifiable {
    let name: String
    let shortName: String
    let locale: String
    var gender: String?
    var id: String { shortName }

    enum CodingKeys: String, CodingKey {
        case name = "LocalName", shortName = "ShortName", locale = "Locale", gender = "Gender"
    }

    static let xiaoxiao = SpeechVoice(name: "晓晓", shortName: "zh-CN-XiaoxiaoNeural", locale: "zh-CN")
}

struct SpeechPreferences: Codable, Equatable {
    static let vaultKey = "reply-speech-settings"
    enum Provider: String, Codable { case system, microsoft, openAI }
    static let openAIVoices = ["marin", "cedar", "alloy", "ash", "ballad", "coral", "echo", "sage", "shimmer", "verse"]
    var provider = Provider.system
    var openAIVoice = "marin"
    var region = ""
    var key = ""
    var voice = SpeechVoice.xiaoxiao

    static func load() throws -> Self {
        try Vault.read(vaultKey) ?? Self()
    }

    func endpoint() throws -> URL {
        let region = region.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard region.range(of: #"\A[a-z][a-z0-9]{0,48}\z"#, options: .regularExpression) != nil else {
            throw OrbitFailure(message: "请输入 Azure 资源的区域标识，例如 eastasia。")
        }
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, key.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            throw OrbitFailure(message: "请输入 Azure 语音资源的密钥。")
        }
        let domain = region.hasPrefix("china") ? "azure.cn" : region.hasPrefix("usgov") ? "azure.us" : "microsoft.com"
        return URL(string: "https://\(region).tts.speech.\(domain)/cognitiveservices")!
    }
}

extension SpeechPreferences {
    // Decode the original two-way switch without losing the saved Azure credentials.
    private enum LegacyKeys: CodingKey { case microsoft }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        if let selected = try values.decodeIfPresent(Provider.self, forKey: .provider) {
            provider = selected
        } else {
            let old = try decoder.container(keyedBy: LegacyKeys.self)
            provider = try old.decode(Bool.self, forKey: .microsoft) ? .microsoft : .system
        }
        openAIVoice = try values.decodeIfPresent(String.self, forKey: .openAIVoice) ?? "marin"
        region = try values.decode(String.self, forKey: .region)
        key = try values.decode(String.self, forKey: .key)
        voice = try values.decode(SpeechVoice.self, forKey: .voice)
    }
}

enum MicrosoftSpeech {
    static let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)

    static func voices(_ settings: SpeechPreferences, session: URLSession = session) async throws -> [SpeechVoice] {
        let request = try request(settings, path: "voices/list")
        let voices = try JSONDecoder().decode([SpeechVoice].self, from: await fetch(request, session: session))
        guard !voices.isEmpty else { throw OrbitFailure(message: "此区域没有返回可用音色。") }
        return voices.sorted {
            func priority(_ voice: SpeechVoice) -> Int {
                if voice.locale == "zh-CN" { return 0 }
                return voice.locale.hasPrefix("zh") ? 1 : 2
            }
            return (priority($0), $0.locale, $0.shortName) < (priority($1), $1.locale, $1.shortName)
        }
    }

    static func audio(_ text: String, settings: SpeechPreferences, session: URLSession = session) async throws -> Data {
        var req = try request(settings, path: "v1")
        req.httpMethod = "POST"
        req.setValue("application/ssml+xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.setValue("audio-24khz-48kbitrate-mono-mp3", forHTTPHeaderField: "X-Microsoft-OutputFormat")
        let voice = settings.voice
        let ssml = """
        <speak version="1.0" xmlns="http://www.w3.org/2001/10/synthesis" xml:lang="\(xml(voice.locale))"><voice name="\(xml(voice.shortName))">\(xml(text))</voice></speak>
        """
        req.httpBody = Data(ssml.utf8)
        return try await fetch(req, session: session)
    }

    private static func request(_ settings: SpeechPreferences, path: String) throws -> URLRequest {
        var req = URLRequest(url: try settings.endpoint().appendingPathComponent(path))
        req.timeoutInterval = 40
        req.setValue(settings.key.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: "Ocp-Apim-Subscription-Key")
        req.setValue("Orbit-iOS", forHTTPHeaderField: "User-Agent")
        return req
    }

    private static func fetch(_ request: URLRequest, session: URLSession) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200 where !data.isEmpty: return data
        case 401, 403: throw OrbitFailure(message: "微软未接受此密钥，请核对密钥与资源区域。")
        case 429: throw OrbitFailure(message: "微软语音额度或请求频率受限，请稍后重试。")
        case 400: throw OrbitFailure(message: "微软无法合成这段语音，请重新选择该区域的音色。")
        default: throw OrbitFailure(message: "微软语音服务暂不可用，请检查区域和网络后重试。")
        }
    }

    private static func xml(_ value: String) -> String {
        let clean = value.unicodeScalars.filter { scalar in
            switch scalar.value {
            case 9, 10, 13, 0x20...0xD7FF, 0xE000...0xFFFD, 0x10000...0x10FFFF: true
            default: false
            }
        }
        return String(clean).replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "'", with: "&apos;")
    }
}
