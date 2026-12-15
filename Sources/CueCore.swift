import Foundation

struct RecognizedToken {
    let substring: String
    let timestamp: TimeInterval
}

func stitchTranscript(_ tokens: [String]) -> (text: String, offsets: [Int]) {
    var text = ""
    var offsets: [Int] = []
    for token in tokens {
        if let a = text.unicodeScalars.last, let b = token.unicodeScalars.first,
           a.isASCII, b.isASCII, CharacterSet.alphanumerics.contains(a), CharacterSet.alphanumerics.contains(b) {
            text += " "
        }
        offsets.append((text as NSString).length)
        text += token
    }
    return (text, offsets)
}

enum CueLevel: Int, Comparable {
    case mention = 1, question = 2
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

struct CueMatch {
    let level: CueLevel
    let alias: String
    let range: NSRange
}

struct CueDetector {
    let aliases: [String]

    func detect(_ text: String) -> CueMatch? {
        return matches(text).max { a, b in
            a.level == b.level ? a.range.location < b.range.location : a.level < b.level
        }
    }

    func matches(_ text: String) -> [CueMatch] {
        let ns = text as NSString
        var found: [CueMatch] = []
        for alias in aliases where !alias.trimmingCharacters(in: .whitespaces).isEmpty {
            let escaped = NSRegularExpression.escapedPattern(for: alias)
            // Latin aliases must be whole words: Adam must not match "Madam".
            let latin = alias.unicodeScalars.allSatisfy { $0.isASCII }
            let pattern = latin ? "(?i)(?<![A-Za-z0-9_])\(escaped)(?![A-Za-z0-9_])" : escaped
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            for m in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let start = max(0, m.range.location - 22)
                let end = min(ns.length, NSMaxRange(m.range) + 65)
                let nearby = ns.substring(with: NSRange(location: start, length: end - start)).lowercased()
                let after = ns.substring(with: NSRange(location: NSMaxRange(m.range), length: end - NSMaxRange(m.range))).lowercased()
                let normalized = nearby.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? nearby
                let normalizedAfter = after.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? after
                let direct = ["在吗", "在不在", "说一下", "讲一下", "介绍一下", "你怎么看", "你觉得", "你来", "你能", "你这边", "你们这边", "请回答", "麻烦", "can you", "could you", "are you", "what do you", "your thoughts", "please"].contains { normalized.contains($0) }
                let addressedQuestion = normalizedAfter.contains("?") || normalizedAfter.contains("？") || normalizedAfter.contains("多少") || normalizedAfter.contains("怎么样")
                let historical = ["之前", "上次", "昨天", "刚才", "previously", "earlier"].contains { normalized.contains($0) }
                let level: CueLevel = direct || (addressedQuestion && !historical) ? .question : .mention
                found.append(CueMatch(level: level, alias: alias, range: m.range))
            }
        }
        return found.sorted { a, b in
            a.range.location == b.range.location ? a.range.length > b.range.length : a.range.location > b.range.location
        }
    }
}

struct CueGate {
    private var delivered: [String: CueLevel] = [:]
    private var lastStrong: Date = .distantPast
    mutating func accept(key: String, level: CueLevel, now: Date) -> Bool {
        if let old = delivered[key], old >= level { return false }
        // A mention may upgrade to a question as partial transcription grows.
        // Do not mark suppressed events delivered: retry on the next partial.
        if level == .question && now.timeIntervalSince(lastStrong) < 4 { return false }
        delivered[key] = level
        if level == .question { lastStrong = now }
        return true
    }
    mutating func reset() { delivered.removeAll(); lastStrong = .distantPast }
}

struct TranscriptLine: Identifiable {
    let id: String
    let date: Date
    let text: String
}

struct ContextBuffer {
    var lines: [TranscriptLine] = []
    mutating func put(id: String, date: Date, text: String, now: Date) {
        if let index = lines.firstIndex(where: { $0.id == id }) { lines.remove(at: index) }
        if !text.isEmpty { lines.append(TranscriptLine(id: id, date: date, text: text)) }
        lines.removeAll { now.timeIntervalSince($0.date) > 90 }
        lines.sort { $0.date < $1.date }
    }
    mutating func prune(now: Date) { lines.removeAll { now.timeIntervalSince($0.date) > 90 } }
    var text: String { stitchTranscript(lines.map(\.text)).text }
}
