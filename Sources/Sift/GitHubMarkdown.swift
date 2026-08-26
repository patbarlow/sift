import SwiftUI

/// A small, dependency-free renderer for the subset of GitHub-flavoured
/// markdown that actually shows up in issue/PR bodies and comments:
/// paragraphs (with inline **bold**/*italic*/`code`/links), headings,
/// bullet lists, checklists, tables, thematic breaks, and fenced code
/// blocks. Also tolerates the raw HTML many bots paste directly into
/// comments (`<table>`, `<hr/>`, `<strong>`, `<a href>`, `<img>`, entities
/// like `&nbsp;`) by converting it to the markdown equivalent before block
/// parsing, rather than showing literal tags. Not a full HTML/CommonMark
/// implementation — deeply nested or unusual markup falls back to plain
/// text rather than crashing or vanishing.
enum GitHubMarkdown {
    enum Block {
        case heading(String, level: Int)
        case paragraph(AttributedString)
        case bulletList([AttributedString])
        case checklist([(checked: Bool, text: AttributedString)])
        case code(String)
        case table(header: [AttributedString], rows: [[AttributedString]])
        case divider
    }

    static func parse(_ rawText: String) -> [Block] {
        // Raw <table>...</table> HTML is pulled out first and parsed
        // structurally (cells often contain their own tags/entities), then
        // spliced back in via a placeholder line so the rest of the text —
        // including whatever surrounds the table — still flows through the
        // normal line-based parser below.
        var tableBlocks: [Block] = []
        var text = rawText.replacingOccurrences(of: "\r\n", with: "\n")
        while let range = firstTagRange(text, tag: "table") {
            let rows = parseHTMLTable(String(text[range]))
            let placeholder = "\u{0}TABLE\(tableBlocks.count)\u{0}"
            tableBlocks.append(.table(header: [], rows: rows))
            text.replaceSubrange(range, with: "\n\n\(placeholder)\n\n")
        }
        text = convertInlineHTML(text)

        let lines = text.components(separatedBy: "\n")
        var blocks: [Block] = []
        var i = 0

        while i < lines.count {
            let raw = lines[i]
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { i += 1; continue }

            if let idx = tablePlaceholderIndex(trimmed) {
                blocks.append(tableBlocks[idx])
                i += 1
                continue
            }

            if isThematicBreak(trimmed) {
                blocks.append(.divider)
                i += 1
                continue
            }

            if trimmed.hasPrefix("```") {
                i += 1
                var codeLines: [String] = []
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    codeLines.append(lines[i])
                    i += 1
                }
                i += 1 // skip closing fence
                blocks.append(.code(codeLines.joined(separator: "\n")))
                continue
            }

            if let (level, headingText) = headingLevel(trimmed) {
                blocks.append(.heading(headingText, level: level))
                i += 1
                continue
            }

            if isChecklistLine(trimmed) {
                var items: [(Bool, AttributedString)] = []
                while i < lines.count, isChecklistLine(lines[i].trimmingCharacters(in: .whitespaces)) {
                    let (checked, text) = parseChecklistLine(lines[i].trimmingCharacters(in: .whitespaces))
                    items.append((checked, inline(text)))
                    i += 1
                }
                blocks.append(.checklist(items))
                continue
            }

            if isBulletLine(trimmed) {
                var items: [AttributedString] = []
                while i < lines.count, isBulletLine(lines[i].trimmingCharacters(in: .whitespaces)) {
                    let text = String(lines[i].trimmingCharacters(in: .whitespaces).dropFirst(2))
                    items.append(inline(text))
                    i += 1
                }
                blocks.append(.bulletList(items))
                continue
            }

            // A markdown table is a pipe-row immediately followed by a
            // delimiter row (the `| --- | --- |` line under the header) —
            // that's the only thing that reliably tells a table apart from
            // a stray line that happens to contain a "|".
            if isTableRow(trimmed), i + 1 < lines.count,
               isTableDelimiterRow(lines[i + 1].trimmingCharacters(in: .whitespaces)) {
                let columnCount = max(splitRow(trimmed).count, 1)
                let header = padded(splitRow(trimmed), to: columnCount).map { inline($0) }
                i += 2 // header + delimiter
                var rows: [[AttributedString]] = []
                while i < lines.count, isTableRow(lines[i].trimmingCharacters(in: .whitespaces)) {
                    rows.append(padded(splitRow(lines[i].trimmingCharacters(in: .whitespaces)), to: columnCount).map { inline($0) })
                    i += 1
                }
                blocks.append(.table(header: header, rows: rows))
                continue
            }

            // Paragraph: collect lines until a blank line or the start of a
            // different block type.
            var paraLines: [String] = [raw]
            i += 1
            while i < lines.count {
                let next = lines[i]
                let nextTrimmed = next.trimmingCharacters(in: .whitespaces)
                if nextTrimmed.isEmpty || nextTrimmed.hasPrefix("```")
                    || headingLevel(nextTrimmed) != nil
                    || isBulletLine(nextTrimmed) || isChecklistLine(nextTrimmed)
                    || isTableRow(nextTrimmed) || isThematicBreak(nextTrimmed)
                    || tablePlaceholderIndex(nextTrimmed) != nil {
                    break
                }
                paraLines.append(next)
                i += 1
            }
            blocks.append(.paragraph(inline(paraLines.joined(separator: "\n"))))
        }

