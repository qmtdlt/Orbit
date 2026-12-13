import XCTest
@testable import Orbit

final class MicrosoftSpeechTests: XCTestCase {
    @MainActor func testSpeechUsesRenderedMarkdown() {
        XCTAssertEqual(ReplyReader.spokenText("# 进展\n\n- **已完成**第一项。\n- 查看[报告](https://example.org/report)。"),
                       "进展\n已完成第一项。\n查看报告。")
    }

    func testNarratesOnlyNewAssistantTextInDisplayOrder() {
        var narration = ReplyNarration()
        let history = Message(id: "old", role: "assistant", text: "历史消息")
        narration.observe([history], baseline: true)
        let progress = Message(id: "progress", role: "assistant", text: "正在检查输入框。")
        let result = Message(id: "result", role: "assistant", text: "已经修好。")
        narration.observe([history, Message(id: "q", role: "user", text: "请检查"),
                           Message(id: "tool-image/1", role: "assistant", text: "工具附件"),
                           Message(id: "step", role: "tool", text: "执行命令"),
                           progress, result])
        XCTAssertEqual(narration.pop()?.text, progress.text)
        XCTAssertEqual(narration.pop()?.text, result.text)
        narration.observe([progress, result])
        XCTAssertNil(narration.pop())
    }

    func testStreamAndHistoryCoalesceWithoutRepeatingSpokenText() {
        var narration = ReplyNarration()
        func reply(_ text: String) -> Message { Message(id: "same", role: "assistant", text: text) }
        narration.observe([reply("第"), reply("第一句。"), reply("第")])
        XCTAssertEqual(narration.pop()?.text, "第一句。")
        narration.observe([reply("第一句。第二句。"), reply("第一句。")])
        XCTAssertEqual(narration.pop()?.text, "第二句。")
        narration.observe([reply("第一句。第二句。")])
        XCTAssertNil(narration.pop())
    }

    @MainActor func testPlaysAudioAndStopsOnSecondTap() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SpeechFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let reader = ReplyReader(network: session)
        let settings = SpeechPreferences(provider: .microsoft, region: "westus", key: "fixture")
        reader.toggle(id: "reply", text: String(repeating: "好", count: 1000), preferences: settings)
        XCTAssertEqual(reader.active, "reply")
        for _ in 0..<150 where reader.active != nil { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertNil(reader.active)
        XCTAssertNil(reader.error)
        reader.toggle(id: "reply", text: "你好", preferences: settings)
        reader.toggle(id: "reply", text: "你好", preferences: settings)
        XCTAssertNil(reader.active)
        XCTAssertNil(reader.error)
    }

