import Foundation
import NaturalLanguage
import SwiftUI
import SwiftData

// MARK: - 阶段 3：链接发现、反向链接上下文与全库未链接提及（只提议、用户确认才落盘、绝不改正文）

struct LinkSuggestion: Identifiable {
    let id: UUID
    let target: Note
    let score: Int
    let reason: String
    let contextSnippet: String
    let isAIReranked: Bool
}

struct ConfirmedLinkItem: Identifiable {
    let id: UUID
    let link: NoteLink
    let target: Note
    let contextSnippet: String
}

struct BacklinkItem: Identifiable {
    let id: UUID
    let link: NoteLink
    let source: Note
    let contextSnippet: String
}

struct UnlinkedMention: Identifiable {
    let id: String
    let source: Note
    let target: Note
    let matchedTerm: String
    let contextSentence: String
}

struct SuggestedLinkPair: Identifiable, Equatable {
    let id: String
    let firstID: UUID
    let secondID: UUID
    let score: Int
}

enum LinkDiscoveryService {
    private static let sentenceDelimiters: Set<Character> = ["。", "！", "？", "；", "\n", ".", "!", "?", ";"]

    /// 无向规范键：用于判断两篇笔记之间是否已存在确认链接。
    static func unorderedPairKey(_ a: UUID, _ b: UUID) -> String {
        let sa = a.uuidString
        let sb = b.uuidString
        return sa < sb ? "\(sa)|\(sb)" : "\(sb)|\(sa)"
    }

    static func activeLinks(from links: [NoteLink]) -> [NoteLink] {
        links.filter { link in
            guard let first = link.first, let second = link.second else { return false }
            return !first.isTrashed && !second.isTrashed && first.id != second.id
        }
    }

    /// 本笔记主动确认的出链（first == note）。
    static func confirmedOutgoingLinks(for note: Note, in links: [NoteLink]) -> [ConfirmedLinkItem] {
        var seen = Set<UUID>()
        let sorted = activeLinks(from: links)
            .filter { $0.first?.id == note.id }
            .sorted { $0.createdAt > $1.createdAt }
        var items: [ConfirmedLinkItem] = []
        for link in sorted {
            guard let target = link.second, seen.insert(target.id).inserted else { continue }
            items.append(ConfirmedLinkItem(
                id: target.id,
                link: link,
                target: target,
                contextSnippet: resolvedContext(for: link, source: note, target: target)
            ))
        }
        return items
    }

    /// 反向链接（哪些笔记链向我：second == note），每条附带一句上下文摘要。
    static func backlinks(for target: Note, in links: [NoteLink]) -> [BacklinkItem] {
        var seen = Set<UUID>()
        let sorted = activeLinks(from: links)
            .filter { $0.second?.id == target.id }
            .sorted { $0.createdAt > $1.createdAt }
        var items: [BacklinkItem] = []
        for link in sorted {
            guard let source = link.first, seen.insert(source.id).inserted else { continue }
            let snippet = resolvedContext(for: link, source: source, target: target)
            items.append(BacklinkItem(
                id: source.id,
                link: link,
                source: source,
                contextSnippet: snippet
            ))
        }
        return items
    }

    /// 计算相关链接提议（LOCAL 规则：标签重叠 + 标题/正文关键词重叠；排除已确认链接）。
    static func suggestedLinks(
        for note: Note,
        in allNotes: [Note],
        existingLinks: [NoteLink],
        limit: Int = 6
    ) -> [LinkSuggestion] {
        let linkedIDs = connectedNoteIDs(for: note.id, in: existingLinks)
        let myProfile = noteKeywordProfile(for: note)

        var candidates: [LinkSuggestion] = []
        for other in allNotes {
            guard other.id != note.id, !other.isTrashed, !linkedIDs.contains(other.id) else { continue }
            let otherProfile = noteKeywordProfile(for: other)
            guard let match = evaluateOverlap(source: note, sourceProfile: myProfile, target: other, targetProfile: otherProfile) else {
                continue
            }
            candidates.append(LinkSuggestion(
                id: other.id,
                target: other,
                score: match.score,
                reason: match.reason,
                contextSnippet: match.contextSnippet,
                isAIReranked: false
            ))
        }

        return Array(
            candidates
                .sorted { a, b in
                    if a.score != b.score { return a.score > b.score }
                    if a.target.createdAt != b.target.createdAt { return a.target.createdAt > b.target.createdAt }
                    return a.target.id.uuidString < b.target.id.uuidString
                }
                .prefix(limit)
        )
    }

