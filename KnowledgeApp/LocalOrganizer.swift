import Foundation
import NaturalLanguage

struct LocalOrganization {
    var summary: String
    var keyPoints: [String]
    var tags: [String]
    var category: String
    var betterTitle: String
}

/// 摘要与要点展示分级：区分真 AI 提炼、干净的本地原文摘录、以及应隐藏的噪音假摘要。
enum NoteDistillationTier: Equatable {
    case aiSynthesized
    case localExcerpt
    case hidden

    /// 诚实档位标签（阶段 5：明确区分真 AI 提炼与本地摘录）。
    var tierLabel: String {
        switch self {
        case .aiSynthesized: return "真 AI 提炼"
        case .localExcerpt: return "本地摘录"
        case .hidden: return ""
        }
    }
}

struct NoteDistillationDisplay {
    let tier: NoteDistillationTier
    let summary: String
    let keyPoints: [String]

    static let hidden = NoteDistillationDisplay(tier: .hidden, summary: "", keyPoints: [])
}

/// 纯本地文本质量判定与排版辅助：不改动 SwiftData 表结构，同时覆盖 144 条存量笔记与新导入笔记。
enum NoteTextQuality {
    private static let sentenceEndings: Set<Character> = ["。", "！", "？", "；", ".", "!", "?", ";"]
    private static let clausePunctuation: Set<Character> = ["，", "、", "：", ",", ":"]
    private static let menuBoilerplate: [String] = [
        "版权所有", "版权声明", "隐私政策", "联系我们", "返回首页", "网站地图", "友情链接",
        "客户端下载", "公网安备", "icp备", "粤icp", "京icp", "沪icp", "冀icp", "浙icp",
        "all rights reserved", "privacy policy", "terms of service", "cookie",
        "subscribe", "sign in", "关注我们", "关于我们", "加入我们", "用户协议",
        "广告服务", "免责声明", "扫一扫", "下载app", "欢迎访问", "点击这里", "举报电话"
    ]
    private static let shortAuthBoilerplate: [String] = ["登录", "注册", "广告", "举报", "招聘信息"]

