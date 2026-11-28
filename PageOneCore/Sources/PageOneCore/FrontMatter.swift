import Foundation

/// A value in Page One's small YAML subset: scalars, flat lists and one-level maps.
public indirect enum YAMLValue: Hashable, Sendable {
    /// A string scalar. Quoted on output when YAML would misread it.
    case scalar(String)
    /// A value written verbatim (numbers, booleans, dates).
    case plain(String)
    case list([String])
    case map([YAMLField])

    public var stringValue: String? {
        switch self {
        case .scalar(let s), .plain(let s): return s
        default: return nil
        }
    }
}

public struct YAMLField: Hashable, Sendable {
    public var key: String
    public var value: YAMLValue

    public init(_ key: String, _ value: YAMLValue) {
        self.key = key
        self.value = value
    }
}

/// A front matter field Page One does not interpret, preserved exactly as written.
public struct RawFrontMatterField: Hashable, Sendable, Codable {
    public var key: String
    /// The key line and any indented child lines, without a trailing newline.
    public var raw: String

    public init(key: String, raw: String) {
        self.key = key
        self.raw = raw
    }
}

/// Reads and writes the YAML front matter block at the top of a Markdown file.
///
/// This is deliberately a small subset of YAML — enough for Obsidian-style properties —
/// so the format stays predictable. Anything it does not understand is kept as raw text.
public enum FrontMatter {
    public struct ParsedField: Sendable {
        public var key: String
        public var value: YAMLValue
        public var raw: String
    }

    /// Splits a document into its front matter text (if any) and body.
    public static func split(_ document: String) -> (yaml: String?, body: String) {
        let text = document.replacingOccurrences(of: "\r\n", with: "\n")
        guard text.hasPrefix("---\n") else { return (nil, text) }
        let afterOpen = text.index(text.startIndex, offsetBy: 4)
        var searchStart = afterOpen
        while let range = text.range(of: "---", range: searchStart..<text.endIndex) {
            let atLineStart = range.lowerBound == afterOpen || text[text.index(before: range.lowerBound)] == "\n"
            let atLineEnd = range.upperBound == text.endIndex || text[range.upperBound] == "\n"
            if atLineStart && atLineEnd {
                var yaml = String(text[afterOpen..<range.lowerBound])
                if yaml.hasSuffix("\n") { yaml.removeLast() }
                var body = range.upperBound == text.endIndex ? "" : String(text[text.index(after: range.upperBound)...])
                if body.hasPrefix("\n") { body.removeFirst() }
                return (yaml, body)
            }
            searchStart = range.upperBound
        }
        return (nil, text)
    }