    /// 供星图使用的可见笔记间未确认提议边（仅在已选可见节点内计算，保持 60fps 轻量）。
    static func suggestedPairs(
        among visibleNotes: [Note],
        existingLinks: [NoteLink],
        maxPerNote: Int = 2
    ) -> [SuggestedLinkPair] {
        guard visibleNotes.count >= 2 else { return [] }
        let confirmedPairs = Set(activeLinks(from: existingLinks).compactMap { link -> String? in
            guard let a = link.first?.id, let b = link.second?.id else { return nil }
            return unorderedPairKey(a, b)
        })
        let profiles = Dictionary(uniqueKeysWithValues: visibleNotes.map { ($0.id, noteKeywordProfile(for: $0)) })

        var allPairs: [SuggestedLinkPair] = []
        for i in 0..<visibleNotes.count {
            let a = visibleNotes[i]
            guard let pa = profiles[a.id] else { continue }
            for j in (i + 1)..<visibleNotes.count {
                let b = visibleNotes[j]
                let key = unorderedPairKey(a.id, b.id)
                guard !confirmedPairs.contains(key), let pb = profiles[b.id] else { continue }
                if let match = evaluateOverlap(source: a, sourceProfile: pa, target: b, targetProfile: pb) {
                    allPairs.append(SuggestedLinkPair(id: key, firstID: a.id, secondID: b.id, score: match.score))
                }
            }
        }

        allPairs.sort { a, b in
            if a.score != b.score { return a.score > b.score }
            return a.id < b.id
        }

        var degree: [UUID: Int] = [:]
        var chosen: [SuggestedLinkPair] = []
        for pair in allPairs {
            if (degree[pair.firstID] ?? 0) >= maxPerNote || (degree[pair.secondID] ?? 0) >= maxPerNote {
                continue
            }
            chosen.append(pair)
            degree[pair.firstID, default: 0] += 1
            degree[pair.secondID, default: 0] += 1
        }
        return chosen
    }

    /// 可选 API 提质重排（仅在用户主动触发且已配置 API 时执行；返回仍是提议，失败静默回退原 LOCAL 列表）。
    static func enhanceSuggestionsWithAPI(
        for note: Note,
        candidates: [LinkSuggestion]
    ) async -> [LinkSuggestion] {
        guard !candidates.isEmpty, let api = APIClient.configured else { return candidates }

        struct APIPick: Decodable {
            let index: Int
            let reason: String
        }
        struct APIPickEnvelope: Decodable {
            let picks: [APIPick]
        }

        let instructions = """
        你是一个本地知识库链接助手。根据当前笔记与候选笔记的标题、标签和简介，挑出最值得建立双向链接的候选，按关联强弱排序。
        只使用提供的笔记数据，不编造不存在的内容。
        index 为 1 开始的候选编号；reason 为一句不超过 28 字的中文关联理由。
        """

        let candidateLines = candidates.enumerated().map { idx, item in
            let tags = item.target.tags.prefix(5).joined(separator: ", ")
            let summary = String((item.target.summary.isEmpty ? item.target.body : item.target.summary).prefix(120))
            return "[\(idx + 1)] 标题：\(item.target.title) | 标签：\(tags) | 片段：\(summary)"
        }.joined(separator: "\n")

        let sourceSummary = String((note.summary.isEmpty ? note.body : note.summary).prefix(240))
        let prompt = """
        当前笔记：\(note.title)
        标签：\(note.tags.prefix(6).joined(separator: ", "))
        片段：\(sourceSummary)

        候选笔记：
        \(candidateLines)
        """

        do {
            let response = try await api.generate(
                instructions: instructions,
                prompt: prompt,
                shape: #"{"picks":[{"index":1,"reason":""}]}"#,
                purpose: "链接提议",
                as: APIPickEnvelope.self
            )
            var used = Set<Int>()
            var reranked: [LinkSuggestion] = []
            for pick in response.picks {
                let zeroBased = pick.index - 1
                guard candidates.indices.contains(zeroBased), used.insert(zeroBased).inserted else { continue }
                let orig = candidates[zeroBased]
                let cleanReason = pick.reason.trimmingCharacters(in: .whitespacesAndNewlines)
                reranked.append(LinkSuggestion(
                    id: orig.id,
                    target: orig.target,
                    score: orig.score,
                    reason: cleanReason.isEmpty ? orig.reason : cleanReason,
                    contextSnippet: orig.contextSnippet,
                    isAIReranked: true
                ))
            }
            for (idx, orig) in candidates.enumerated() where !used.contains(idx) {
                reranked.append(orig)
            }
            return reranked.isEmpty ? candidates : reranked
        } catch {
            return candidates
        }
    }

