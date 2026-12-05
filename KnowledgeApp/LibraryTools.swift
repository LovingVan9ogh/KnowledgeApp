import Foundation
import NaturalLanguage
import SwiftUI
import SwiftData

struct NotePassage: Identifiable {
    let id = UUID()
    let note: Note
    let text: String
}

enum LibraryTools {
    static func highlighted(_ text: String, query: String) -> AttributedString {
        var result = AttributedString(text)
        guard !query.isEmpty else { return result }
        var start = text.startIndex
        while start < text.endIndex,
              let range = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive], range: start..<text.endIndex) {
            if let attributedRange = Range(range, in: result) {
                result[attributedRange].backgroundColor = .yellow.opacity(0.35)
            }
            start = range.upperBound
        }
        return result
    }

    static func snippet(_ body: String, query: String) -> String {
        guard !body.isEmpty else { return "" }
        let match = query.isEmpty ? nil : body.range(of: query, options: [.caseInsensitive, .diacriticInsensitive])
        let start = match.map { body.index($0.lowerBound, offsetBy: -45, limitedBy: body.startIndex) ?? body.startIndex } ?? body.startIndex
        let minimumEnd = body.index(start, offsetBy: 180, limitedBy: body.endIndex) ?? body.endIndex
        let end = max(minimumEnd, match?.upperBound ?? minimumEnd)
        return (start > body.startIndex ? "…" : "") + String(body[start..<end]) + (end < body.endIndex ? "…" : "")
    }

    static func dailyPick(notes: [Note], days: ClosedRange<Int>, target: Int, now: Date) -> Note? {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        return notes.filter {
            guard let age = calendar.dateComponents([.day], from: calendar.startOfDay(for: $0.createdAt), to: today).day else { return false }
            return days.contains(age)
        }.sorted {
            let a = calendar.dateComponents([.day], from: calendar.startOfDay(for: $0.createdAt), to: today).day ?? 0
            let b = calendar.dateComponents([.day], from: calendar.startOfDay(for: $1.createdAt), to: today).day ?? 0
            if abs(a - target) != abs(b - target) { return abs(a - target) < abs(b - target) }
            if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
            return $0.id.uuidString < $1.id.uuidString
        }.first
    }

    /// 问答检索停用词：过滤疑问词、助词、代词及“存/过/资料/内容/关于/笔记”等高频提问框架词，
    /// 避免单靠常用词命中把无关笔记塞进候选列表。
    private static let questionStopWords: Set<String> = [
        // 中文虚词、代词、量词、语气词
        "的", "了", "是", "在", "我", "你", "他", "她", "它", "我们", "你们", "他们", "自己",
        "有", "没有", "无", "和", "与", "及", "或", "吗", "呢", "吧", "啊", "呀", "嘛",
        "什么", "哪些", "哪", "哪个", "哪里", "哪儿", "如何", "怎么", "怎么样", "怎样", "为什么", "为何",
        "什么时候", "时候", "是否", "能否", "可否", "有没有", "是不是",
        "请", "请问", "帮", "帮我", "一下", "查", "查一下", "找", "找一下", "问", "看看", "看", "告诉",
        "这", "那", "这个", "那个", "这些", "那些", "这里", "那里", "某", "某个",
        "个", "条", "篇", "份", "些", "种", "次", "项", "点", "中", "里", "里面", "上", "下",
        "也", "都", "就", "才", "还", "又", "很", "太", "更", "最", "把", "被", "给", "从", "到", "对", "为",
        "用", "能", "会", "可以", "应该", "需要", "想", "要",
        // 中文问答框架高频词（如「我存过……的资料吗？」「关于……我存过哪些内容？」）
        "存", "存过", "保存", "保存过", "收藏", "收藏过", "收录", "收录过", "记录", "记过", "写过", "过",
        "关于", "有关", "相关", "笔记", "知识库", "库", "资料", "内容", "文章", "信息", "东西", "事情", "问题",
        // 数量提问词（用于触发数字加权，不作为实义词门槛分母）
        "多少", "几个", "几", "多久", "第几", "多少个", "多少种", "多少条", "多少人", "多少次",
        "共有", "总共", "一共", "合计", "总计", "共计",
        // 英文停用词与提问框架词
        "the", "a", "an", "is", "are", "was", "were", "be", "been", "being",
        "of", "to", "in", "on", "at", "for", "with", "about", "from", "by", "as", "into",
        "what", "when", "where", "why", "who", "whom", "whose", "which", "how",
        "do", "does", "did", "have", "has", "had", "can", "could", "will", "would", "should", "may", "might",
        "and", "or", "but", "not", "no", "if", "so", "than", "then",
        "i", "me", "my", "you", "your", "we", "our", "they", "their", "it", "its",
        "this", "that", "these", "those", "any", "some", "all", "many", "much", "there", "here",
        "note", "notes", "saved", "save", "stored", "store", "info", "information", "article", "articles", "content"
    ]

    private static let quantityWords: Set<String> = [
        "多少", "几个", "几", "多久", "第几", "多少个", "多少种", "多少条", "多少人", "多少次"
    ]

    private static func rawTokens(_ text: String) -> [String] {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        var result: [String] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let word = String(text[range]).lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            if word.contains(where: { $0.isLetter || $0.isNumber }) {
                result.append(word)
            }
            return true
        }
        return result
    }

    /// 提取问题中的实义检索词（去停用词、去单字母纯拉丁噪音词）。
    static func contentTerms(in question: String) -> [String] {
        var seen = Set<String>()
        var terms: [String] = []
        for token in rawTokens(question) {
            guard !questionStopWords.contains(token) else { continue }
            let isPureASCII = token.unicodeScalars.allSatisfy { $0.isASCII }
            if isPureASCII && token.count < 2 && token.allSatisfy({ $0.isLetter }) { continue }
            if seen.insert(token).inserted {
                terms.append(token)
            }
        }
        return terms
    }

    private static func words(_ text: String) -> Set<String> {
        Set(contentTerms(in: text))
    }

    /// 最低实义词命中门槛：
    /// - 1 个实义词（如「关于『ai』我存过哪些内容？」）：必须命中 1/1；
    /// - 2 个实义词（如「我存过量子计算的资料吗？」→ 量子 + 计算）：必须同时命中 2/2，单靠「量子」或「计算」不得入选；
    /// - 3 个及以上实义词：至少命中 ceil(count * 0.65) 且不少于 2 个（如 2/3、3/4、4/5）。
    static func minimumRequiredMatches(for termCount: Int) -> Int {
        switch termCount {
        case ...0: return Int.max
        case 1: return 1
        case 2: return 2
        default: return max(2, Int(ceil(Double(termCount) * 0.65)))
        }
    }

    private static func isASCIILetter(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else { return false }
        return (65...90).contains(scalar.value) || (97...122).contains(scalar.value)
    }

    /// 检索单个实义词在文本中的首次命中区间：
    /// - 中文/复合词走不区分大小写子串匹配（适配中文复合词分词差异）；
    /// - 纯 ASCII 英文词要求左右不紧贴其它英文字母（防止 `ai` 误中 `against`/`main`/`detail`），
    ///   同时兼容中文紧贴（`AI工具`）及驼峰词尾大写（`OpenAI`/`MuseAI`）。
    private static func matchRange(of term: String, in text: String) -> Range<String.Index>? {
        let isPureASCIILetters = !term.isEmpty && term.allSatisfy { isASCIILetter($0) }
        guard isPureASCIILetters else {
            return text.range(of: term, options: [.caseInsensitive, .diacriticInsensitive])
        }
        let upperTerm = term.uppercased()
        var searchStart = text.startIndex
        while searchStart < text.endIndex,
              let range = text.range(of: term, options: [.caseInsensitive], range: searchStart..<text.endIndex) {
            let prevChar: Character? = range.lowerBound > text.startIndex ? text[text.index(before: range.lowerBound)] : nil
            let nextChar: Character? = range.upperBound < text.endIndex ? text[range.upperBound] : nil
            let leftIsASCII = prevChar.map { isASCIILetter($0) } ?? false
            let rightIsASCII = nextChar.map { isASCIILetter($0) } ?? false
            if !leftIsASCII && !rightIsASCII {
                return range
            }
            // 允许驼峰专有名词中的全大写缩写（如 OpenAI、MuseAI-Skills 中的 AI）。
            if term.count <= 4,
               String(text[range]) == upperTerm,
               let prev = prevChar, prev.isLowercase,
               !(nextChar?.isLowercase ?? false) {
                return range
            }
            searchStart = range.upperBound
        }
        return nil
    }

    private static func matchedTerms(in text: String, terms: [String]) -> [String] {
        terms.filter { matchRange(of: $0, in: text) != nil }
    }

    /// 按统一相关性门槛与同笔记去重规则过滤候选片段（供 retrieve 与 OrganizationService.answer 无模型路径共用）。
    static func filterRelevant(question: String, passages: [NotePassage]) -> [NotePassage] {
        let terms = contentTerms(in: question)
        guard !terms.isEmpty else { return [] }
        let required = minimumRequiredMatches(for: terms.count)

        var seenByNote: [UUID: Set<String>] = [:]
        var filtered: [NotePassage] = []
        for passage in passages {
            let normalized = passage.text
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !normalized.isEmpty else { continue }
            guard matchedTerms(in: normalized, terms: terms).count >= required else { continue }

            let key = normalized.lowercased()
            var noteSeen = seenByNote[passage.note.id] ?? []
            guard noteSeen.insert(key).inserted else { continue }
            seenByNote[passage.note.id] = noteSeen
            filtered.append(passage)
        }
        return filtered
    }

    private static func bestExcerpt(from text: String, terms: [String]) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 240 else { return trimmed }

        let anchors = terms.compactMap { matchRange(of: $0, in: trimmed)?.lowerBound }
        guard !anchors.isEmpty else { return String(trimmed.prefix(220)) }

        var bestWindow = String(trimmed.prefix(220))
        var bestHitCount = -1
        for anchor in anchors {
            let start = trimmed.index(anchor, offsetBy: -60, limitedBy: trimmed.startIndex) ?? trimmed.startIndex
            let end = trimmed.index(start, offsetBy: 220, limitedBy: trimmed.endIndex) ?? trimmed.endIndex
            let candidate = String(trimmed[start..<end])
            let hits = matchedTerms(in: candidate, terms: terms).count
            if hits > bestHitCount {
                bestHitCount = hits
                bestWindow = candidate
            }
        }
        return bestWindow
    }

    static func retrieve(question: String, notes: [Note]) -> [NotePassage] {
        let raw = Set(rawTokens(question))
        let terms = contentTerms(in: question)
        guard !terms.isEmpty else { return [] }
        let required = minimumRequiredMatches(for: terms.count)

        // A "how many / how long" question wants a sentence with a number in it,
        // and a sentence that states a total ("共有 68 个") beats one that merely
        // mentions a number. Substring matching, not token matching: Chinese
        // compounds like 技能文件 do not always segment into the query word.
        let totalWords = ["共有", "总共", "一共", "合计", "总计", "共计"]
        let wantsNumber = !raw.intersection(quantityWords).isEmpty
        // Search only original text, never generated summaries or tag metadata.
        var all: [(note: Note, text: String, score: Int, words: Int)] = []
        for note in notes {
            let title = OrganizationService.isPoorTitle(note.title, sourceURL: note.sourceURL) ? "" : note.title
            // 同一笔记内先对标题行与正文行去重（避免标题＝正文首行时同一片段出现两次）。
            var seenLines = Set<String>()
            let passages = ([title] + note.body.components(separatedBy: .newlines))
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { line in
                    guard !line.isEmpty else { return false }
                    let key = line.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).lowercased()
                    return seenLines.insert(key).inserted
                }

            let scored = passages.compactMap { text -> (text: String, score: Int, wordCount: Int)? in
                let overlap = matchedTerms(in: text, terms: terms).count
                guard overlap >= required else { return nil }
                var bonus = 0
                if wantsNumber {
                    if text.contains(where: { $0.isNumber }) { bonus += 2 }
                    if totalWords.contains(where: { text.localizedCaseInsensitiveContains($0) }) { bonus += 2 }
                }
                return (text, overlap * 10 + bonus, words(text).count)
            }.sorted { a, b in
                if a.score != b.score { return a.score > b.score }
                return a.wordCount < b.wordCount
            }

            var seenExcerpts = Set<String>()
            var addedForNote = 0
            for entry in scored {
                let excerpt = bestExcerpt(from: entry.text, terms: terms)
                // 截断后的窗口必须仍然满足最低相关性门槛，避免长段两端各碰一词却漏出无关截片。
                guard matchedTerms(in: excerpt, terms: terms).count >= required else { continue }
                let normKey = excerpt.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).lowercased()
                guard seenExcerpts.insert(normKey).inserted else { continue }
                all.append((note, excerpt, entry.score, entry.wordCount))
                addedForNote += 1
                if addedForNote >= 3 { break }
            }
        }
        let ranked = all.sorted { a, b in
            if a.score != b.score { return a.score > b.score }
            return a.words < b.words
        }
        return ranked.prefix(6).map { NotePassage(note: $0.note, text: $0.text) }
    }
}

/// 兼容桥接：保留 `QuestionView` 符号供既有多端入口调用，统一转发至独立整屏 `AskLibraryView`。
struct QuestionView: View {
    var onSelectNote: ((UUID) -> Void)? = nil

    var body: some View {
        AskLibraryView(onSelectNote: onSelectNote)
    }
}
