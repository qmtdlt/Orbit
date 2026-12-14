import SwiftUI

struct ChatProgressView: View {
    let progress: ChatProgress
    @Binding var expanded: Bool

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var sweeping: Bool { progress.animated && scenePhase == .active && !reduceMotion }

    private var accessibilitySummaryValue: String {
        var parts = [expanded ? "已展开" : "已折叠"]
        if !progress.steps.isEmpty { parts.append("\(progress.steps.count) 项操作") }
        if !progress.plan.isEmpty { parts.append("\(progress.plan.count) 项计划") }
        if progress.thought != nil { parts.append("含思考过程") }
        return parts.joined(separator: "，")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !progress.hasDetails {
                summary
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("chat-progress")
            } else {
                Button { expanded.toggle() } label: { summary }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("tool-activity-summary")
                    .accessibilityLabel(progress.title)
                    .accessibilityValue(accessibilitySummaryValue)
                if expanded {
                    details
                } else if progress.hasLivePreview {
                    Button { expanded = true } label: { livePreview }
                        .buttonStyle(.plain)
                        .accessibilityLabel("展开完整工作过程")
                }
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
            if progress.live && !progress.steps.isEmpty && !progress.title.hasPrefix("正在执行 ") {
                Text("· \(progress.steps.count) 项")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .accessibilityHidden(true)
            }
            if progress.hasDetails {
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: progress.hasDetails ? 44 : 24)
        .contentShape(Rectangle())
    }

    private var livePreview: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let activePlan = progress.plan.first(where: { $0.status == "in_progress" })
                ?? progress.plan.last(where: { $0.status == "completed" })
                ?? progress.plan.first {
                let doneCount = progress.plan.filter { $0.status == "completed" }.count
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "checklist")
                        .font(.caption)
                        .frame(width: 16)
                        .accessibilityHidden(true)
                    Text(verbatim: "\(activePlan.content)（\(doneCount)/\(progress.plan.count)）")
                        .font(.footnote)
                        .lineLimit(2)
                }
            }
            if let snippet = progress.thoughtSnippet {
                VStack(alignment: .leading, spacing: 2) {
                    if let heading = snippet.heading, !heading.isEmpty {
                        Text(verbatim: heading)
                            .font(.footnote.weight(.medium))
                            .lineLimit(2)
                    }
                    if !snippet.body.isEmpty {
                        Text(verbatim: snippet.body)
                            .font(.footnote)
                            .lineLimit(snippet.heading == nil ? 4 : 3)
                    }
                }
            }
            if progress.showLiveSteps && !progress.steps.isEmpty {
                let recent = Array(progress.steps.suffix(3))
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(recent) { step in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: step.icon)
                                .font(.caption)
                                .frame(width: 16)
                                .accessibilityHidden(true)
                            ProgressText(title: step.summary, sweeping: sweeping && step.status == "in_progress")
                                .font(.footnote)
                                .lineLimit(1)
                        }
                    }
                    if progress.steps.count > recent.count {
                        Text("还有 \(progress.steps.count - recent.count) 项操作，点按展开")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 12)
        .overlay(alignment: .leading) { Rectangle().fill(.quaternary).frame(width: 1) }
        .padding(.leading, 9)
        .padding(.bottom, 6)
        .contentShape(Rectangle())
    }

    private func planIcon(_ status: String) -> String {
        switch status {
        case "completed": "checkmark.circle.fill"
        case "in_progress": "circle.inset.filled"
        default: "circle"
        }
    }

    private func planColor(_ status: String) -> Color {
        switch status {
        case "completed": .green.opacity(0.85)
        case "in_progress": .primary
        default: .secondary
        }
    }

    private func stepColor(_ status: String) -> Color {
        switch status {
        case "failed": .red
        case "in_progress": .primary
        default: .secondary
        }
    }

    @ViewBuilder
    private func thoughtDetails(_ thought: String) -> some View {
        let textView = Text(verbatim: thought)
            .font(.footnote)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
        if thought.count > 800 {
            ScrollView {
                textView
            }
            .frame(maxHeight: 240)
        } else {
            textView
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !progress.plan.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(progress.plan.enumerated()), id: \.offset) { _, step in
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            Image(systemName: planIcon(step.status))
                                .foregroundStyle(planColor(step.status))
                                .frame(width: 18)
                                .accessibilityHidden(true)
                            Text(verbatim: step.content)
                                .font(.footnote)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                    }
                }
            }
            if let thought = progress.thought, !thought.isEmpty {
                thoughtDetails(thought)
            }
            ForEach(progress.steps) { step in
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Image(systemName: step.icon)
                        .foregroundStyle(stepColor(step.status))
                        .frame(width: 18)
                        .accessibilityHidden(true)
                    ProgressText(title: step.caption, sweeping: sweeping && step.status == "in_progress")
                        .foregroundStyle(step.status == "failed" ? Color.red : Color.secondary)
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
            let width = min(144, max(48, bounds.size.width * 0.72))
            let peak: Color = scheme == .dark ? .white : .black
            let shoulder = peak.opacity(0.6)
            LinearGradient(colors: [peak.opacity(0), shoulder, peak, peak, shoulder, peak.opacity(0)],
                           startPoint: UnitPoint(x: 0, y: 0.4), endPoint: UnitPoint(x: 1, y: 0.6))
                .frame(width: width)
                .offset(x: passed ? bounds.size.width : -width)
                .animation(passed ? .linear(duration: 1.35).repeatForever(autoreverses: false) : nil, value: passed)
        }
        .onAppear { passed = true }
        .onDisappear { passed = false }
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