    static func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (0x4E00...0x9FFF).contains(scalar.value) || (0x3400...0x4DBF).contains(scalar.value)
        }
    }

    private static func isCJKScalar(_ scalar: UnicodeScalar?) -> Bool {
        guard let value = scalar?.value else { return false }
        return (0x4E00...0x9FFF).contains(value) || (0x3400...0x4DBF).contains(value)
    }

    /// 统计真实句末标点数量，排除小数点（9.5）、版本号（v2.0）和域名（x.com）中的点号。
    private static func realSentencePunctCount(in text: String) -> Int {
        let chars = Array(text)
        var count = 0
        for i in chars.indices {
            let ch = chars[i]
            if "。！？；!?;".contains(ch) {
                count += 1
            } else if ch == "." {
                let prevIsAlphaNum = i > 0 && (chars[i - 1].isLetter || chars[i - 1].isNumber)
                let nextIsAlphaNum = i + 1 < chars.count && (chars[i + 1].isLetter || chars[i + 1].isNumber)
                if !(prevIsAlphaNum && nextIsAlphaNum) {
                    count += 1
                }
            }
        }
        return count
    }

    /// 识别导航栏、游戏/条目列表、面包屑、页脚备案等非正文噪音行。
    static func isMenuOrLinkNoise(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }

        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") { return true }
        if trimmed.contains("{{") || trimmed.contains("}}") { return true }

        let sentencePunctCount = realSentencePunctCount(in: trimmed)
        let clausePunctCount = trimmed.reduce(0) { $0 + (clausePunctuation.contains($1) ? 1 : 0) }

        // 常见页脚/版权声明：无自然句结构或较短时直接滤除，避免误伤讨论隐私政策的正文长句。
        if (trimmed.count < 140 && sentencePunctCount == 0) || trimmed.count < 60 {
            if menuBoilerplate.contains(where: { lower.contains($0) }) { return true }
        }
        if trimmed.count < 40 && sentencePunctCount == 0 {
            if shortAuthBoilerplate.contains(where: { lower.contains($0) }) { return true }
        }

        // 面包屑或竖线分隔菜单（如：关于游民 | 联系我们 | 广告服务 | 隐私政策）
        let pipeCount = trimmed.reduce(0) { count, ch in
            "|｜»›>".contains(ch) ? count + 1 : count
        }
        if pipeCount >= 3 && sentencePunctCount == 0 { return true }

        let chunks = trimmed.split(whereSeparator: { $0.isWhitespace || $0 == "|" || $0 == "｜" || $0 == "›" || $0 == "»" })
        if chunks.count >= 5 {
            let shortCount = chunks.filter { $0.count <= 8 }.count
            let shortRatio = Double(shortCount) / Double(chunks.count)

            if containsCJK(trimmed) {
                // 中文正文正常混排只在中英文间留空格，绝不会连续出现多个纯中文词以空格拼接。
                var cjkTransitions = 0
                var cjkChunkCount = 0
                for idx in chunks.indices {
                    if containsCJK(String(chunks[idx])) { cjkChunkCount += 1 }
                    if idx + 1 < chunks.count {
                        let leftEndsCJK = isCJKScalar(chunks[idx].unicodeScalars.last)
                        let rightStartsCJK = isCJKScalar(chunks[idx + 1].unicodeScalars.first)
                        let leftHasCJK = containsCJK(String(chunks[idx]))
                        let rightHasCJK = containsCJK(String(chunks[idx + 1]))
                        if (leftEndsCJK && rightStartsCJK) || (leftHasCJK && rightHasCJK && chunks[idx].count <= 10 && chunks[idx + 1].count <= 10) {
                            cjkTransitions += 1
                        }
                    }
                }
                if sentencePunctCount == 0 {
                    if cjkTransitions >= 3 && shortRatio >= 0.65 { return true }
                    if cjkChunkCount >= 5 && shortRatio >= 0.75 && clausePunctCount == 0 { return true }
                } else if chunks.count >= 12 && cjkTransitions >= 6 && shortRatio >= 0.75 && sentencePunctCount <= 1 {
                    return true
                }
            } else if sentencePunctCount == 0 && trimmed.count >= 55 && clausePunctCount == 0 {
                // 英文长导航栏（大量短词/首字母大写词且无逗号句号）
                let titleCaseCount = chunks.filter { $0.first?.isUppercase == true }.count
                if chunks.count >= 8 && Double(titleCaseCount) / Double(chunks.count) >= 0.70 {
                    return true
                }
            }
        }

        // 纯数字/日期/分页列表行（无句读标点且数字与符号占比过高）
        if sentencePunctCount == 0 && trimmed.count >= 16 {
            let nonSpace = trimmed.filter { !$0.isWhitespace }
            if !nonSpace.isEmpty {
                let digitOrSym = nonSpace.filter { $0.isNumber || "-/:.|[]()【】·•".contains($0) }.count
                if Double(digitOrSym) / Double(nonSpace.count) > 0.50 { return true }
            }
        }

        return false
    }

    /// 严格面向本地规则抽取（LocalOrganizer）：必须具备自然句标点且非噪音，防止菜单词串混进摘要/要点。
    static func isCleanExtractedSentence(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 20, trimmed.count <= 280 else { return false }
        guard !isMenuOrLinkNoise(trimmed) else { return false }
        let hasProsePunct = trimmed.contains { sentenceEndings.contains($0) || clausePunctuation.contains($0) }
        return hasProsePunct
    }

    /// 面向展示层校验（兼顾 AI 生成的凝练中文要点，可无末尾句号，但拦截导航词串与碎片）。
    static func isReadableDisplayText(_ raw: String, minimumLength: Int = 12) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= minimumLength, trimmed.count <= 480 else { return false }
        guard !isMenuOrLinkNoise(trimmed) else { return false }

        let hasPunct = trimmed.contains { sentenceEndings.contains($0) || clausePunctuation.contains($0) }
        if hasPunct { return true }

        if containsCJK(trimmed) {
            let chunks = trimmed.split(whereSeparator: \.isWhitespace)
            return chunks.count <= 4
        } else {
            let words = trimmed.split(whereSeparator: \.isWhitespace)
            return words.count >= 4 && trimmed.count <= 160
        }
    }

    /// 去除空白并转小写，用于对比两段话是否实质重复或为原文摘抄。
    static func compactForCompare(_ text: String) -> String {
        String(text.lowercased().unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) })
    }

    /// 判断两条文本是否存在包含或高度前缀重叠。
    static func overlaps(_ a: String, _ b: String) -> Bool {
        let ca = compactForCompare(a)
        let cb = compactForCompare(b)
        guard !ca.isEmpty, !cb.isEmpty else { return false }
        if ca == cb || ca.contains(cb) || cb.contains(ca) { return true }
        let prefixLen = min(18, min(ca.count, cb.count))
        if prefixLen >= 14 && ca.prefix(prefixLen) == cb.prefix(prefixLen) { return true }
        return false
    }

    /// 优雅截断过长单条摘录，避免要点变成整段文字墙。
    static func concisePoint(_ text: String, maxLength: Int = 110) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > maxLength else { return trimmed }
        let limitIndex = trimmed.index(trimmed.startIndex, offsetBy: maxLength)
        let slice = trimmed[..<limitIndex]
        if let punctIdx = slice.lastIndex(where: { "。！？；，.!?;,".contains($0) }),
           trimmed.distance(from: trimmed.startIndex, to: punctIdx) >= maxLength / 2 {
            let end = trimmed.index(after: punctIdx)
            let candidate = String(trimmed[..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
            if let last = candidate.last, "，,".contains(last) {
                return String(candidate.dropLast()) + "…"
            }
            return candidate
        }
        return String(slice).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }

    /// 判断某段摘要/要点是否是从正文逐字摘抄出来的（本地规则特征），与真 AI 改写总结区分。
    private static func isVerbatimExcerpt(_ text: String, in body: String, compactBodySample: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !body.isEmpty else { return false }

        // 先取首句直接做零分配子串查表（可覆盖 10 万字长文任意位置）。
        let firstSentence: String
        if let punct = trimmed.firstIndex(where: { sentenceEndings.contains($0) }) {
            firstSentence = String(trimmed[...punct])
        } else {
            firstSentence = trimmed
        }
        let probe = String(firstSentence.prefix(24))
        if probe.count >= 12 && body.range(of: probe, options: .caseInsensitive) != nil {
            return true
        }

        // 兜底处理空白归一化后的匹配（如双句中间插入空格）。
        let compact = compactForCompare(trimmed)
        let anchor = String(compact.prefix(20))
        if anchor.count >= 12 && compactBodySample.contains(anchor) {
            return true
        }
        return false
    }

    /// 评估笔记的提炼内容应走哪一档展示：真 AI 提炼 / 克制正文摘录 / 隐藏。
    static func distillation(for note: Note) -> NoteDistillationDisplay {
        let rawSummary = note.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let validSummary = isReadableDisplayText(rawSummary, minimumLength: 14) ? rawSummary : ""

        var validPoints: [String] = []
        for raw in note.keyPoints {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isReadableDisplayText(trimmed, minimumLength: 12) else { continue }
            if !validSummary.isEmpty && overlaps(validSummary, trimmed) { continue }
            if validPoints.contains(where: { overlaps($0, trimmed) }) { continue }
            validPoints.append(trimmed)
        }

        guard !validSummary.isEmpty || !validPoints.isEmpty else {
            return .hidden
        }

        // 2026-12-02 阶段 1：优先尊重已明确记录的整理来源，避免 API 诚实总结被误判成本地摘录，
        // 也保证 LOCAL 回退笔记绝不伪装成 AI 提炼。
        switch note.organizationProvenance {
        case .onDevice, .api:
            return NoteDistillationDisplay(
                tier: .aiSynthesized,
                summary: validSummary,
                keyPoints: Array(validPoints.prefix(5))
            )
        case .local:
            let isDoc = note.noteSourceKind == .document
            let concisePoints = Array(validPoints.prefix(isDoc ? 5 : 3)).map {
                concisePoint($0, maxLength: isDoc ? 130 : 100)
            }
            return NoteDistillationDisplay(
                tier: .localExcerpt,
                summary: concisePoint(validSummary, maxLength: isDoc ? 240 : 140),
                keyPoints: concisePoints
            )
        case .unknown:
            break
        }

        let bodySample = String(note.body.prefix(16_000))
        let compactBodySample = compactForCompare(bodySample)

        let summaryIsVerbatim = validSummary.isEmpty
            ? true
            : isVerbatimExcerpt(validSummary, in: note.body, compactBodySample: compactBodySample)
        let allPointsVerbatim = validPoints.allSatisfy {
            isVerbatimExcerpt($0, in: note.body, compactBodySample: compactBodySample)
        }

        if (!validSummary.isEmpty && !summaryIsVerbatim) || (!validPoints.isEmpty && !allPointsVerbatim) {
            return NoteDistillationDisplay(
                tier: .aiSynthesized,
                summary: validSummary,
                keyPoints: Array(validPoints.prefix(5))
            )
        }

        // 本地规则摘录：限制最多 3 条、单条精短，视觉降级克制呈现。
        let concisePoints = Array(validPoints.prefix(3)).map { concisePoint($0, maxLength: 100) }
        return NoteDistillationDisplay(
            tier: .localExcerpt,
            summary: concisePoint(validSummary, maxLength: 140),
            keyPoints: concisePoints
        )
    }

    /// 中栏卡片 2 行预览：跳过导航词串和脏摘要，确保列表一眼清爽。
    static func cardPreview(for note: Note) -> String {
        let dist = distillation(for: note)
        if !dist.summary.isEmpty {
            return dist.summary
        }
        guard !note.body.isEmpty else { return "" }
        let sample = String(note.body.prefix(4_000))
        for raw in sample.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.count >= 16, !isMenuOrLinkNoise(line) else { continue }
            if isReadableDisplayText(line, minimumLength: 16) {
                return concisePoint(line, maxLength: 140)
            }
        }
        return ""
    }

    /// 正文阅读排版：对只含单换行的老笔记段落自动补充段落空行（不增加 SwiftUI 视图数，严守第九轮分块性能）。
    static func formattedParagraphs(for blockText: String) -> String {
        let trimmed = blockText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\n\n") else { return trimmed }

        let lines = trimmed.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard lines.count > 1 else { return trimmed }

        var output = ""
        output.reserveCapacity(trimmed.count + lines.count)
        for idx in lines.indices {
            let current = lines[idx]
            output.append(current)
            guard idx + 1 < lines.count else { break }
            let next = lines[idx + 1]
            let isBulletPair = isBulletLine(current) && isBulletLine(next)
            let endsParagraph = current.count >= 36
                || (current.count >= 16 && (current.last.map { sentenceEndings.contains($0) } ?? false))
            output.append((endsParagraph && !isBulletPair) ? "\n\n" : "\n")
        }
        return output
    }

    private static func isBulletLine(_ line: String) -> Bool {
        line.hasPrefix("• ") || line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("· ")
    }
}

