import SwiftUI

struct QuickPrompt: Identifiable, Codable {
    var id = UUID()
    var title: String
    var text: String
}

@Observable final class QuickPromptStore {
    private static let key = "orbit.quickPrompts"
    var items: [QuickPrompt] {
        didSet {
            if let data = try? JSONEncoder().encode(items) {
                UserDefaults.standard.set(data, forKey: Self.key)
            }
        }
    }

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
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
}

struct QuickPromptSettings: View {
    @Environment(QuickPromptStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var editingID: UUID?
    @State private var title = ""
    @State private var text = ""
    @FocusState private var editingTitle: Bool

    var body: some View {
        NavigationStack {
            List {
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
                        if editingID != nil {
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
            .navigationTitle("快捷提示词")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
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
    let availableHeight: CGFloat
    var trailingInset: CGFloat = 0
    let insert: (QuickPrompt) -> Void
    @Environment(QuickPromptStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isOpen = false
    @State private var position: CGFloat = 1
    @State private var dragOrigin: CGFloat?
    @State private var selectionFeedback = UISelectionFeedbackGenerator()
    @State private var impactFeedback = UIImpactFeedbackGenerator(style: .light)

    private var height: CGFloat { min(180, max(0, availableHeight)) }
    private var step: CGFloat { min(54, max(44, (height - 44) / 2)) }
    private var selection: Int { Int(position.rounded()) }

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
                            .frame(width: 220, height: height)
                            .transition(.opacity)
                    } else {
                        handle
                            .frame(height: height)
                    }
                }
                .frame(height: max(0, availableHeight))
                .padding(.trailing, trailingInset)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .accessibilityAction(.escape) { close() }
            .onChange(of: store.items.map(\.id)) { _, _ in close() }
            .onDisappear { isOpen = false; dragOrigin = nil }
        }
    }

    private var handle: some View {
        Button(action: open) {
            Capsule()
                .fill(.secondary)
                .frame(width: 4, height: 26)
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
                ticks
                    .allowsHitTesting(false)
                if first <= last {
                    ForEach(first...last, id: \.self) { index in
                        let distance = CGFloat(index) - position
                        let item = store.items[index]
                        let selected = index == selection
                        Button {
                            impactFeedback.impactOccurred(intensity: 1)
                            close()
                            insert(item)
                        } label: {
                            Text(verbatim: item.title)
                                .font(.subheadline.weight(selected ? .semibold : .regular))
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 6)
                                .background(.regularMaterial, in: Capsule())
                                .overlay { Capsule().strokeBorder(.primary.opacity(selected ? 0.65 : 0), lineWidth: 1) }
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .hoverEffect(.highlight)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .opacity(max(0, min(1, 2 - abs(distance))))
                        .accessibilityHidden(abs(distance) > 1.5)
                        .allowsHitTesting(abs(distance) < 1.5)
                        .padding(.trailing, max(10, 45 - 14 * distance * distance))
                        .offset(y: distance * step)
                    }
                }
            }
            .frame(width: size.width, height: size.height, alignment: .trailing)
            .clipped()
            .contentShape(Rectangle())
            .highPriorityGesture(DragGesture(minimumDistance: 8, coordinateSpace: .local)
                .onChanged { value in
                    if dragOrigin == nil { dragOrigin = position }
                    let proposed = (dragOrigin ?? position) - value.translation.height / step
                    let bounded = min(max(0, proposed), CGFloat(store.items.count - 1))
                    if Int(bounded.rounded()) != selection {
                        selectionFeedback.selectionChanged()
                        selectionFeedback.prepare()
                    }
                    position = bounded
                }
                .onEnded { _ in
                    dragOrigin = nil
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) { position = position.rounded() }
                })
        }
    }

    private var ticks: some View {
        Canvas { context, size in
            let radius: CGFloat = 155
            let center = CGPoint(x: size.width + radius - 29, y: size.height / 2)
            var rim = Path()
            rim.addArc(center: center, radius: radius, startAngle: .degrees(140),
                       endAngle: .degrees(220), clockwise: false)
            context.stroke(rim, with: .color(.secondary.opacity(0.4)), lineWidth: 1)
            var marks = Path()
            for tick in -10...10 {
                let angle = (CGFloat(tick) - position.truncatingRemainder(dividingBy: 1)) * 0.067
                let inner = radius - (tick.isMultiple(of: 3) ? 9 : 5)
                marks.move(to: CGPoint(x: center.x - radius * cos(angle), y: center.y + radius * sin(angle)))
                marks.addLine(to: CGPoint(x: center.x - inner * cos(angle), y: center.y + inner * sin(angle)))
            }
            context.stroke(marks, with: .color(.secondary.opacity(0.65)), lineWidth: 1)
            var pointer = Path()
            pointer.move(to: CGPoint(x: size.width - 43, y: center.y))
            pointer.addLine(to: CGPoint(x: size.width - 15, y: center.y))
            context.stroke(pointer, with: .color(.primary), lineWidth: 2)
        }
    }

    private func open() {
        position = min(max(position.rounded(), 0), CGFloat(store.items.count - 1))
        impactFeedback.impactOccurred(intensity: 0.55)
        selectionFeedback.prepare()
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { isOpen = true }
    }

    private func close() {
        dragOrigin = nil
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) { isOpen = false }
    }
}