        return blocks
    }

    // MARK: - Line classification

    private static func headingLevel(_ line: String) -> (Int, String)? {
        guard line.hasPrefix("#") else { return nil }
        var level = 0
        var idx = line.startIndex
        while idx < line.endIndex, line[idx] == "#", level < 6 {
            level += 1
            idx = line.index(after: idx)
        }
        guard level > 0, idx < line.endIndex, line[idx] == " " else { return nil }
        return (level, String(line[line.index(after: idx)...]).trimmingCharacters(in: .whitespaces))
    }

    private static func isBulletLine(_ line: String) -> Bool {
        (line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("+ "))
            && !isChecklistLine(line)
    }

    private static func isChecklistLine(_ line: String) -> Bool {
        line.hasPrefix("- [ ] ") || line.hasPrefix("- [x] ") || line.hasPrefix("- [X] ")
    }

    private static func parseChecklistLine(_ line: String) -> (Bool, String) {
        let checked = line.hasPrefix("- [x] ") || line.hasPrefix("- [X] ")
        return (checked, String(line.dropFirst(6)))
    }

    private static func isTableRow(_ line: String) -> Bool {
        line.hasPrefix("|") && line.hasSuffix("|") && line.count > 1
    }

    /// The `| --- | :---: | ---: |` row under a table header — every cell is
    /// only dashes and optional alignment colons.
    private static func isTableDelimiterRow(_ line: String) -> Bool {
        guard isTableRow(line) else { return false }
        let cells = splitRow(line)
        guard !cells.isEmpty else { return false }
        return cells.allSatisfy { cell in
            !cell.isEmpty && cell.allSatisfy { $0 == "-" || $0 == ":" }
        }
    }

    private static func splitRow(_ line: String) -> [String] {
        var s = Substring(line)
        if s.hasPrefix("|") { s.removeFirst() }
        if s.hasSuffix("|") { s.removeLast() }
        return s.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// Pads (or truncates) a row to the header's column count — a malformed
    /// table with a ragged row shouldn't throw off the whole grid's columns.
    private static func padded(_ cells: [String], to count: Int) -> [String] {
        if cells.count == count { return cells }
        if cells.count > count { return Array(cells.prefix(count)) }
        return cells + Array(repeating: "", count: count - cells.count)
    }

    /// A line of 3+ matching `-`/`*`/`_` (optionally space-separated) — the
    /// markdown "thematic break". `<hr>`/`<hr/>` is rewritten to `---` by
    /// `convertInlineHTML` before this ever runs, so both forms land here.
    private static func isThematicBreak(_ line: String) -> Bool {
        for marker in ["-", "*", "_"] {
            let stripped = line.replacingOccurrences(of: " ", with: "")
            if stripped.count >= 3, stripped.allSatisfy({ $0 == Character(marker) }) {
                return true
            }
        }
        return false
    }

    private static func tablePlaceholderIndex(_ line: String) -> Int? {
        guard line.hasPrefix("\u{0}TABLE"), line.hasSuffix("\u{0}") else { return nil }
        let digits = line.dropFirst(6).dropLast()
        return Int(digits)
    }

    /// Inline styling (bold/italic/code/links) via Foundation's markdown
    /// parser — block-level syntax isn't recognised by it, which is exactly
    /// why block splitting happens above instead.
    private static func inline(_ text: String) -> AttributedString {
        var result = (try? AttributedString(
            markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )) ?? AttributedString(text)
        result.styleInlineCode(size: 12.5)
        return result
    }

    // MARK: - Raw HTML tolerance

    /// Range of a full `<tag>...</tag>` element, tags-inclusive, or nil if
    /// not found. Used to pull `<table>` blocks out before line parsing.
    private static func firstTagRange(_ text: String, tag: String) -> Range<String.Index>? {
        guard let openStart = text.range(of: "<\(tag)", options: [.caseInsensitive]) else { return nil }
        guard let closeRange = text.range(of: "</\(tag)>", options: [.caseInsensitive], range: openStart.upperBound..<text.endIndex) else {
            return nil
        }
        return openStart.lowerBound..<closeRange.upperBound
    }

    /// Cell text for each `<tr>` in an HTML table, tags stripped/converted
    /// and entities decoded. Treated as a headerless grid (see
    /// `GitHubMarkdownTable`) since bots rarely mark up a real `<thead>` —
    /// most of these are simple key/value status tables.
    private static func parseHTMLTable(_ html: String) -> [[AttributedString]] {
        var rows: [[AttributedString]] = []
        var searchRange = html.startIndex..<html.endIndex
        while let trStart = html.range(of: "<tr", options: [.caseInsensitive], range: searchRange),
              let trEnd = html.range(of: "</tr>", options: [.caseInsensitive], range: trStart.upperBound..<html.endIndex) {
            let rowHTML = String(html[trStart.lowerBound..<trEnd.upperBound])
            var cells: [AttributedString] = []
            var cellSearch = rowHTML.startIndex..<rowHTML.endIndex
            while let cellStart = firstCellStart(rowHTML, from: cellSearch),
                  let cellEnd = firstCellEnd(rowHTML, from: cellStart.upperBound) {
                let inner = String(rowHTML[cellStart.upperBound..<cellEnd.lowerBound])
                cells.append(inline(convertInlineHTML(inner).trimmingCharacters(in: .whitespacesAndNewlines)))
                cellSearch = cellEnd.upperBound..<rowHTML.endIndex
            }
            if !cells.isEmpty { rows.append(cells) }
            searchRange = trEnd.upperBound..<html.endIndex
        }
        return rows
    }

    private static func firstCellStart(_ text: String, from: Range<String.Index>) -> Range<String.Index>? {
        let td = text.range(of: "<td", options: [.caseInsensitive], range: from)
        let th = text.range(of: "<th", options: [.caseInsensitive], range: from)
        let candidates = [td, th].compactMap { $0 }
        guard let earliest = candidates.min(by: { $0.lowerBound < $1.lowerBound }) else { return nil }
        // Advance past the opening tag's ">" so callers get inner content only.
        guard let close = text.range(of: ">", range: earliest.upperBound..<text.endIndex) else { return nil }
        return earliest.lowerBound..<close.upperBound
    }

    private static func firstCellEnd(_ text: String, from: String.Index) -> Range<String.Index>? {
        let tdEnd = text.range(of: "</td>", options: [.caseInsensitive], range: from..<text.endIndex)
        let thEnd = text.range(of: "</th>", options: [.caseInsensitive], range: from..<text.endIndex)
        return [tdEnd, thEnd].compactMap { $0 }.min { $0.lowerBound < $1.lowerBound }
    }

    /// Rewrites the common inline HTML bots paste into comments (`<br>`,
    /// `<hr>`, `<strong>`/`<b>`, `<em>`/`<i>`, `<code>`, `<a href>`, `<img
    /// alt>`) into markdown-equivalent text, decodes named entities, and
    /// strips any tag it doesn't specifically understand rather than
    /// leaving literal angle brackets in the rendered text.
    private static func convertInlineHTML(_ input: String) -> String {
        var s = input

        func replace(_ pattern: String, with template: String, options: NSRegularExpression.Options = [.caseInsensitive, .dotMatchesLineSeparators]) {
            guard let re = try? NSRegularExpression(pattern: pattern, options: options) else { return }
            let range = NSRange(s.startIndex..<s.endIndex, in: s)
            s = re.stringByReplacingMatches(in: s, range: range, withTemplate: template)
        }

        replace("<br\\s*/?>", with: "\n")
        replace("<hr\\s*/?>", with: "\n\n---\n\n")

        // Images: keep alt text if present (often the only meaningful
        // content, e.g. a status badge), otherwise drop entirely — an inline
        // image can't render as flowing text either way.
        replace("<img[^>]*\\balt=\"([^\"]*)\"[^>]*/?>", with: "$1")
        replace("<img[^>]*\\balt='([^']*)'[^>]*/?>", with: "$1")
        replace("<img[^>]*/?>", with: "")

        // Links: convert to markdown so the existing inline parser makes
        // them tappable. Non-greedy so "</a>...</a>" pairs don't merge.
        replace("<a[^>]*\\bhref=\"([^\"]*)\"[^>]*>(.*?)</a>", with: "[$2]($1)")
        replace("<a[^>]*\\bhref='([^']*)'[^>]*>(.*?)</a>", with: "[$2]($1)")

        replace("</?(strong|b)>", with: "**")
        replace("</?(em|i)>", with: "*")
        replace("</?code>", with: "`")

        // Anything else (div, p, span, details, summary, sub, sup, table
        // remnants if this ran on already-extracted cell content, ...):
        // drop the tag, keep its content flowing as plain text.
        replace("<[^>]+>", with: "")

        // Named entities bots commonly use in generated status comments.
        let entities: [String: String] = [
            "&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">",
            "&quot;": "\"", "&#39;": "'", "&apos;": "'",
        ]
        for (entity, value) in entities {
            s = s.replacingOccurrences(of: entity, with: value)
        }

        // Numeric entities — decimal (&#9989; = ✅) and hex (&#x2705;).
        s = decodeNumericEntities(s)

        return s
    }

    private static func decodeNumericEntities(_ input: String) -> String {
        guard let re = try? NSRegularExpression(pattern: "&#(x[0-9A-Fa-f]+|[0-9]+);") else { return input }
        var result = ""
        var lastEnd = input.startIndex
        let ns = input as NSString
        re.enumerateMatches(in: input, range: NSRange(location: 0, length: ns.length)) { match, _, _ in
            guard let match, let range = Range(match.range, in: input),
                  let codeRange = Range(match.range(at: 1), in: input) else { return }
            result += input[lastEnd..<range.lowerBound]
            let code = String(input[codeRange])
            let value = code.hasPrefix("x") ? UInt32(code.dropFirst(), radix: 16) : UInt32(code)
            if let value, let scalar = Unicode.Scalar(value) {
                result += String(Character(scalar))
            } else {
                result += input[range] // leave malformed entities as-is
            }
            lastEnd = range.upperBound
        }
        result += input[lastEnd...]
        return result
    }
}