enum LocalOrganizer {
    private static let overrideKey = "local.categoryOverrides"

    static func domain(_ sourceURL: String) -> String? {
        guard let host = URL(string: sourceURL)?.host?.lowercased(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    static func rememberCategory(_ category: String, sourceURL: String) {
        guard let host = domain(sourceURL) else { return }
        var values = UserDefaults.standard.dictionary(forKey: overrideKey) as? [String: String] ?? [:]
        values[host] = category
        UserDefaults.standard.set(values, forKey: overrideKey)
    }

    static func categoryOverride(sourceURL: String) -> String? {
        guard let host = domain(sourceURL) else { return nil }
        return (UserDefaults.standard.dictionary(forKey: overrideKey) as? [String: String])?[host]
    }

    static func migrateCategoryOverride(from oldName: String, to newName: String) {
        guard var values = UserDefaults.standard.dictionary(forKey: overrideKey) as? [String: String] else { return }
        var changed = false
        for (host, category) in values where category == oldName {
            values[host] = newName
            changed = true
        }
        if changed {
            UserDefaults.standard.set(values, forKey: overrideKey)
        }
    }

    // 2026-11-16：域名 / 关键词自动分类已停用（整理不再自动分类），映射表已删。

    /// 停用词：虚词不进标签（2026-11-16：his / he / da 也算虚词，由用户点名）。
    /// OrganizationService 的 isNoiseTag 共用这张表。
    /// 2026-11-17：补英文关系代词 / 疑问词 / 助动词 / 介词 / 常见副词——
    /// which / who / when / where / had 这类之前漏了，成了噪音标签还触发了无意义的分类提议。
    static let stop: Set<String> = [
        "的", "了", "是", "在", "我", "你", "有", "和", "与", "吗", "什么", "哪些", "如何", "怎么", "请", "笔记", "中",
        "我们", "他们", "一个", "这个", "可以", "以及", "通过", "进行", "对于", "已经", "没有", "这些", "自己", "因为", "所以", "但是", "如果", "就是", "不是", "使用",
        "the", "a", "an", "is", "are", "of", "to", "in", "what", "how", "and", "my", "notes", "for", "on", "with", "as", "it", "this", "that", "be", "by", "from", "or", "you", "your", "we", "our", "can", "will", "at", "was", "not", "has", "have", "its", "more", "all",
        "he", "his", "him", "she", "her", "they", "them", "their", "theirs", "da", "i", "me", "us",
        "which", "who", "whom", "whose", "when", "where", "why", "had", "been", "being", "would", "could", "should", "may", "might", "must", "do", "does", "did", "am", "were", "there", "here", "then", "than", "so", "such", "nor", "only", "own", "same", "too", "very", "just", "also", "any", "each", "few", "other", "some", "if", "but", "about", "into", "through", "after", "over", "between", "out", "against", "during", "without", "before", "under", "around", "among", "per", "via", "etc",
        "don", "doesn", "didn", "isn", "aren", "wasn", "weren", "hasn", "haven", "hadn", "won", "wouldn", "couldn", "shouldn", "mustn", "ll", "re", "ve"
    ]

    /// 归一化标签：去所有格 / 缩写（beethoven's → beethoven，it's → it，don't → don）。
    /// 中文词不含撇号，不受影响。新建标签与存量清理共用。
    static func normalizedTag(_ tag: String) -> String {
        var value = tag.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = value.split(separator: "'").first { value = String(first) }
        return value
    }

    private static func words(_ text: String) -> [String] {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        var result: [String] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let word = normalizedTag(String(text[range]))
            if word.count >= 2, word.contains(where: { $0.isLetter }), !stop.contains(word),
               !Category.tagStopNames.contains(where: { $0.lowercased() == word }) {
                result.append(word)
            }
            return true
        }
        return result
    }

    private static func cleanLines(_ body: String) -> [String] {
        var seen = Set<String>()
        return body.components(separatedBy: .newlines).map { OrganizationService.cleanTitle($0) }.filter { line in
            guard !line.isEmpty, seen.insert(line.lowercased()).inserted else { return false }
            return !NoteTextQuality.isMenuOrLinkNoise(line)
        }
    }

    private static func sentences(_ text: String) -> [String] {
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        var result: [String] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let sentence = String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            if NoteTextQuality.isCleanExtractedSentence(sentence) {
                result.append(sentence)
            }
            return true
        }
        return result
    }

