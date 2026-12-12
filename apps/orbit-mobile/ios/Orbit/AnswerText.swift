import SwiftUI

// Keep fenced code literal (including indentation) while an incomplete fence
// is still arriving. Inline Markdown preserves prose line breaks.
struct AnswerText: View {
    let text: String
    let core: Connection
    let sessionBase: String
    @State private var copied: Int?
    private struct Part { let language: String?; var lines: [String] }
    private var parts: [Part] {
        var result: [Part] = []
        var part = Part(language: nil, lines: [])
        var fence = ""
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let marker = String(trimmed.prefix(while: { $0 == "`" }))
            if marker.count >= 3, fence.isEmpty || (marker.count >= fence.count && trimmed == marker) {
                if !part.lines.isEmpty { result.append(part) }
                if fence.isEmpty {
                    fence = marker
                    part = Part(language: String(trimmed.dropFirst(marker.count)), lines: [])
                } else {
                    fence = ""
                    part = Part(language: nil, lines: [])
                }
            } else { part.lines.append(line) }
        }
        if !part.lines.isEmpty { result.append(part) }
        return result
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                let value = part.lines.joined(separator: "\n")
                if let language = part.language {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack {
                            Text(language.isEmpty ? "代码" : language).font(.caption.monospaced())
                            Spacer()
                            Button {
                                UIPasteboard.general.string = value
                                copied = index
                            } label: {
                                Image(systemName: copied == index ? "checkmark" : "doc.on.doc").frame(width: 44, height: 44)
                            }.accessibilityLabel("复制代码")
                        }
                        ScrollView(.horizontal) { Text(verbatim: value).font(.callout.monospaced()).textSelection(.enabled).padding(.bottom, 10) }
                    }.padding(.horizontal, 12).background(Color.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
                } else {
                    ForEach(Array(Self.prose(value).enumerated()), id: \.offset) { _, piece in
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
        }.frame(maxWidth: .infinity, alignment: .leading)
    }


    private enum Piece {
        case text(AttributedString)
        case image(String)
    }

    private static func prose(_ value: String) -> [Piece] {
        guard let content = try? AttributedString(markdown: value, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else {
            return [.text(AttributedString(value))]
        }
        var pieces: [Piece] = []
        var paragraph = AttributedString()
        for run in content.runs {
            if let path = (run.imageURL ?? run.link)?.localReplyPath,
               ["png", "jpg", "jpeg", "gif"].contains((path as NSString).pathExtension.lowercased()) {
                if !paragraph.characters.isEmpty { pieces.append(.text(paragraph)); paragraph = AttributedString() }
                pieces.append(.image(path))
            } else {
                var span = AttributedString(content[run.range])
                if let url = run.link, let file = ProjectHTML(link: url) { span.link = file.previewURL }
                paragraph.append(span)
            }
        }
        if !paragraph.characters.isEmpty { pieces.append(.text(paragraph)) }
        return pieces
    }
}
