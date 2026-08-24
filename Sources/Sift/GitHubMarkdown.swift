import SwiftUI

/// A small, dependency-free renderer for the subset of GitHub-flavoured
/// markdown that actually shows up in issue/PR bodies and comments:
/// paragraphs (with inline **bold**/*italic*/`code`/links), headings,
/// bullet lists, checklists, tables, and fenced code blocks. Not a full
/// CommonMark implementation — images and nested lists render as plain text
/// rather than crash or vanish.
enum GitHubMarkdown {
    enum Block {
        case heading(String, level: Int)
        case paragraph(AttributedString)
        case bulletList([AttributedString])
        case checklist([(checked: Bool, text: AttributedString)])
        case code(String)
        case table(header: [AttributedString], rows: [[AttributedString]])
    }

    static func parse(_ text: String) -> [Block] {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var blocks: [Block] = []
        var i = 0

        while i < lines.count {
            let raw = lines[i]
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { i += 1; continue }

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

            // A table is a pipe-row immediately followed by a delimiter row
            // (the `| --- | --- |` line under the header) — that's the only
            // thing that reliably tells a table apart from a stray line that
            // happens to contain a "|".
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
                    || isTableRow(nextTrimmed) {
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

    /// Inline styling (bold/italic/code/links) via Foundation's markdown
    /// parser — block-level syntax isn't recognised by it, which is exactly
    /// why block splitting happens above instead.
    private static func inline(_ text: String) -> AttributedString {
        (try? AttributedString(
            markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )) ?? AttributedString(text)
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
                        .font(.system(size: 11.5, design: .monospaced))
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
                }
            }
        }
    }
}

/// A GitHub-flavoured markdown table, rendered as an actual grid rather than
/// raw `| a | b |` text. Horizontally scrolls instead of clipping if it's
/// wider than the detail sheet.
private struct GitHubMarkdownTable: View {
    let header: [AttributedString]
    let rows: [[AttributedString]]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .topLeading, horizontalSpacing: 18, verticalSpacing: 7) {
                GridRow {
                    ForEach(Array(header.enumerated()), id: \.offset) { _, cell in
                        Text(cell)
                            .font(.system(size: 12, weight: .semibold))
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
                Divider().gridCellColumns(max(header.count, 1))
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