    /// 全库扫描未链接提及：找出某篇笔记正文中提及了另一篇在库笔记标题、但尚未建立 NoteLink 关系的全部位置。
    /// 只读扫描，绝不修改任何笔记正文。
    static func findUnlinkedMentions(
        notes: [Note],
        links: [NoteLink],
        focusNoteID: UUID? = nil
    ) -> [UnlinkedMention] {
        let active = notes
            .filter { !$0.isTrashed }
            .sorted {
                if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
                return $0.id.uuidString < $1.id.uuidString
            }

        let linkedPairs = Set(activeLinks(from: links).compactMap { link -> String? in
            guard let a = link.first?.id, let b = link.second?.id else { return nil }
            return unorderedPairKey(a, b)
        })

        let targets: [(note: Note, terms: [String])] = active.compactMap { note in
            let terms = matchableTitleTerms(for: note)
            guard !terms.isEmpty else { return nil }
            return (note, terms)
        }

        var mentions: [UnlinkedMention] = []
        var seenPairs = Set<String>()

        for source in active {
            let trimmedBody = source.body.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedBody.isEmpty else { continue }
            let scanBody = source.body.count > 40_000 ? String(source.body.prefix(40_000)) : source.body

            for (target, terms) in targets {
                guard target.id != source.id else { continue }
                if let focusNoteID, source.id != focusNoteID && target.id != focusNoteID {
                    continue
                }
                let pairKey = unorderedPairKey(source.id, target.id)
                guard !linkedPairs.contains(pairKey) else { continue }
                let directedID = "\(source.id.uuidString)->\(target.id.uuidString)"
                guard !seenPairs.contains(directedID) else { continue }

                var matched: (term: String, range: Range<String.Index>)?
                for term in terms {
                    if let range = matchTitleRange(of: term, in: scanBody) {
                        matched = (term, range)
                        break
                    }
                }
                guard let hit = matched else { continue }
                seenPairs.insert(directedID)
                let sentence = extractSurroundingSentence(around: hit.range, in: scanBody)
                mentions.append(UnlinkedMention(
                    id: directedID,
                    source: source,
                    target: target,
                    matchedTerm: hit.term,
                    contextSentence: sentence
                ))
            }
        }

        return mentions
    }

    /// 确认建立一等链接关系（独立存入 SwiftData `NoteLink`，绝不修改任何笔记正文、标题、分类或标签）。
    @MainActor
    @discardableResult
    static func confirmLink(
        from source: Note,
        to target: Note,
        contextSnippet: String,
        in context: ModelContext,
        existingLinks: [NoteLink]
    ) -> NoteLink? {
        guard source.id != target.id else { return nil }
        if let existing = activeLinks(from: existingLinks).first(where: {
            $0.first?.id == source.id && $0.second?.id == target.id
        }) {
            return existing
        }
        let cleanedSnippet = contextSnippet
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let link = NoteLink(first: source, second: target, contextSnippet: cleanedSnippet)
        context.insert(link)
        try? context.save()
        return link
    }