    /// Parses front matter text into ordered fields, keeping each field's raw text.
    public static func parse(_ yaml: String) -> [ParsedField] {
        let lines = yaml.components(separatedBy: "\n")
        var fields: [ParsedField] = []
        var i = 0
        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { i += 1; continue }
            // Comments and stray indented lines are kept verbatim under an empty key.
            guard !line.hasPrefix(" "), !line.hasPrefix("\t"), !line.hasPrefix("#"),
                  let colon = keyColon(in: line) else {
                fields.append(ParsedField(key: "", value: .scalar(""), raw: line))
                i += 1
                continue
            }
            let key = unquote(String(line[..<colon]).trimmingCharacters(in: .whitespaces))
            let rest = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            var rawLines = [line]
            var children: [String] = []
            i += 1
            while i < lines.count {
                let next = lines[i]
                let isChild = next.hasPrefix(" ") || next.hasPrefix("\t") || next.hasPrefix("- ") || next == "-"
                guard isChild else { break }
                children.append(next)
                rawLines.append(next)
                i += 1
            }
            let value: YAMLValue
            if rest.isEmpty {
                let content = children.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                if content.first?.hasPrefix("-") == true {
                    value = .list(content.compactMap { item in
                        guard item.hasPrefix("-") else { return nil }
                        return unquote(String(item.dropFirst()).trimmingCharacters(in: .whitespaces))
                    })
                } else if !content.isEmpty {
                    let indent = children.first.map { $0.prefix { $0 == " " || $0 == "\t" }.count } ?? 0
                    value = .map(children.compactMap { child in
                        let childIndent = child.prefix { $0 == " " || $0 == "\t" }.count
                        guard childIndent == indent, let c = keyColon(in: child) else { return nil }
                        let k = unquote(String(child[..<c]).trimmingCharacters(in: .whitespaces))
                        let v = String(child[child.index(after: c)...]).trimmingCharacters(in: .whitespaces)
                        return YAMLField(k, .scalar(unquote(v)))
                    })
                } else {
                    value = .scalar("")
                }
            } else if rest.hasPrefix("[") && rest.hasSuffix("]") {
                value = .list(splitFlowList(String(rest.dropFirst().dropLast())))
            } else {
                value = .scalar(unquote(rest))
            }
            fields.append(ParsedField(key: key, value: value, raw: rawLines.joined(separator: "\n")))
        }
        return fields
    }

    /// Renders one field as YAML lines (no trailing newline).
    public static func render(_ field: YAMLField) -> String {
        switch field.value {
        case .scalar(let s):
            return "\(field.key): \(quoteIfNeeded(s))"
        case .plain(let s):
            return "\(field.key): \(s)"
        case .list(let items):
            return "\(field.key): [" + items.map { quoteIfNeeded($0, inFlow: true) }.joined(separator: ", ") + "]"
        case .map(let children):
            let lines = children.map { "  " + render($0) }
            return ([field.key + ":"] + lines).joined(separator: "\n")
        }
    }

    // MARK: - Scalars

    static func keyColon(in line: String) -> String.Index? {
        var inSingle = false, inDouble = false
        var index = line.startIndex
        while index < line.endIndex {
            let c = line[index]
            if c == "'" && !inDouble { inSingle.toggle() }
            if c == "\"" && !inSingle { inDouble.toggle() }
            if c == ":" && !inSingle && !inDouble {
                let next = line.index(after: index)
                if next == line.endIndex || line[next] == " " || line[next] == "\t" { return index }
            }
            index = line.index(after: index)
        }
        return nil
    }

    static func unquote(_ value: String) -> String {
        if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
            var out = ""
            var chars = value.dropFirst().dropLast().makeIterator()
            while let c = chars.next() {
                guard c == "\\", let n = chars.next() else { out.append(c); continue }
                switch n {
                case "n": out.append("\n")
                case "t": out.append("\t")
                case "\"": out.append("\"")
                case "\\": out.append("\\")
                default: out.append("\\"); out.append(n)
                }
            }
            return out
        }
        if value.count >= 2, value.hasPrefix("'"), value.hasSuffix("'") {
            return String(value.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
        }
        return value
    }

    static func splitFlowList(_ inner: String) -> [String] {
        var items: [String] = []
        var current = ""
        var inSingle = false, inDouble = false
        for c in inner {
            if c == "'" && !inDouble { inSingle.toggle() }
            if c == "\"" && !inSingle { inDouble.toggle() }
            if c == "," && !inSingle && !inDouble {
                items.append(current)
                current = ""
            } else {
                current.append(c)
            }
        }
        items.append(current)
        return items
            .map { unquote($0.trimmingCharacters(in: .whitespaces)) }
            .filter { !$0.isEmpty }
    }

    static func quoteIfNeeded(_ s: String, inFlow: Bool = false) -> String {
        guard needsQuotes(s, inFlow: inFlow) else { return s }
        let escaped = s
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\t", with: "\\t")
        return "\"\(escaped)\""
    }

    static func needsQuotes(_ s: String, inFlow: Bool) -> Bool {
        if s.isEmpty { return true }
        if let first = s.first, "-?:,[]{}#&*!|>'\"%@` ".contains(first) { return true }
        if s.hasSuffix(" ") || s.hasSuffix(":") { return true }
        if s.contains(": ") || s.contains(" #") || s.contains("\n") || s.contains("\t") { return true }
        if inFlow, s.contains(where: { ",[]{}".contains($0) }) { return true }
        let reserved: Set<String> = ["true", "false", "yes", "no", "on", "off", "null", "~"]
        if reserved.contains(s.lowercased()) { return true }
        if Double(s) != nil { return true }
        return false
    }
}
