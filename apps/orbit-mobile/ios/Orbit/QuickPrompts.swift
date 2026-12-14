import SwiftUI

struct QuickPrompt: Identifiable, Codable {
    var id = UUID()
    var title: String
    var text: String
}

@Observable final class QuickPromptStore {
    private static let key = "orbit.quickPrompts"
    private static let backupKey = "orbit.quickPrompts.backup"
    private let defaults: UserDefaults
    private(set) var backup: [QuickPrompt]?
    var items: [QuickPrompt] {
        didSet {
            if let data = try? JSONEncoder().encode(items) {
                defaults.set(data, forKey: Self.key)
            }
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.backupKey) {
            backup = try? JSONDecoder().decode([QuickPrompt].self, from: data)
        }
        if let data = defaults.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode([QuickPrompt].self, from: data) {
            items = saved
        } else {
            items = [
                QuickPrompt(title: "手动测试", text: "修改完成后告诉我改了什么。测试由我手动运行，只有我明确要求时才运行测试。"),
                QuickPrompt(title: "先分析", text: "先分析问题并给出建议，等我确认后再修改代码。"),
                QuickPrompt(title: "提交推送", text: "请提交本次改动，并推送到当前分支。")
            ]
        }
    }

    func replace(with prompts: [QuickPromptItem]) throws {
        try QuickPromptItem.validate(prompts)
        guard !prompts.isEmpty else { throw OrbitFailure(message: "对方没有快捷提示词，本机内容已保留。") }
        try saveBackupAndReplace(prompts.map { QuickPrompt(title: $0.title, text: $0.text) })
    }

    func restoreBackup() throws {
        guard let backup else { throw OrbitFailure(message: "没有可恢复的备份。") }
        try saveBackupAndReplace(backup)
    }

    private func saveBackupAndReplace(_ replacement: [QuickPrompt]) throws {
        let data = try JSONEncoder().encode(items)
        defaults.set(data, forKey: Self.backupKey)
        guard defaults.data(forKey: Self.backupKey) == data else {
            throw OrbitFailure(message: "无法保存备份，本机内容已保留。")
        }
        backup = items
        items = replacement
    }
}

