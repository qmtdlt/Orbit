import SwiftUI

struct SpeechSettingsView: View {
    let store: DeviceStore
    @State private var previewID: UUID?
    @Environment(\.dismiss) private var dismiss
    @State private var settings = SpeechPreferences()
    @AppStorage("orbit.autoRead") private var autoRead = false
    @State private var loaded = false
    @State private var showingVoices = false
    @State private var error: String?
    @State private var reader = ReplyReader()

    private var previewCore: Connection? {
        if let previewID, let device = store.devices.first(where: { $0.id == previewID }) { return device }
        return store.devices.first(where: { $0.hostInfo["speech"] == "1" }) ?? store.devices.first
    }

    var body: some View {
        Form {
            Section {
                Toggle("自动播报回复", isOn: $autoRead)
            } footer: { Text("停留在对话中时，自动朗读新出现的回复文字。") }
            Section("朗读方式") {
                Picker("朗读方式", selection: $settings.provider) {
                    Text("系统语音").tag(SpeechPreferences.Provider.system)
                    Text("微软语音").tag(SpeechPreferences.Provider.microsoft)
                    Text("OpenAI").tag(SpeechPreferences.Provider.openAI)
                }
                .pickerStyle(.segmented)
            }
            if settings.provider == .microsoft {
                Section {
                    LabeledContent("区域") {
                        TextField("例如 eastasia", text: $settings.region)
                            .multilineTextAlignment(.trailing)
                            .accessibilityLabel("Azure 区域")
                            .accessibilityIdentifier("speech-region")
                    }
                    LabeledContent("密钥") {
                        SecureField("Azure 语音密钥", text: $settings.key)
                            .multilineTextAlignment(.trailing)
                            .accessibilityIdentifier("speech-key")
                    }
                } header: {
                    Text("Azure 语音资源")
                } footer: {
                    Text("区域和密钥来自 Azure 语音资源的「密钥和终结点」。密钥保存在本机钥匙串。朗读时，播报文本会发送给微软。")
                }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                Section {
                    Button {
                        reader.stop()
                        reader.error = nil
                        showingVoices = true
                    } label: {
                        HStack {
                            LabeledContent("音色", value: settings.voice.name)
                            Image(systemName: "chevron.forward")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("音色")
                    .accessibilityValue(settings.voice.name)
                    .disabled(settings.region.isEmpty || settings.key.isEmpty)
                    Button {
                        reader.toggle(id: "sample", text: settings.voice.sample, preferences: settings)
                    } label: {
                        Label(reader.active == nil ? "试听音色" : "停止试听", systemImage: reader.active == nil ? "speaker.wave.2" : "stop.fill")
                    }
                    .disabled(settings.region.isEmpty || settings.key.isEmpty)
                }
            } else if settings.provider == .openAI {
                openAISection
            }
            if reader.error != nil || error != nil {
                Section {
                    if let note = reader.error { Text(note).font(.callout).foregroundStyle(.red) }
                    if let error { Text(error).font(.callout).foregroundStyle(.red) }
                }
            }
        }
        .navigationTitle("语音朗读")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showingVoices) {
            NavigationStack {
                SpeechVoiceList(settings: settings, selection: $settings.voice)
            }
        }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    do {
                        var saved = settings
                        saved.region = saved.region.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                        saved.key = saved.key.trimmingCharacters(in: .whitespacesAndNewlines)
                        if saved.provider == .microsoft { _ = try saved.endpoint() }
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

    private var openAISection: some View {
        Section {
            Picker("音色", selection: $settings.openAIVoice) {
                ForEach(SpeechPreferences.openAIVoices, id: \.self) { voice in
                    Text(voice.capitalized).tag(voice)
                }
            }
            if let core = previewCore {
                if store.devices.count > 1 {
                    Picker("试听电脑", selection: Binding(get: { previewCore?.id ?? core.id }, set: { previewID = $0 })) {
                        ForEach(store.devices) { device in
                            Text(device.name).tag(device.id)
                        }
                    }
                } else {
                    LabeledContent("试听电脑", value: core.name)
                }
                Button {
                    reader.toggle(id: "sample", text: SpeechVoice.xiaoxiao.sample, core: core, preferences: settings)
                } label: {
                    Label(reader.active == nil ? "试听音色" : "停止试听",
                          systemImage: reader.active == nil ? "speaker.wave.2" : "stop.fill")
                }
            } else {
                Text("配对电脑后即可试听。").foregroundStyle(.secondary)
            }
        } header: {
            Text("OpenAI 语音")
        } footer: {
            Text("朗读时，当前对话所在的电脑会将朗读文本发送给 OpenAI，由 AI 生成语音。试听和朗读都会使用对应电脑的 API 额度。")
        }
        .onChange(of: previewCore?.id) { _, _ in
            reader.stop()
            reader.error = nil
        }
    }
}

private extension SpeechVoice {
    var sample: String {
        switch locale.prefix(while: { $0 != "-" }) {
        case "zh", "yue", "wuu": return "你好，这是 Orbit 的朗读声音。今天的任务已经完成了。"
        case "en": return "Hello, this is Orbit. Today's task is complete."
        case "ja": return "こんにちは。今日のタスクが完了しました。"
        case "ko": return "안녕하세요. 오늘의 작업이 완료되었습니다."
        case "fr": return "Bonjour, la tâche du jour est terminée."
        case "de": return "Hallo, die heutige Aufgabe ist erledigt."
        case "es": return "Hola, la tarea de hoy está terminada."
        default:
            return Date.now.formatted(.dateTime.weekday(.wide).year().month(.wide).day()
                .locale(Locale(identifier: locale)))
        }
    }
}

// Resolve localized labels once when loading the catalog, not on each keystroke.
private struct VoiceOption: Identifiable {
    let voice: SpeechVoice
    let language: String
    let region: String
    let gender: String
    let subtitle: String
    let searchText: String
    var id: String { voice.id }

    init(_ voice: SpeechVoice) {
        self.voice = voice
        let chinese = Locale(identifier: "zh-Hans")
        let parts = voice.locale.split(separator: "-").map(String.init)
        let code = parts.first ?? voice.locale
        language = ["zh", "yue", "wuu"].contains(code) ? "中文" :
            chinese.localizedString(forLanguageCode: code) ?? code
        switch voice.locale.lowercased() {
        case "zh-cn": region = "普通话"
        case "zh-hk", "yue-cn": region = "粤语"
        case "zh-tw": region = "台湾"
        case "zh-cn-guangxi": region = "广西口音"
        case "zh-cn-sichuan": region = "四川话"
        case "zh-cn-shandong": region = "山东话"
        case "zh-cn-liaoning": region = "东北话"
        case "zh-cn-henan": region = "河南话"
        case "zh-cn-shaanxi": region = "陕西话"
        case "zh-cn-shanghai", "wuu-cn": region = "上海话"
        default:
            if parts.count == 2 {
                region = chinese.localizedString(forRegionCode: parts[1]) ?? parts[1]
            } else {
                region = voice.locale
            }
        }
        switch voice.gender?.lowercased() {
        case "male": gender = "男声"
        case "female": gender = "女声"
        default: gender = "未标注"
        }
        subtitle = [language, region, gender].joined(separator: " · ")
        searchText = [voice.name, voice.shortName, voice.locale, subtitle].joined(separator: " ")
    }
}

private struct VoiceFilters: Equatable {
    var query = ""
    var language = "" {
        didSet { if language != oldValue { region = "" } }
    }
    var region = ""
    var gender = ""

    func matches(_ option: VoiceOption) -> Bool {
        (language.isEmpty || language == option.language) &&
        (region.isEmpty || region == option.region) &&
        (gender.isEmpty || gender == option.gender) &&
        (query.isEmpty || option.searchText.localizedCaseInsensitiveContains(query))
    }
}

private struct SpeechVoiceList: View {
    let settings: SpeechPreferences
    @Binding var selection: SpeechVoice
    @Environment(\.dismiss) private var dismiss
    @State private var voices: [VoiceOption] = []
    @State private var draft: SpeechVoice
    @State private var duplicateNames: Set<String> = []
    @State private var filters = VoiceFilters()
    @State private var reader = ReplyReader()
    @State private var error: String?
    @State private var attempt = 0

    init(settings: SpeechPreferences, selection: Binding<SpeechVoice>) {
        self.settings = settings
        _selection = selection
        _draft = State(initialValue: selection.wrappedValue)
    }

    var body: some View {
        Group {
            if let error {
                ContentUnavailableView {
                    Label("无法获取音色", systemImage: "speaker.slash")
                } description: {
                    Text(error)
                } actions: {
                    Button("重新获取音色") { attempt += 1 }
                }
            } else if voices.isEmpty {
                ProgressView("正在获取该区域的音色…")
            } else {
                catalog
            }
        }
        .navigationTitle("选择音色")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("完成") {
                    selection = draft
                    dismiss()
                }
                .disabled(!voices.contains { $0.id == draft.id })
            }
        }
        .task(id: attempt) {
            error = nil
            do {
                let options = try await MicrosoftSpeech.voices(settings).map(VoiceOption.init)
                try Task.checkCancellation()
                voices = options
                duplicateNames = Set(Dictionary(grouping: options, by: { $0.voice.name })
                    .filter { $0.value.count > 1 }.keys)
                if let current = options.first(where: { $0.id == selection.id }) {
                    draft = current.voice
                    filters.language = current.language
                } else if options.contains(where: { $0.language == "中文" }) {
                    filters.language = "中文"
                }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
        .onChange(of: filters) { _, _ in
            reader.stop()
            reader.error = nil
        }
        .onDisappear { reader.stop() }
    }

    private var catalog: some View {
        let matches = voices.filter(filters.matches)
        return VStack(spacing: 0) {
            VStack(spacing: 12) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索音色、语言或地区", text: $filters.query)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .submitLabel(.search)
                    if !filters.query.isEmpty {
                        Button("清除搜索", systemImage: "xmark.circle.fill") { filters.query = "" }
                            .labelStyle(.iconOnly).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 14))
                filterBar
                HStack {
                    Text("\(matches.count) 个音色").foregroundStyle(.secondary)
                    Spacer()
                    if filters != VoiceFilters() {
                        Button("重置") { filters = VoiceFilters() }
                    }
                }
                .font(.subheadline)
                .frame(minHeight: 28)
                .padding(.horizontal, 4)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            if matches.isEmpty {
                ContentUnavailableView {
                    Label("没有匹配的音色", systemImage: "magnifyingglass")
                } actions: {
                    Button("清除筛选和搜索") { filters = VoiceFilters() }
                }
            } else {
                List(matches) { option in
                    voiceRow(option)
                }
                .listStyle(.insetGrouped)
                .contentMargins(.top, 0, for: .scrollContent)
                .scrollDismissesKeyboard(.interactively)
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                if let note = reader.error { Text(note).foregroundStyle(.red) }
                if voices.contains(where: { $0.id == draft.id }) {
                    Text("已选 · " + draft.name).fontWeight(.medium)
                } else {
                    Text("当前区域没有「" + draft.name + "」，请重新选择。")
                }
            }
            .font(.subheadline)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(.regularMaterial)
        }
    }

    private var filterBar: some View {
        let regions = voices.filter { filters.language.isEmpty || $0.language == filters.language }
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                filterMenu("语言", values: voices.map(\.language), selected: $filters.language)
                filterMenu("地区 / 口音", values: regions.map(\.region), selected: $filters.region)
                filterMenu("性别", values: voices.map(\.gender), selected: $filters.gender)
            }
        }
    }