    /// Tokens that are file extensions or build artefacts, not topics. They show up
    /// a lot in file trees and READMEs but make useless tags (md, sh, json ...).
    static let fileExtensions: Set<String> = ["md", "sh", "js", "ts", "jsx", "tsx", "py", "json", "yaml", "yml", "toml", "xml", "html", "htm", "css", "txt", "log", "lock", "csv", "pdf", "png", "jpg", "jpeg", "gif", "svg", "mp3", "mp4", "zip", "tar", "gz", "bin", "elf", "so", "dll", "exe", "swift", "kt", "java", "cpp", "rs", "rb", "php", "sql", "db", "sqlite", "pem", "crt", "cfg", "ini", "env", "bak", "tmp"]

    private static func tagScore(_ word: String, frequencies: [String: Int], titleWords: Set<String>) -> Int {
        var score = frequencies[word] ?? 0
        if titleWords.contains(word) { score += 2 }
        return score
    }

    private static func sentenceScore(_ sentence: String, titleWords: Set<String>, frequencies: [String: Int]) -> Int {
        let terms = Set(words(sentence))
        let overlap = terms.intersection(titleWords).count * 10
        var freq = 0
        for term in terms { freq += min(frequencies[term] ?? 0, 8) }
        // 温和偏好精炼可读的中等长度句（30–140 字），避免大段文字挤占要点位置。
        let lengthBonus = (30...140).contains(sentence.count) ? 6 : 0
        return overlap + freq + lengthBonus
    }