/// Renders parsed blocks. Redaction bypasses this entirely upstream (the
/// caller falls back to plain redacted text) since PII-scrubbing an
/// AttributedString isn't worth the complexity.
struct GitHubMarkdownView: View {
    let text: String

    var body: some View {
        let blocks = GitHubMarkdown.parse(text)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .heading(let text, let level):
                    Text(text)
                        .font(.system(size: level <= 2 ? 14 : 13, weight: .semibold))
                        .fixedSize(horizontal: false, vertical: true)

                case .paragraph(let text):
                    Text(text)
                        .font(.system(size: 13))
                        .foregroundStyle(Color.primary.opacity(0.9))
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)

                case .bulletList(let items):
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                            HStack(alignment: .top, spacing: 7) {
                                Text("•").foregroundStyle(.secondary)
                                Text(item).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(Color.primary.opacity(0.9))

                case .checklist(let items):
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                            HStack(alignment: .top, spacing: 7) {
                                Image(systemName: item.checked ? "checkmark.square.fill" : "square")
                                    .font(.system(size: 12))
                                    .foregroundStyle(item.checked ? Color.secondary : Color.secondary.opacity(0.6))
                                Text(item.text)
                                    .strikethrough(item.checked)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(Color.primary.opacity(0.9))

                case .code(let code):
                    Text(code)
                        .font(.iosevka(size: 11.5))
                        .foregroundStyle(Color.primary.opacity(0.85))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.primary.opacity(0.06))
                        )

                case .table(let header, let rows):
                    GitHubMarkdownTable(header: header, rows: rows)

                case .divider:
                    Divider().padding(.vertical, 2)
                }
            }
        }
    }
}

/// A GitHub-flavoured markdown table, rendered as an actual grid rather than
/// raw `| a | b |` text. Horizontally scrolls instead of clipping if it's
/// wider than the detail sheet. An empty header (HTML-table conversions —
/// see `parseHTMLTable`) skips the bold row + divider and renders a plain
/// grid, since those rarely have real header semantics.
private struct GitHubMarkdownTable: View {
    let header: [AttributedString]
    let rows: [[AttributedString]]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .topLeading, horizontalSpacing: 18, verticalSpacing: 7) {
                if !header.isEmpty {
                    GridRow {
                        ForEach(Array(header.enumerated()), id: \.offset) { _, cell in
                            Text(cell)
                                .font(.system(size: 12, weight: .semibold))
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    Divider().gridCellColumns(max(header.count, 1))
                }
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            Text(cell)
                                .font(.system(size: 12))
                                .foregroundStyle(Color.primary.opacity(0.9))
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                }
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.04))
            )
        }
    }
}