struct QuickPromptSettings: View {
    let devices: DeviceStore
    @Environment(QuickPromptStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var editingID: UUID?
    @State private var title = ""
    @State private var text = ""
    @State private var showPull = false
    @FocusState private var editingTitle: Bool
    private var editing: Bool { editingID != nil || !title.isEmpty || !text.isEmpty }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button { showPull = true } label: {
                        HStack {
                            Text("从其他设备拉取")
                            Spacer()
                            Image(systemName: "chevron.forward")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .disabled(editing)
                } footer: {
                    if editing { Text("请先保存或取消编辑，再拉取提示词或恢复备份。") }
                }
                Section {
                    ForEach(store.items) { item in
                        Button {
                            editingID = item.id
                            title = item.title
                            text = item.text
                            editingTitle = true
                        } label: {
                            Text(verbatim: item.title)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                    }
                    .onDelete { offsets in
                        if offsets.contains(where: { store.items[$0].id == editingID }) { clearEditor() }
                        store.items.remove(atOffsets: offsets)
                    }
                    .onMove { store.items.move(fromOffsets: $0, toOffset: $1) }
                }

                Section(editingID == nil ? "新增提示词" : "编辑提示词") {
                    TextField("短标题", text: $title)
                        .focused($editingTitle)
                    TextField("提示词正文", text: $text, axis: .vertical)
                        .lineLimit(3...8)
                    HStack {
                        if editing {
                            Button("取消编辑") { clearEditor() }
                        }
                        Spacer()
                        Button("保存") { save() }
                            .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                                      text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .buttonStyle(.borderless)
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationDestination(isPresented: $showPull) { QuickPromptPullView(devices: devices) }
            .navigationTitle("快捷提示词")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .modifier(QuickPromptApproval(devices: devices))
    }

    private func save() {
        let prompt = QuickPrompt(id: editingID ?? UUID(),
                                 title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                                 text: text.trimmingCharacters(in: .whitespacesAndNewlines))
        if let index = store.items.firstIndex(where: { $0.id == prompt.id }) {
            store.items[index] = prompt
        } else {
            store.items.append(prompt)
        }
        clearEditor()
    }

    private func clearEditor() {
        editingID = nil
        editingTitle = false
        title = ""
        text = ""
    }
}

struct QuickPromptWheel: View {
    private enum DragAxis { case vertical, horizontal }

    let availableHeight: CGFloat
    var trailingInset: CGFloat = 0
    let insert: (QuickPrompt) -> Void
    @Environment(QuickPromptStore.self) private var store
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isOpen = false
    @State private var position: CGFloat = 1
    @State private var dragOrigin: CGFloat?
    @State private var dragAxis: DragAxis?
    @State private var dismissOffset: CGFloat = 0
    @State private var selectionFeedback = UISelectionFeedbackGenerator()
    @State private var impactFeedback = UIImpactFeedbackGenerator(style: .light)

    private var height: CGFloat { min(216, max(0, availableHeight)) }
    private var step: CGFloat { min(54, max(42, (height - 48) / 2)) }
    private var maxIndex: CGFloat { CGFloat(max(0, store.items.count - 1)) }
    private var selection: Int {
        min(max(0, Int(position.rounded())), max(0, store.items.count - 1))
    }

    private var amber: Color {
        colorScheme == .dark
            ? Color(red: 1.0, green: 0.60, blue: 0.14)
            : Color(red: 0.80, green: 0.36, blue: 0.04)
    }

    private var amberHighlight: Color {
        colorScheme == .dark
            ? Color(red: 1.0, green: 0.80, blue: 0.45)
            : Color(red: 0.95, green: 0.50, blue: 0.10)
    }

    var body: some View {
        if !store.items.isEmpty {
            ZStack(alignment: .topTrailing) {
                if isOpen {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { close() }
                        .accessibilityLabel("关闭快捷提示词")
                        .accessibilityAddTraits(.isButton)
                }
                VStack(alignment: .trailing, spacing: 0) {
                    Spacer(minLength: 0)
                    if isOpen {
                        dial
                            .frame(width: 264, height: height)
                            .offset(x: dismissOffset)
                            .transition(
                                reduceMotion
                                    ? .opacity
                                    : .asymmetric(
                                        insertion: .move(edge: .trailing)
                                            .combined(with: .opacity)
                                            .combined(with: .scale(scale: 0.92, anchor: .trailing)),
                                        removal: .move(edge: .trailing)
                                            .combined(with: .opacity)
                                    )
                            )
                    } else {
                        handle
                            .frame(height: height)
                            .transition(.opacity)
                    }
                }
                .frame(height: max(0, availableHeight))
                .padding(.trailing, trailingInset)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .accessibilityAction(.escape) { close() }
            .onChange(of: store.items.map(\.id)) { _, _ in close() }
            .onDisappear {
                isOpen = false
                dragOrigin = nil
                dragAxis = nil
                dismissOffset = 0
            }
        }
    }

    private var handle: some View {
        Button(action: open) {
            Capsule()
                .fill(
                    LinearGradient(
                        colors: [
                            amberHighlight.opacity(colorScheme == .dark ? 0.26 : 0.35),
                            amber.opacity(colorScheme == .dark ? 0.68 : 0.68),
                            amberHighlight.opacity(colorScheme == .dark ? 0.26 : 0.35)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(width: 3.5, height: 28)
                .shadow(color: amber.opacity(colorScheme == .dark ? 0.18 : 0.10), radius: 2.5, x: 0, y: 0)
                .padding(.trailing, 4)
                .frame(width: 44, height: 68, alignment: .trailing)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel("快捷提示词")
        .highPriorityGesture(DragGesture(minimumDistance: 12).onEnded { value in
            if value.translation.width < -16 && -value.translation.width > abs(value.translation.height) { open() }
        })
    }

    private var dial: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let first = max(0, selection - 2)
            let last = min(store.items.count - 1, selection + 2)
            ZStack(alignment: .trailing) {
                QuickPromptDialTicks(
                    position: position,
                    amber: amber,
                    amberHighlight: amberHighlight,
                    dark: colorScheme == .dark
                )
                .mask {
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .white, location: 0.18),
                            .init(color: .white, location: 0.82),
                            .init(color: .clear, location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
                .allowsHitTesting(false)
                if first <= last {
                    ForEach(first...last, id: \.self) { index in
                        let distance = CGFloat(index) - position
                        let absDist = abs(distance)
                        let focus = max(0, 1 - absDist)
                        let item = store.items[index]
                        let selected = index == selection
                        Button {
                            impactFeedback.impactOccurred(intensity: 1)
                            close()
                            insert(item)
                        } label: {
                            pillLabel(title: item.title, selected: selected, focus: Double(focus))
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .hoverEffect(.highlight)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .scaleEffect(0.85 + 0.15 * focus, anchor: .trailing)
                        .opacity(Double(max(0, min(1, 1.85 - 0.95 * absDist))))
                        .accessibilityHidden(absDist > 1.5)
                        .allowsHitTesting(absDist < 1.5)
                        .padding(.leading, 14)
                        .padding(.trailing, max(16, 54 - 18 * distance * distance))
                        .offset(y: distance * step)
                        .zIndex(Double(focus))
                    }
                }
            }
            .frame(width: size.width, height: size.height, alignment: .trailing)
            .contentShape(Rectangle())
            .highPriorityGesture(DragGesture(minimumDistance: 8, coordinateSpace: .local)
                .onChanged { value in
                    if dragAxis == nil {
                        let dx = value.translation.width
                        let dy = value.translation.height
                        if dx > 0 && dx > abs(dy) * 1.35 {
                            dragAxis = .horizontal
                        } else {
                            dragAxis = .vertical
                            dragOrigin = position
                        }
                    }
                    switch dragAxis {
                    case .horizontal:
                        dismissOffset = max(0, value.translation.width * 0.55)
                    case .vertical, nil:
                        let origin = dragOrigin ?? position
                        let raw = origin - value.translation.height / step
                        let damped = rubberBand(raw, min: 0, max: maxIndex)
                        let nextSelection = min(max(0, Int(damped.rounded())), store.items.count - 1)
                        if nextSelection != selection {
                            selectionFeedback.selectionChanged()
                            selectionFeedback.prepare()
                        }
                        position = damped
                    }
                }
                .onEnded { value in
                    let axis = dragAxis
                    dragAxis = nil
                    if axis == .horizontal {
                        if value.translation.width > 36 || value.predictedEndTranslation.width > 72 {
                            close()
                        } else {
                            withAnimation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.85)) {
                                dismissOffset = 0
                            }
                        }
                        return
                    }
                    let origin = dragOrigin ?? position
                    dragOrigin = nil
                    let current = origin - value.translation.height / step
                    let predicted = origin - value.predictedEndTranslation.height / step
                    let momentum = max(-3, min(3, (predicted - current) * 0.45))
                    let target = min(max(0, (current + momentum).rounded()), maxIndex)
                    if Int(target) != selection {
                        selectionFeedback.selectionChanged()
                    }
                    withAnimation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.84)) {
                        position = target
                    }
                })
        }
    }

    @ViewBuilder
    private func pillLabel(title: String, selected: Bool, focus: Double) -> some View {
        let dark = colorScheme == .dark
        let topSheen = (dark ? 0.10 : 0.07) * focus
        let midSheen = (dark ? 0.04 : 0.02) * focus
        let outerGlow = (dark ? 0.14 : 0.08) * focus
        let innerGlow = (dark ? 0.18 : 0.10) * focus
        Text(verbatim: title)
            .font(.subheadline.weight(selected ? .semibold : .regular))
            .foregroundStyle(
                (dark ? Color.white : Color.primary)
                    .opacity(0.62 + 0.38 * focus)
            )
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, 15)
            .padding(.vertical, 7)
            .background {
                ZStack {
                    Capsule()
                        .fill(dark ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(.regularMaterial))
                    if dark {
                        Capsule()
                            .fill(Color(white: 0.08).opacity(0.68 - 0.14 * focus))
                    }
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [
                                    amberHighlight.opacity(topSheen),
                                    amber.opacity(midSheen),
                                    .clear
                                ],
                                startPoint: .topTrailing,
                                endPoint: .bottomLeading
                            )
                        )
                }
            }
            .overlay {
                Capsule()
                    .strokeBorder(
                        dark ? Color.white.opacity(0.14 * (1 - focus)) : Color.black.opacity(0.10 * (1 - focus)),
                        lineWidth: 0.75
                    )
            }
            .overlay {
                Capsule()
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                amberHighlight.opacity(0.78),
                                amber.opacity(0.52),
                                amberHighlight.opacity(0.65)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1.0
                    )
                    .opacity(focus)
            }
            .shadow(color: amber.opacity(outerGlow), radius: 8, x: 0, y: 0)
            .shadow(color: amber.opacity(innerGlow), radius: 2, x: 0, y: 0)
    }

    private func rubberBand(_ value: CGFloat, min lower: CGFloat, max upper: CGFloat) -> CGFloat {
        if value < lower {
            let over = lower - value
            return lower - over / (1 + over * 2.4)
        }
        if value > upper {
            let over = value - upper
            return upper + over / (1 + over * 2.4)
        }
        return value
    }

    private func open() {
        position = min(max(position.rounded(), 0), maxIndex)
        dismissOffset = 0
        dragAxis = nil
        impactFeedback.impactOccurred(intensity: 0.55)
        selectionFeedback.prepare()
        withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.82)) {
            isOpen = true
        }
    }

    private func close() {
        dragOrigin = nil
        dragAxis = nil
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
            isOpen = false
            dismissOffset = 0
        }
    }
}