    /// 删除一条已确认链接关系（不改动关联笔记本身）。
    @MainActor
    static func removeLink(_ link: NoteLink, in context: ModelContext) {
        context.delete(link)
        try? context.save()
    }

    // MARK: - 内部匹配与上下文提取

    private struct KeywordProfile {
        let tags: Set<String>
        let displayTagMap: [String: String]
        let titleKeywords: Set<String>
        let bodyKeywords: Set<String>
    }

    private struct OverlapMatch {
        let score: Int
        let reason: String
        let contextSnippet: String
    }

    private static func connectedNoteIDs(for noteID: UUID, in links: [NoteLink]) -> Set<UUID> {
        var ids = Set<UUID>()
        for link in activeLinks(from: links) {
            if link.first?.id == noteID, let other = link.second?.id {
                ids.insert(other)
            } else if link.second?.id == noteID, let other = link.first?.id {
                ids.insert(other)
            }
        }
        return ids
    }

    private static func noteKeywordProfile(for note: Note) -> KeywordProfile {
        var tags = Set<String>()
        var displayMap: [String: String] = [:]
        for raw in note.tags {
            let norm = LocalOrganizer.normalizedTag(raw)
            guard !norm.isEmpty, !OrganizationService.isNoiseTag(norm) else { continue }
            tags.insert(norm)
            if displayMap[norm] == nil { displayMap[norm] = raw }
        }
        let titleWords = Set(extractKeywords(note.title))
        let bodySample = String(note.body.prefix(2500))
        let bodyWords = Set(extractKeywords(bodySample).prefix(40))
        return KeywordProfile(
            tags: tags,
            displayTagMap: displayMap,
            titleKeywords: titleWords,
            bodyKeywords: bodyWords
        )
    }

