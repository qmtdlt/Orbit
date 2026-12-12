import SwiftUI

struct SpeechSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var settings = SpeechPreferences()
    @AppStorage("orbit.autoRead") private var autoRead = false
    @State private var loaded = false
    @State private var error: String?
    @State private var reader = ReplyReader()

    var body: some View {
        Form {
            Section {
                Toggle("自动播报回复", isOn: $autoRead)
            } footer: { Text("停留在对话中时，自动朗读新出现的回复文字。") }
            Section("朗读方式") {
                Picker("朗读方式", selection: $settings.microsoft) {
                    Text("系统语音").tag(false)
                    Text("微软语音").tag(true)
                }
                .pickerStyle(.segmented)
            }
            if settings.microsoft {
                Section {
                    TextField("区域标识，例如 eastasia", text: $settings.region)
                        .accessibilityLabel("Azure 区域")
                        .accessibilityIdentifier("speech-region")
                    SecureField("Azure 语音密钥", text: $settings.key)
                        .accessibilityIdentifier("speech-key")
                } header: {
                    Text("Azure 语音资源")
                } footer: {
                    Text("区域和密钥来自 Azure 语音资源的「密钥和终结点」。密钥保存在本机钥匙串。朗读时，播报文本会发送给微软。")
                }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                Section {
                    NavigationLink {
                        SpeechVoiceList(settings: settings, selection: $settings.voice)
                    } label: {
                        LabeledContent("音色", value: settings.voice.name)
                    }
                    .accessibilityLabel("音色")
                    .accessibilityValue(settings.voice.name)
                    .disabled(settings.region.isEmpty || settings.key.isEmpty)
                    Button {
                        let sample = settings.voice.locale.hasPrefix("zh") ? "你好，这是 Orbit 的朗读声音。" : "Hello, this is Orbit."
                        reader.toggle(id: "sample", text: sample, preferences: settings)
                    } label: {
                        Label(reader.active == nil ? "试听音色" : "停止试听", systemImage: reader.active == nil ? "speaker.wave.2" : "stop.fill")
                    }
                    .disabled(settings.region.isEmpty || settings.key.isEmpty)
                }
                if let note = reader.error { Text(note).foregroundStyle(.red) }
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .navigationTitle("语音朗读")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    do {
                        var saved = settings
                        saved.region = saved.region.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                        saved.key = saved.key.trimmingCharacters(in: .whitespacesAndNewlines)
                        if saved.microsoft { _ = try saved.endpoint() }
                        try Vault.save(saved, key: SpeechPreferences.vaultKey)
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }
                .disabled(!loaded)
            }
        }
        .task {
            guard !loaded else { return }
            do { settings = try SpeechPreferences.load(); loaded = true }
            catch { self.error = error.localizedDescription }
        }
        .onChange(of: settings) { _, _ in
            reader.stop()
            reader.error = nil
            error = nil
        }
        .onDisappear { reader.stop() }
    }
}

private struct SpeechVoiceList: View {
    let settings: SpeechPreferences
    @Binding var selection: SpeechVoice
    @Environment(\.dismiss) private var dismiss
    @State private var voices: [SpeechVoice] = []
    @State private var query = ""
    @State private var error: String?
    @State private var attempt = 0

    var body: some View {
        List {
            if let error {
                Text(error)
                Button("重新获取音色") { attempt += 1 }
            } else if voices.isEmpty {
                ProgressView("正在获取该区域的音色…")
            } else {
                let matches = voices.filter {
                    query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) || $0.shortName.localizedCaseInsensitiveContains(query)
                }
                if matches.isEmpty { ContentUnavailableView.search(text: query) }
                ForEach(matches) { voice in
                    Button {
                        selection = voice
                        dismiss()
                    } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(voice.name)
                                Text(voice.shortName).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if selection.id == voice.id { Image(systemName: "checkmark") }
                        }
                    }
                    .accessibilityAddTraits(selection.id == voice.id ? .isSelected : [])
                }
            }
        }
        .navigationTitle("选择音色")
        .searchable(text: $query, prompt: "搜索音色或语言代码")
        .task(id: attempt) {
            error = nil
            do { voices = try await MicrosoftSpeech.voices(settings) }
            catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}