private struct QuickPromptDialTicks: View, Animatable {
    var position: CGFloat
    let amber: Color
    let amberHighlight: Color
    let dark: Bool

    var animatableData: CGFloat {
        get { position }
        set { position = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let radius: CGFloat = 168
            let center = CGPoint(x: size.width + radius - 30, y: size.height / 2)

            // Subtle warm optical glow centered on the focal needle.
            let glowCenter = CGPoint(x: size.width - 28, y: center.y)
            let glowRect = CGRect(x: glowCenter.x - 42, y: glowCenter.y - 42, width: 84, height: 84)
            context.fill(
                Path(ellipseIn: glowRect),
                with: .radialGradient(
                    Gradient(stops: [
                        .init(color: amber.opacity(dark ? 0.10 : 0.06), location: 0),
                        .init(color: amber.opacity(dark ? 0.03 : 0.015), location: 0.5),
                        .init(color: .clear, location: 1)
                    ]),
                    center: glowCenter,
                    startRadius: 2,
                    endRadius: 42
                )
            )

            // Outer precision arc rim with focal luminance.
            var rim = Path()
            rim.addArc(
                center: center,
                radius: radius,
                startAngle: .degrees(142),
                endAngle: .degrees(218),
                clockwise: false
            )
            context.stroke(
                rim,
                with: .linearGradient(
                    Gradient(stops: [
                        .init(color: .clear, location: 0),
                        .init(color: (dark ? Color.white : Color.black).opacity(0.16), location: 0.25),
                        .init(color: amber.opacity(dark ? 0.42 : 0.36), location: 0.5),
                        .init(color: (dark ? Color.white : Color.black).opacity(0.16), location: 0.75),
                        .init(color: .clear, location: 1)
                    ]),
                    startPoint: CGPoint(x: size.width - 30, y: 0),
                    endPoint: CGPoint(x: size.width - 30, y: size.height)
                ),
                lineWidth: 1
            )

            // Continuous major & minor radial ticks locked to prompt detents.
            let ticksPerItem = 5
            let scaledPosition = position * CGFloat(ticksPerItem)
            let baseTick = Int(scaledPosition.rounded())
            for offset in -18...18 {
                let tickIndex = baseTick + offset
                let delta = CGFloat(tickIndex) - scaledPosition
                let angle = delta * 0.038
                if abs(angle) > 0.64 { continue }

                let isMajor = tickIndex.isMultiple(of: ticksPerItem)
                let proximity = max(CGFloat(0), 1 - abs(angle) / 0.34)
                let edgeFade = max(0.0, 1.0 - pow(Double(abs(angle) / 0.64), 2.2))

                let baseLength: CGFloat = isMajor ? 10.5 : 5.5
                let boostLength: CGFloat = isMajor ? 3.5 : 2.2
                let length = baseLength + boostLength * proximity
                let inner = radius - length
                let outerPoint = CGPoint(x: center.x - radius * cos(angle), y: center.y + radius * sin(angle))
                let innerPoint = CGPoint(x: center.x - inner * cos(angle), y: center.y + inner * sin(angle))

                var mark = Path()
                mark.move(to: outerPoint)
                mark.addLine(to: innerPoint)

                let baseAlpha: Double = isMajor ? 0.55 : 0.32
                let alpha = (baseAlpha + (0.95 - baseAlpha) * Double(proximity)) * edgeFade
                let tickColor = blendedTickColor(proximity: Double(proximity)).opacity(alpha)
                let baseWidth: CGFloat = isMajor ? 1.3 : 0.9
                let boostWidth: CGFloat = isMajor ? 0.45 : 0.25
                let lineWidth = baseWidth + boostWidth * proximity

                context.stroke(
                    mark,
                    with: .color(tickColor),
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
            }

            // Luminous amber focal needle & precision triangle reticle.
            let needleStart = CGPoint(x: size.width - 40, y: center.y)
            let needleEnd = CGPoint(x: size.width - 14, y: center.y)
            var needle = Path()
            needle.move(to: needleStart)
            needle.addLine(to: needleEnd)

            var reticle = Path()
            reticle.move(to: CGPoint(x: size.width - 39, y: center.y))
            reticle.addLine(to: CGPoint(x: size.width - 45.5, y: center.y - 3.6))
            reticle.addLine(to: CGPoint(x: size.width - 45.5, y: center.y + 3.6))
            reticle.closeSubpath()

            context.drawLayer { layer in
                layer.addFilter(.blur(radius: 2.5))
                layer.stroke(
                    needle,
                    with: .color(amber.opacity(dark ? 0.30 : 0.16)),
                    style: StrokeStyle(lineWidth: 3.2, lineCap: .round)
                )
                layer.fill(reticle, with: .color(amber.opacity(dark ? 0.28 : 0.14)))
            }

            context.stroke(
                needle,
                with: .linearGradient(
                    Gradient(colors: [amberHighlight, amber]),
                    startPoint: needleStart,
                    endPoint: needleEnd
                ),
                style: StrokeStyle(lineWidth: 2, lineCap: .round)
            )
            context.fill(reticle, with: .color(amberHighlight))
        }
    }

    private func blendedTickColor(proximity: Double) -> Color {
        let t = max(0, min(1, proximity))
        if dark {
            return Color(
                red: 0.56 + (1.0 - 0.56) * t,
                green: 0.57 + (0.72 - 0.57) * t,
                blue: 0.61 + (0.28 - 0.61) * t
            )
        } else {
            return Color(
                red: 0.36 + (0.86 - 0.36) * t,
                green: 0.36 + (0.42 - 0.36) * t,
                blue: 0.40 + (0.06 - 0.40) * t
            )
        }
    }
}