    /// 阶段 5（先抽后写）：从原文中抽取高信息密度、去噪、去重的原句作为唯一证据池，
    /// 供 API 抽象提炼严格基于这些原文句子改写，绝不脱离原文凭空发挥。
    static func extractEvidenceSentences(
        title: String,
        body: String,
        sourceURL: String,
        maxSentences: Int = 12
    ) -> [String] {
        let lines = cleanLines(body)
        guard !lines.isEmpty else { return [] }

        let usableTitle = OrganizationService.isPoorTitle(title, sourceURL: sourceURL) ? "" : title
        let titleWords = Set(words(usableTitle))
        let text = lines.joined(separator: "\n")
        let tokens = words(usableTitle + "\n" + text)
        let frequencies = Dictionary(tokens.map { ($0, 1) }, uniquingKeysWith: +)

        var candidates = OrganizationService.normalize(lines.flatMap { sentences($0) })
        if candidates.isEmpty {
            candidates = OrganizationService.normalize(lines.filter { $0.count >= 16 })
        }
        guard !candidates.isEmpty else { return [] }

        // 优先保留首段首句以锚定主题，其余按标题重合 + 词频 + 句长打分选取，最终恢复原文顺序。
        var selectedIndices: [Int] = []
        var selectedTexts: [String] = []
        if let firstLead = candidates.indices.first(where: { candidates[$0].count >= 24 }) {
            selectedIndices.append(firstLead)
            selectedTexts.append(candidates[firstLead])
        }

        let scored: [(index: Int, score: Int)] = candidates.enumerated()
            .filter { !selectedIndices.contains($0.offset) }
            .map { ($0.offset, sentenceScore($0.element, titleWords: titleWords, frequencies: frequencies)) }
            .sorted { a, b in
                if a.score != b.score { return a.score > b.score }
                return a.index < b.index
            }

        for entry in scored {
            if selectedIndices.count >= maxSentences { break }
            let sentence = candidates[entry.index]
            if selectedTexts.contains(where: { NoteTextQuality.overlaps($0, sentence) }) { continue }
            selectedIndices.append(entry.index)
            selectedTexts.append(sentence)
        }

        return selectedIndices.sorted().map { NoteTextQuality.concisePoint(candidates[$0], maxLength: 220) }
    }