    private static func extractKeywords(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        var counts: [String: Int] = [:]
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let raw = String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            let norm = LocalOrganizer.normalizedTag(raw)
            if norm.count >= 2 && !OrganizationService.isNoiseTag(norm) {
                counts[norm, default: 0] += 1
            }
            return true
        }
        return counts.keys.sorted { a, b in
            let ca = counts[a] ?? 0, cb = counts[b] ?? 0
            if ca != cb { return ca > cb }
            return a < b
        }
    }

    private static func evaluateOverlap(
        source: Note,
        sourceProfile: KeywordProfile,
        target: Note,
        targetProfile: KeywordProfile
    ) -> OverlapMatch? {
        let sharedTagKeys = sourceProfile.tags.intersection(targetProfile.tags).sorted()
        let targetAllWords = targetProfile.titleKeywords.union(targetProfile.bodyKeywords).union(targetProfile.tags)
        let sourceAllWords = sourceProfile.titleKeywords.union(sourceProfile.bodyKeywords).union(sourceProfile.tags)

        let sharedTitleWords = sourceProfile.titleKeywords.intersection(targetAllWords)
            .union(targetProfile.titleKeywords.intersection(sourceAllWords))
            .subtracting(sharedTagKeys)
            .sorted()
        let sharedBodyWords = sourceProfile.bodyKeywords.intersection(targetProfile.bodyKeywords)
            .subtracting(sharedTagKeys)
            .subtracting(sharedTitleWords)
            .sorted()

        let hasStrongSignal = !sharedTagKeys.isEmpty || !sharedTitleWords.isEmpty || sharedBodyWords.count >= 3
        guard hasStrongSignal else { return nil }

        let score = sharedTagKeys.count * 4
            + min(sharedTitleWords.count, 4) * 3
            + min(sharedBodyWords.count, 5) * 1
        guard score >= 3 else { return nil }

        var reasonParts: [String] = []
        if !sharedTagKeys.isEmpty {
            let tagLabels = sharedTagKeys.prefix(3).map { "#\(sourceProfile.displayTagMap[$0] ?? $0)" }
            reasonParts.append("共同标签 \(tagLabels.joined(separator: " "))")
        }
        let kwDisplay = Array((sharedTitleWords + sharedBodyWords).prefix(3))
        if !kwDisplay.isEmpty {
            reasonParts.append("关键词重叠：\(kwDisplay.joined(separator: "、"))")
        }
        let reason = reasonParts.joined(separator: " · ")

        let probeTerms = Array((sharedTitleWords + sharedTagKeys + sharedBodyWords).prefix(6))
        let snippet = bestContextSentence(in: source, targetTitle: target.title, probeTerms: probeTerms, fallbackReason: reason)
        return OverlapMatch(score: score, reason: reason, contextSnippet: snippet)
    }

    private static func resolvedContext(for link: NoteLink, source: Note, target: Note) -> String {
        let stored = link.contextSnippet.trimmingCharacters(in: .whitespacesAndNewlines)
        if !stored.isEmpty { return stored }

        for term in matchableTitleTerms(for: target) {
            if let range = matchTitleRange(of: term, in: source.body) {
                return extractSurroundingSentence(around: range, in: source.body)
            }
        }
        let sharedTags = Array(Set(source.tags.map { LocalOrganizer.normalizedTag($0) })
            .intersection(Set(target.tags.map { LocalOrganizer.normalizedTag($0) }))
            .filter { !$0.isEmpty })
        return bestContextSentence(
            in: source,
            targetTitle: target.title,
            probeTerms: sharedTags,
            fallbackReason: "关联自《\(source.title)》"
        )
    }

    private static func bestContextSentence(
        in source: Note,
        targetTitle: String,
        probeTerms: [String],
        fallbackReason: String
    ) -> String {
        if !source.body.isEmpty {
            if let range = matchTitleRange(of: targetTitle, in: source.body) {
                return extractSurroundingSentence(around: range, in: source.body)
            }
            for term in probeTerms where term.count >= 2 {
                if let range = matchTitleRange(of: term, in: source.body) {
                    return extractSurroundingSentence(around: range, in: source.body)
                }
            }
            if let firstSentence = firstReadableSentence(in: source.body) {
                return firstSentence
            }
        }
        let summary = source.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !summary.isEmpty {
            return NoteTextQuality.concisePoint(summary, maxLength: 120)
        }
        return fallbackReason
    }

    private static func firstReadableSentence(in body: String) -> String? {
        for rawLine in body.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.count >= 10, !NoteTextQuality.isMenuOrLinkNoise(line) else { continue }
            if let end = line.firstIndex(where: { sentenceDelimiters.contains($0) }),
               line.distance(from: line.startIndex, to: end) >= 8 {
                let sentence = String(line[...end]).trimmingCharacters(in: .whitespacesAndNewlines)
                return NoteTextQuality.concisePoint(sentence, maxLength: 120)
            }
            return NoteTextQuality.concisePoint(line, maxLength: 120)
        }
        return nil
    }

    /// 提取可作为“未链接提及”目标的标题词条（排除过短或泛化标题以防误报）。
    static func matchableTitleTerms(for note: Note) -> [String] {
        let full = OrganizationService.cleanTitle(note.title)
        guard !full.isEmpty, !OrganizationService.isPoorTitle(full, sourceURL: note.sourceURL) else {
            return []
        }

        var candidates: [String] = []
        if isQualifyingMentionTerm(full) {
            candidates.append(full)
        }

        // 若标题带网站后缀（如 "Swift Concurrency - Apple Documentation" / "标题 | 站点"），同时提取前半核心标题
        for sep in [" - ", " — ", " – ", " | ", "｜"] {
            if let range = full.range(of: sep) {
                let prefix = String(full[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                if prefix != full,
                   isQualifyingMentionTerm(prefix),
                   !OrganizationService.isPoorTitle(prefix, sourceURL: note.sourceURL) {
                    candidates.append(prefix)
                }
                break
            }
        }
        return candidates
    }

    private static func isQualifyingMentionTerm(_ term: String) -> Bool {
        let lower = term.lowercased()
        if ["未命名", "未命名笔记", "测试", "笔记", "首页", "主页", "home", "index", "untitled", "note"].contains(lower) {
            return false
        }
        if NoteTextQuality.containsCJK(term) {
            return term.count >= 3
        }
        return term.count >= 4
    }

    /// 大小写不敏感匹配；纯 ASCII 词条强制词边界，避免 "Swift" 误中 "SwiftyJSON"。
    static func matchTitleRange(of term: String, in text: String) -> Range<String.Index>? {
        guard !term.isEmpty, !text.isEmpty else { return nil }
        let asciiOnly = term.allSatisfy(\.isASCII)
        var searchStart = text.startIndex
        while searchStart < text.endIndex,
              let range = text.range(of: term, options: [.caseInsensitive], range: searchStart..<text.endIndex) {
            if !asciiOnly {
                return range
            }
            let leftOK: Bool = {
                guard range.lowerBound > text.startIndex else { return true }
                let prev = text[text.index(before: range.lowerBound)]
                return !(prev.isASCII && (prev.isLetter || prev.isNumber))
            }()
            let rightOK: Bool = {
                guard range.upperBound < text.endIndex else { return true }
                let next = text[range.upperBound]
                return !(next.isASCII && (next.isLetter || next.isNumber))
            }()
            if leftOK && rightOK {
                return range
            }
            searchStart = range.upperBound
        }
        return nil
    }

    /// 围绕命中区间抽取包含该提及的一句完整上下文（限制约 140 字）。
    static func extractSurroundingSentence(around range: Range<String.Index>, in text: String) -> String {
        var start = range.lowerBound
        var scannedBack = 0
        while start > text.startIndex && scannedBack < 90 {
            let prev = text.index(before: start)
            if sentenceDelimiters.contains(text[prev]) {
                break
            }
            start = prev
            scannedBack += 1
        }

        var end = range.upperBound
        var scannedForward = 0
        while end < text.endIndex && scannedForward < 100 {
            let ch = text[end]
            end = text.index(after: end)
            scannedForward += 1
            if sentenceDelimiters.contains(ch) {
                break
            }
        }

        var snippet = String(text[start..<end])
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if start > text.startIndex && !sentenceDelimiters.contains(text[text.index(before: start)]) {
            snippet = "…" + snippet
        }
        if end < text.endIndex && !snippet.isEmpty && !sentenceDelimiters.contains(snippet.last!) {
            snippet += "…"
        }
        return NoteTextQuality.concisePoint(snippet, maxLength: 145)
    }
}

// MARK: - 全库未链接提及扫描清单（一键补关系，绝不改正文；批量动作需用户确认）

struct UnlinkedMentionsSheet: View {
    let focusNoteID: UUID?
    var onJumpToNote: ((UUID) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.colorScheme) private var colorScheme
    @Environment(ThemeStore.self) private var theme
    @Query private var notes: [Note]
    @Query private var links: [NoteLink]

    @State private var scopeAll = true
    @State private var scanEpoch = 0
    @State private var linkedInSession = 0
    @State private var confirmLinkAll = false

    private var activeCount: Int {
        notes.filter { !$0.isTrashed }.count
    }

    private var mentions: [UnlinkedMention] {
        _ = scanEpoch
        return LinkDiscoveryService.findUnlinkedMentions(
            notes: notes,
            links: links,
            focusNoteID: scopeAll ? nil : focusNoteID
        )
    }

    var body: some View {
        let accent = theme.accentColor(for: colorScheme)
        let items = mentions
        NavigationStack {
            VStack(spacing: 0) {
                headerStrip(items: items, accent: accent)
                Divider().overlay(Notion.Palette.hairline)

                if items.isEmpty {
                    ContentUnavailableView(
                        "未发现未链接提及",
                        systemImage: "link.circle",
                        description: Text("已扫描全部 \(activeCount) 条在库笔记，正文中提到其他笔记标题的地方均已建立链接（或暂未命中）。")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(items) { item in
                                mentionCard(item, accent: accent)
                            }
                        }
                        .padding(16)
                    }
                }
            }
            .background { AmbientBackgroundView() }
            .navigationTitle("未链接提及")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("重新扫描") { scanEpoch += 1 }
                }
                if items.count > 1 {
                    ToolbarItem(placement: .primaryAction) {
                        Button("全部补齐（\(items.count)）") {
                            confirmLinkAll = true
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .alert("确认批量补齐链接？", isPresented: $confirmLinkAll) {
                Button("确认补齐 \(items.count) 条关系") {
                    for item in items {
                        LinkDiscoveryService.confirmLink(
                            from: item.source,
                            to: item.target,
                            contextSnippet: item.contextSentence,
                            in: context,
                            existingLinks: links
                        )
                        linkedInSession += 1
                    }
                }
                Button("取消", role: .cancel) { }
            } message: {
                Text("仅为清单中的 \(items.count) 处提及建立一等链接关系，绝不修改任何笔记正文或标题。")
            }
        }
        #if os(macOS)
        .frame(minWidth: 560, minHeight: 460)
        #endif
    }

    private func headerStrip(items: [UnlinkedMention], accent: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "text.magnifyingglass")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(accent)
            Text("扫描 \(activeCount) 条在库笔记 · 发现 \(items.count) 处未链接提及")
                .v2MonospacedMeta()
                .foregroundStyle(Notion.Palette.secondary)
            if linkedInSession > 0 {
                Text("· 本次已补 \(linkedInSession)")
                    .v2MonospacedMeta()
                    .foregroundStyle(AppTheme.Semantic.localGreen)
            }
            Spacer(minLength: 6)
            if focusNoteID != nil {
                Picker("范围", selection: $scopeAll) {
                    Text("全库").tag(true)
                    Text("仅当前笔记").tag(false)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 150)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func mentionCard(_ item: UnlinkedMention, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 6) {
                noteTitleButton(item.source, accent: accent)
                Image(systemName: "arrow.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Notion.Palette.tertiary)
                noteTitleButton(item.target, accent: accent)
                Spacer(minLength: 6)
                Button {
                    LinkDiscoveryService.confirmLink(
                        from: item.source,
                        to: item.target,
                        contextSnippet: item.contextSentence,
                        in: context,
                        existingLinks: links
                    )
                    linkedInSession += 1
                } label: {
                    Label("一键补链接", systemImage: "link.badge.plus")
                        .font(Notion.Font.caption.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(accent.opacity(0.65))
                    .frame(width: 2.5)
                Text(LibraryTools.highlighted(item.contextSentence, query: item.matchedTerm))
                    .font(Notion.Font.secondary)
                    .foregroundStyle(Notion.Palette.secondary)
                    .lineSpacing(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .fixedSize(horizontal: false, vertical: true)

            Text("仅建立链接关系，不修改正文原文")
                .v2MonospacedMeta()
                .foregroundStyle(Notion.Palette.tertiary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .v2GlassCard(cornerRadius: 14)
    }

    @ViewBuilder
    private func noteTitleButton(_ note: Note, accent: Color) -> some View {
        if let onJumpToNote {
            Button {
                onJumpToNote(note.id)
                dismiss()
            } label: {
                Text(note.title.isEmpty ? "未命名笔记" : note.title)
                    .font(Notion.Font.secondary.weight(.semibold))
                    .foregroundStyle(Notion.Palette.ink)
                    .lineLimit(1)
            }
            .buttonStyle(.plain)
        } else {
            Text(note.title.isEmpty ? "未命名笔记" : note.title)
                .font(Notion.Font.secondary.weight(.semibold))
                .foregroundStyle(Notion.Palette.ink)
                .lineLimit(1)
        }
    }
}