    private func filterMenu(_ title: String, values: [String], selected: Binding<String>) -> some View {
        let active = !selected.wrappedValue.isEmpty
        let options = Set(values).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return Menu {
            Picker(title, selection: selected) {
                Text("全部" + title).tag("")
                ForEach(options, id: \.self) { Text($0).tag($0) }
            }
        } label: {
            HStack(spacing: 6) {
                Text(active ? selected.wrappedValue : title)
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(active ? Color(uiColor: .systemBackground) : Color.primary)
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .background(active ? Color.primary : Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
        }
        .accessibilityLabel(title)
        .accessibilityValue(active ? selected.wrappedValue : "全部")
    }

    private func voiceRow(_ option: VoiceOption) -> some View {
        let voice = option.voice
        let selected = voice.id == draft.id
        let playing = reader.active == voice.id
        return HStack(spacing: 8) {
            Button {
                reader.stop()
                reader.error = nil
                draft = voice
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(voice.name).font(.body.weight(.medium))
                        Text(option.subtitle).font(.footnote).foregroundStyle(.secondary)
                        if duplicateNames.contains(voice.name) {
                            Text(voice.shortName).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .multilineTextAlignment(.leading)
                    Spacer()
                    if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
                }
                .frame(minHeight: 52)
                .contentShape(Rectangle())
            }
            .accessibilityAddTraits(selected ? .isSelected : [])
            Button {
                var preview = settings
                preview.voice = voice
                reader.toggle(id: voice.id, text: voice.sample, preferences: preview)
            } label: {
                Image(systemName: playing ? "stop.fill" : "play.fill")
                    .font(.subheadline)
                    .foregroundStyle(playing ? Color(uiColor: .systemBackground) : Color.primary)
                    .frame(width: 36, height: 36)
                    .background(playing ? Color.primary : Color(uiColor: .tertiarySystemFill), in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel((playing ? "停止试听" : "试听") + voice.name)
        }
        .buttonStyle(.plain)
    }
}
