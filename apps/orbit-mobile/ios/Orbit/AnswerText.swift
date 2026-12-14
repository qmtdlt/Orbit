import SwiftUI

// Keep fenced code literal (including indentation) while an incomplete fence
// is still arriving. Inline Markdown preserves prose line breaks.
struct AnswerText: View {
    @Environment(SharedClipboard.self) private var clipboard
    private let source: AnswerSource
    let core: Connection
    let sessionBase: String
    @State private var copied: Int?
    @StateObject private var rendered: RenderedAnswer

    init(text: String, core: Connection, sessionBase: String, layouts: AnswerLayouts, isStreaming: Bool = false) {
        let source = AnswerSource(text: text, streaming: isStreaming)
        self.source = source
        self.core = core
        self.sessionBase = sessionBase
        _rendered = StateObject(wrappedValue: RenderedAnswer(source, layouts: layouts))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(rendered.parts.enumerated()), id: \.offset) { index, part in
                switch part {
                case .code(let language, let value):
                    VStack(alignment: .leading, spacing: 0) {
                        HStack {
                            Text(language.isEmpty ? "代码" : language)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                clipboard.copyText(value)
                                copied = index
                            } label: {
                                Image(systemName: copied == index ? "checkmark" : "doc.on.doc")
                                    .font(.subheadline)
                                    .foregroundStyle(copied == index ? .primary : .secondary)
                                    .frame(width: 44, height: 44)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("复制代码")
                        }
                        ScrollView(.horizontal) { Text(verbatim: value).font(.callout.monospaced()).textSelection(.enabled).padding(.bottom, 10) }
                    }
                    .padding(.horizontal, 12)
                    .background(Color.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.primary.opacity(0.06), lineWidth: 0.5).allowsHitTesting(false) }
                case .prose(let pieces):
                    ForEach(Array(pieces.enumerated()), id: \.offset) { _, piece in
                        switch piece {
                        case .text(let text):
                            Text(text).textSelection(.enabled)
                        case .image(let path):
                            ConversationImage(core: core, path: sessionBase + "reply-image", reference: path)
                                .id(path)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: source) { await rendered.update(source) }
        .task(id: copied) {
            if copied != nil { try? await Task.sleep(for: .seconds(2)); copied = nil }
        }
    }
}

private struct AnswerSource: Equatable, Sendable {
    let text: String
    let streaming: Bool
}

private enum AnswerPart: Sendable {
    case code(String, String)
    case prose([Piece])

    enum Piece: Sendable {
        case text(AttributedString)
        case image(String)
    }
}

// Prepare recent, complete history rows before publishing them to the scroll
// view. Keep this cache private to the open conversation.
@MainActor final class AnswerLayouts {
    private final class Layout: Sendable {
        let parts: [AnswerPart]
        init(_ text: String) {
            var parser = AnswerParser()
            parts = parser.render(AnswerSource(text: text, streaming: false))
        }
    }

    private let cache = NSCache<NSString, Layout>()

    init() {
        cache.countLimit = 12
        cache.totalCostLimit = 2 << 20
    }

    func prepare(_ messages: [Message]) async {
        for row in messages.suffix(12) where row.role == "assistant" && row.append != true {
            let text = row.text
            guard text.utf8.count > 4096, cache.object(forKey: text as NSString) == nil else { continue }
            let layout = await Task.detached(priority: .userInitiated) { Layout(text) }.value
            guard !Task.isCancelled else { return }
            cache.setObject(layout, forKey: text as NSString, cost: text.utf8.count)
        }
    }

    fileprivate func parts(for text: String) -> [AnswerPart]? {
        cache.object(forKey: text as NSString)?.parts
    }
}

// The first measurement needs the real fences, links and image slots. StateObject
// constructs this once when a row appears. Subsequent deltas stay off the main actor.
@MainActor private final class RenderedAnswer: ObservableObject {
    @Published private(set) var parts: [AnswerPart]
    private var source: AnswerSource?
    private let renderer: AnswerRenderer

    init(_ source: AnswerSource, layouts: AnswerLayouts) {
        var parser = AnswerParser()
        self.source = source
        parts = layouts.parts(for: source.text) ?? parser.render(source)
        renderer = AnswerRenderer(parser)
    }

    func update(_ next: AnswerSource) async {
        guard source != next, let result = await renderer.render(next), !Task.isCancelled else { return }
        source = next
        parts = result
    }
}

private actor AnswerRenderer {
    private var parser: AnswerParser
    init(_ parser: AnswerParser) { self.parser = parser }

    func render(_ source: AnswerSource) -> [AnswerPart]? {
        guard !Task.isCancelled else { return nil }
        return parser.render(source)
    }
}

private struct AnswerParser: Sendable {
    private var previous = ""
    private var partialLine = ""
    private var parts: [AnswerPart] = []
    private var fence = ""
    private var language = ""
    private var buffer: String?
    private var prose: [AnswerPart.Piece] = []

    mutating func render(_ source: AnswerSource) -> [AnswerPart] {
        // A snapshot can replace text rather than extend it. At the end of a
        // stream parse each prose block as a whole for cross-paragraph Markdown.
        if !source.streaming || !source.text.utf8.starts(with: previous.utf8) { self = AnswerParser() }
        let tail = source.text.utf8.dropFirst(previous.utf8.count)
        let lines = (partialLine + String(decoding: tail, as: UTF8.self)).components(separatedBy: "\n")
        for line in lines.dropLast() { consume(line, streaming: source.streaming) }
        partialLine = lines.last ?? ""
        previous = source.text

        // The last line might still become a fence or change its language.
        // Only commit it to the displayed copy, not the incremental parser.
        var display = self
        display.consume(partialLine, streaming: false)
        display.finishPart()
        if !source.streaming { self = AnswerParser() }
        return display.parts
    }

    private mutating func consume(_ line: String, streaming: Bool) {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let marker = String(trimmed.prefix(while: { $0 == "`" }))
        if marker.count >= 3, fence.isEmpty || (marker.count >= fence.count && trimmed == marker) {
            finishPart()
            if fence.isEmpty {
                fence = marker
                language = String(trimmed.dropFirst(marker.count))
            } else {
                fence = ""
            }
            return
        }
        if buffer == nil { buffer = line } else { buffer?.append("\n" + line) }
        if streaming, fence.isEmpty, line.isEmpty, let buffer, !buffer.isEmpty {
            appendProse(buffer)
            self.buffer = "" // Keep the newline before the next paragraph.
        }
    }

    private mutating func finishPart() {
        guard let buffer else { return }
        if fence.isEmpty {
            appendProse(buffer)
            parts.append(.prose(prose))
            prose = []
        } else {
            parts.append(.code(language, buffer))
        }
        self.buffer = nil
    }

    private mutating func appendProse(_ value: String) {
        guard !value.isEmpty else { return }
        let content = (try? AttributedString(markdown: value, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(value)
        var paragraph = AttributedString()
        if case .text(let text) = prose.last {
            paragraph = text
            prose.removeLast()
        }
        for run in content.runs {
            if let path = (run.imageURL ?? run.link)?.localReplyPath,
               ["png", "jpg", "jpeg", "gif"].contains((path as NSString).pathExtension.lowercased()) {
                if !paragraph.characters.isEmpty { prose.append(.text(paragraph)); paragraph = AttributedString() }
                prose.append(.image(path))
            } else {
                var span = AttributedString(content[run.range])
                if let url = run.link, let file = ProjectHTML(link: url) { span.link = file.previewURL }
                paragraph.append(span)
            }
        }
        if !paragraph.characters.isEmpty { prose.append(.text(paragraph)) }
    }
}