    /// 单独提供本地规则摘要/要点重提接口（供未来存量整理复用，不动分类/标签/正文）。
    static func extractLocalSummaryAndPoints(title: String, body: String, sourceURL: String) -> (summary: String, keyPoints: [String]) {
        let lines = cleanLines(body)
        let text = lines.joined(separator: "\n")
        guard text.count >= 200 else { return ("", []) }

        let usableTitle = OrganizationService.isPoorTitle(title, sourceURL: sourceURL) ? "" : title
        let titleWords = Set(words(usableTitle))
        let tokens = words(usableTitle + "\n" + text)
        let frequencies = Dictionary(tokens.map { ($0, 1) }, uniquingKeysWith: +)

        var summary = ""
        if let paragraph = lines.first(where: { $0.count >= 45 && !sentences($0).isEmpty }) {
            let paraSentences = sentences(paragraph)
            if let first = paraSentences.first {
                if paraSentences.count >= 2, (first.count + paraSentences[1].count) <= 150 {
                    summary = first + " " + paraSentences[1]
                } else {
                    summary = NoteTextQuality.concisePoint(first, maxLength: 140)
                }
            }
        }

        let candidates = OrganizationService.normalize(lines.flatMap { sentences($0) })
        var scored: [(index: Int, score: Int)] = []
        for (index, sentence) in candidates.enumerated() {
            if !summary.isEmpty && NoteTextQuality.overlaps(summary, sentence) { continue }
            scored.append((index, sentenceScore(sentence, titleWords: titleWords, frequencies: frequencies)))
        }
        scored.sort { a, b in
            if a.score != b.score { return a.score > b.score }
            return a.index < b.index
        }

        var chosenIndices: [Int] = []
        var chosenTexts: [String] = []
        for entry in scored {
            let candidate = candidates[entry.index]
            if chosenTexts.contains(where: { NoteTextQuality.overlaps($0, candidate) }) { continue }
            chosenIndices.append(entry.index)
            chosenTexts.append(candidate)
            if chosenIndices.count >= 3 { break }
        }
        let points = chosenIndices.sorted().map { NoteTextQuality.concisePoint(candidates[$0], maxLength: 105) }
        return (summary, points)
    }

