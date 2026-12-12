import SwiftUI

struct ChatProgressView: View {
    let progress: ChatProgress
    @Binding var expanded: Bool

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var sweeping: Bool { progress.animated && scenePhase == .active && !reduceMotion }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if progress.steps.isEmpty {
                summary
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("chat-progress")
            } else {
                Button { expanded.toggle() } label: { summary }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("tool-activity-summary")
                    .accessibilityLabel(progress.title)
                    .accessibilityValue("\(expanded ? "已展开" : "已折叠")，\(progress.steps.count) 项操作")
                if expanded { details }
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
    }

    private var summary: some View {
        HStack(spacing: 7) {
            Image(systemName: progress.icon)
                .frame(width: 18)
                .accessibilityHidden(true)
            ProgressText(title: progress.title, sweeping: sweeping)
                .fontWeight(.medium)
                .lineLimit(1)
            if !progress.steps.isEmpty {
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: progress.steps.isEmpty ? 24 : 44)
        .contentShape(Rectangle())
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(progress.steps) { step in
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Image(systemName: step.icon).frame(width: 18).accessibilityHidden(true)
                    ProgressText(title: step.caption, sweeping: sweeping && step.status == "in_progress")
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 12)
        .overlay(alignment: .leading) { Rectangle().fill(.quaternary).frame(width: 1) }
        .padding(.leading, 9)
        .padding(.bottom, 6)
    }
}

private struct ProgressText: View {
    let title: String
    let sweeping: Bool

    var body: some View {
        let label = Text(verbatim: title)
        label.overlay {
            if sweeping {
                TextHighlight()
                    .mask(label.foregroundStyle(.white))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

// Animate just the highlight, leaving the text, layout and chat scroll position alone.
private struct TextHighlight: View {
    @Environment(\.colorScheme) private var scheme
    @State private var passed = false

    var body: some View {
        GeometryReader { bounds in
            let width = min(112, max(48, bounds.size.width * 0.62))
            let shoulder = Color.primary.opacity(scheme == .dark ? 0.42 : 0.22)
            LinearGradient(colors: [.clear, shoulder, .white.opacity(scheme == .dark ? 1 : 0.55), shoulder, .clear],
                           startPoint: UnitPoint(x: 0, y: 0.4), endPoint: UnitPoint(x: 1, y: 0.6))
                .frame(width: width)
                .offset(x: passed ? bounds.size.width + width * 0.2 : -width)
                .animation(.linear(duration: 1.65).repeatForever(autoreverses: false), value: passed)
        }
        .onAppear { passed = true }
    }
}

#Preview("聊天进度") {
    let steps = [
        Live.Activity(id: "a", title: "git status --short --branch", status: "completed", kind: "execute"),
        Live.Activity(id: "b", title: "git diff -- apps/orbit-mobile/ios/Orbit/Chat.swift", status: "in_progress", kind: "execute")
    ]
    VStack {
        ChatProgressView(progress: .init(title: "正在思考…", icon: "sparkles", animated: true), expanded: .constant(false))
        ChatProgressView(progress: .init(title: "正在运行 git diff", icon: "terminal", animated: true, steps: steps), expanded: .constant(true))
        ChatProgressView(progress: .init(title: "已完成 · 用时 32 秒", icon: "checkmark.circle"), expanded: .constant(false))
    }.padding()
}