    func testVoiceListAndSynthesisUseSelectedRegionKeyAndVoice() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SpeechFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        var settings = SpeechPreferences(provider: .microsoft, region: " EastAsia ", key: "fixture")
        let voices = try await MicrosoftSpeech.voices(settings, session: session)
        XCTAssertEqual(voices.map(\.name), ["云希", "Jenny"])
        settings.voice = try XCTUnwrap(voices.first)
        let audio = try await MicrosoftSpeech.audio("A < B & C", settings: settings, session: session)
        XCTAssertEqual(audio, Data("fixture audio".utf8))
        settings.key = "invalid"
        do {
            _ = try await MicrosoftSpeech.voices(settings, session: session)
            XCTFail("Invalid credentials should surface an error")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("密钥"))
        }
    }

    @MainActor func testChunkLongRepliesWithoutLosingTextOrSplittingEmoji() {
        let sentence = String(repeating: "你好👨‍👩‍👦", count: 135) + "。"
        let longWord = String(repeating: "A", count: 1350)
        let parts = ReplyReader.chunks(sentence + sentence + longWord)
        XCTAssertEqual(parts.first, sentence)
        XCTAssertEqual(parts.joined(), sentence + sentence + longWord)
        XCTAssertTrue(parts.allSatisfy { !$0.isEmpty && $0.count <= 600 })
        XCTAssertTrue(ReplyReader.chunks(" \n ").isEmpty)
    }

    func testExistingSpeechSettingsSurviveProviderChange() throws {
        let previous = Data(#"{"microsoft":true,"region":"eastasia","key":"fixture","voice":{"LocalName":"晓晓","ShortName":"zh-CN-XiaoxiaoNeural","Locale":"zh-CN"}}"#.utf8)
        var settings = try JSONDecoder().decode(SpeechPreferences.self, from: previous)
        XCTAssertEqual(settings.provider, .microsoft)
        XCTAssertEqual(settings.openAIVoice, "marin")
        settings.provider = .openAI
        settings.openAIVoice = "cedar"
        let restored = try JSONDecoder().decode(SpeechPreferences.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(restored, settings)
        XCTAssertEqual(restored.key, "fixture")
        XCTAssertEqual(restored.voice, .xiaoxiao)
        XCTAssertEqual(SpeechPreferences().provider, .system)
    }

    @MainActor func testOpenAIChunksKeepWholeCharactersAndBoundTheFirstRequest() {
        let text = "第一句。" + String(repeating: "👨‍👩‍👦", count: 250) + "结束。"
        let clips = ReplyReader.chunks(text, openAI: true)
        XCTAssertEqual(clips.first, "第一句。")
        XCTAssertTrue(clips.allSatisfy { !$0.isEmpty && $0.count <= 160 && $0.unicodeScalars.count <= 512 })
        XCTAssertEqual(clips.joined(), text)
        XCTAssertNil(OrbitHTTP.readTimeout("v1/speech", body: ["text": "你好", "voice": "marin"]))
    }

    func testRegionCannotRedirectCredentials() throws {
        for input in ["", "eastus.example.org", "bad/path", "eastus@bad.example"] {
            XCTAssertThrowsError(try SpeechPreferences(region: input, key: "fixture").endpoint())
        }
        XCTAssertEqual(try SpeechPreferences(region: "chinaeast2", key: "fixture").endpoint().host, "chinaeast2.tts.speech.azure.cn")
    }
}

private final class SpeechFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        if url.host == "westus.tts.speech.microsoft.com" {
            do {
                let asset = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "silence", withExtension: "mp3"))
                let audio = try Data(contentsOf: asset)
                client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "audio/mpeg"])!, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: audio)
                client?.urlProtocolDidFinishLoading(self)
            } catch { client?.urlProtocol(self, didFailWithError: error) }
            return
        }
        XCTAssertEqual(url.host, "eastasia.tts.speech.microsoft.com")
        let status = request.value(forHTTPHeaderField: "Ocp-Apim-Subscription-Key") == "fixture" ? 200 : 401
        let data: Data
        if url.path.hasSuffix("/voices/list") {
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(url.path, "/cognitiveservices/voices/list")
            data = Data(#"[{"LocalName":"Jenny","ShortName":"en-US-JennyNeural","Locale":"en-US"},{"LocalName":"云希","ShortName":"zh-CN-YunxiNeural","Locale":"zh-CN"}]"#.utf8)
        } else {
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(url.path, "/cognitiveservices/v1")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Microsoft-OutputFormat"), "audio-24khz-48kbitrate-mono-mp3")
            var body = request.httpBody ?? Data()
            if let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var bytes = [UInt8](repeating: 0, count: 1024)
                var count = stream.read(&bytes, maxLength: bytes.count)
                while count > 0 {
                    body.append(contentsOf: bytes.prefix(count))
                    count = stream.read(&bytes, maxLength: bytes.count)
                }
            }
            let ssml = String(decoding: body, as: UTF8.self)
            XCTAssertTrue(ssml.contains(#"name="zh-CN-YunxiNeural""#))
            XCTAssertTrue(ssml.contains("A &lt; B &amp; C"))
            data = Data("fixture audio".utf8)
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