    static func organize(title: String, body: String, sourceURL: String) -> LocalOrganization {
        let lines = cleanLines(body)
        let text = lines.joined(separator: "\n")
        let usableTitle = OrganizationService.isPoorTitle(title, sourceURL: sourceURL) ? "" : title
        let titleWords = Set(words(usableTitle))
        let tokens = words(usableTitle + "\n" + text)
        let frequencies = Dictionary(tokens.map { ($0, 1) }, uniquingKeysWith: +)
        let tags = frequencies.keys.filter { !Self.fileExtensions.contains($0.lowercased()) }.sorted { (a: String, b: String) -> Bool in
            let left = tagScore(a, frequencies: frequencies, titleWords: titleWords)
            let right = tagScore(b, frequencies: frequencies, titleWords: titleWords)
            if left != right { return left > right }
            return a < b
        }
        let extracted = extractLocalSummaryAndPoints(title: title, body: body, sourceURL: sourceURL)
        // 2026-11-16：整理不再自动分类——新笔记一律进「未分类」，
        // 只有用户手动挪过的域名记忆（categoryOverride）才生效。
        let category = categoryOverride(sourceURL: sourceURL) ?? "未分类"
        let poorTitle = OrganizationService.isPoorTitle(title, sourceURL: sourceURL)
        var better = ""
        if poorTitle, let first = lines.first, (4...100).contains(first.count), !first.hasPrefix("http"),
           !first.contains("。"), !first.contains("！"), !first.contains("？") {
            better = first
        }
        return LocalOrganization(summary: extracted.summary, keyPoints: extracted.keyPoints, tags: Array(tags.prefix(5)),
                                 category: category, betterTitle: better)
    }
}
