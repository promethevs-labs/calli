import Foundation

/// A light reading of a reply's markdown: headings and paragraphs, with
/// inline styles (bold, italic, code, links) inside each.
enum ChatMarkdown {
    struct Block: Equatable, Identifiable {
        let id: Int
        let isHeading: Bool
        let text: AttributedString
    }

    static func blocks(_ text: String) -> [Block] {
        var blocks: [Block] = []
        var paragraph: [String] = []

        func flushParagraph() {
            let joined = paragraph.joined(separator: "\n")
            paragraph = []
            guard !joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            blocks.append(Block(id: blocks.count, isHeading: false, text: inline(joined)))
        }

        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                flushParagraph()
            } else if let heading = headingText(trimmed) {
                flushParagraph()
                blocks.append(Block(id: blocks.count, isHeading: true, text: inline(heading)))
            } else {
                paragraph.append(line)
            }
        }
        flushParagraph()
        return blocks
    }

    /// The text of an ATX heading (`# Title` to `###### Title`), or nil.
    static func headingText(_ line: String) -> String? {
        let hashes = line.prefix { $0 == "#" }
        guard (1...6).contains(hashes.count) else { return nil }
        let rest = line.dropFirst(hashes.count)
        guard rest.first == " " else { return nil }
        let title = rest.trimmingCharacters(in: .whitespaces)
        return title.isEmpty ? nil : title
    }

    private static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}
