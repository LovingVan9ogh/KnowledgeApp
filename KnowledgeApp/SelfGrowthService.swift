import Foundation
import SwiftData

// MARK: - 阶段 4：自生长服务（全部严格遵循「AI 只提议、用户确认才落盘」）

/// 收件箱（未分类笔记）单条整理提议：只提议、不自动写库，用户勾选并确认后才应用。
struct InboxTriageProposal: Identifiable {
    let id: UUID
    let note: Note
    let suggestedTags: [String]
    let suggestedSummary: String
    let suggestedCategory: String?
    let suggestedLinks: [LinkSuggestion]
    let provenance: OrganizationProvenance
    let fallbackNotice: String?

    var applyTags: Bool
    var applySummary: Bool
    var applyCategory: Bool
    var applyLinks: Bool
    var isApplied: Bool = false
    var isDismissed: Bool = false

    var hasAnyActionableSuggestion: Bool {
        !suggestedTags.isEmpty || !suggestedSummary.isEmpty || suggestedCategory != nil || !suggestedLinks.isEmpty
    }

    var hasSelectedChange: Bool {
        (applyTags && !suggestedTags.isEmpty)
            || (applySummary && !suggestedSummary.isEmpty)
            || (applyCategory && suggestedCategory != nil)
            || (applyLinks && !suggestedLinks.isEmpty)
    }
}

/// 每日简报草稿（先展示预览，用户点确认后作为新笔记存入「未分类」，绝不覆盖已有笔记）。
struct DailyBriefingDraft: Identifiable {
    let id = UUID()
    let title: String
    let body: String
    let summary: String
    let generatedAt: Date
    let provenance: OrganizationProvenance
    let yesterdayCount: Int
    let inboxCount: Int
    let referencedNotes: [Note]
    let fallbackNotice: String?
}

/// 失效链接条目：区分悬空关系（SwiftData 失效 NoteLink）与来源 URL 异常/不可达。
struct BrokenLinkIssue: Identifiable {
    enum Kind: Equatable {
        case danglingRelation(reason: String)
        case malformedSourceURL(rawURL: String)
        case unreachableSourceURL(url: String, statusDetail: String)
    }

    let id: String
    let kind: Kind
    let link: NoteLink?
    let note: Note?
    let title: String
    let detail: String
}

/// 重复标题分组（只列清单，不自动删改）。
struct DuplicateTitleGroup: Identifiable {
    let id: String
    let normalizedTitle: String
    let displayTitle: String
    let notes: [Note]
}

/// 知识库体检报告（只读扫描，不自动修改任何笔记或链接）。
struct LibraryHealthReport {
    let scannedAt: Date
    let activeNoteCount: Int
    let activeLinkCount: Int
    let orphanNotes: [Note]
    let brokenLinks: [BrokenLinkIssue]
    let duplicateTitleGroups: [DuplicateTitleGroup]
    let unlinkedMentions: [UnlinkedMention]

    var totalIssueCount: Int {
        orphanNotes.count + brokenLinks.count + duplicateTitleGroups.count + unlinkedMentions.count
    }
}

@MainActor
enum SelfGrowthService {
    private static let dateTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    // MARK: - 1. 收件箱整理（只提议、逐条确认、绝不改正文/标题）

    /// 所有在库且处于「未分类」的收件箱笔记。
    static func inboxNotes(from notes: [Note]) -> [Note] {
        notes
            .filter { !$0.isTrashed && ($0.category == nil || $0.category?.name == "未分类") }
            .sorted {
                if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
                return $0.id.uuidString < $1.id.uuidString
            }
    }

    /// 扫描未分类笔记并生成整理提议清单（纯只读，绝不修改任何笔记）。
    static func proposeInboxTriage(
        notes: [Note],
        existingLinks: [NoteLink]
    ) async -> (proposals: [InboxTriageProposal], usedAPI: Bool, fallbackNotice: String?) {
        let targets = inboxNotes(from: notes)
        guard !targets.isEmpty else { return ([], false, nil) }

        let api = APIClient.configured
        var proposals: [InboxTriageProposal] = []
        var anyAPIUsed = false
        var firstFallback: String? = nil

        for note in targets {
            let links = LinkDiscoveryService.suggestedLinks(
                for: note,
                in: notes,
                existingLinks: existingLinks,
                limit: 3
            )

            let local = LocalOrganizer.organize(title: note.title, body: note.body, sourceURL: note.sourceURL)
            var tagsCandidate = local.tags
            var summaryCandidate = local.summary
            var categoryCandidate = local.category
            var provenance: OrganizationProvenance = .local
            var itemFallback: String? = nil

            if let api {
                let snapshotTitle = note.title
                let snapshotBody = String(note.body.prefix(3500))
                let snapshotURL = note.sourceURL
                let apiResult = await requestInboxProposalWithAPI(
                    api: api,
                    title: snapshotTitle,
                    body: snapshotBody,
                    sourceURL: snapshotURL
                )
                switch apiResult {
                case .success(let ai):
                    tagsCandidate = ai.tags.isEmpty ? local.tags : ai.tags
                    summaryCandidate = ai.summary.isEmpty ? local.summary : ai.summary
                    categoryCandidate = ai.category.isEmpty ? local.category : ai.category
                    provenance = .api(model: api.model)
                    anyAPIUsed = true
                case .failure(let reason):
                    itemFallback = "API 调用失败（\(reason)），已自动回退本地规则提议。"
                    if firstFallback == nil { firstFallback = itemFallback }
                }
            }

            let existingLower = Set(note.tags.map { LocalOrganizer.normalizedTag($0) })
            let suppressedLower = Set(note.suppressedAutoTags.map { LocalOrganizer.normalizedTag($0) })
            var seenNewTags = Set<String>()
            let filteredTags: [String] = tagsCandidate.compactMap { raw in
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                let norm = LocalOrganizer.normalizedTag(trimmed)
                guard !norm.isEmpty,
                      !OrganizationService.isNoiseTag(norm),
                      !existingLower.contains(norm),
                      !suppressedLower.contains(norm),
                      seenNewTags.insert(norm).inserted else { return nil }
                return trimmed
            }

            let cleanSummary = summaryCandidate
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let proposedSummary: String
            if cleanSummary.isEmpty || cleanSummary == note.summary.trimmingCharacters(in: .whitespacesAndNewlines) {
                proposedSummary = ""
            } else {
                proposedSummary = String(cleanSummary.prefix(120))
            }

            let validTargetCategories = Set(Category.standardNames.filter { $0 != "未分类" })
            let resolvedCategory: String? = validTargetCategories.contains(categoryCandidate) ? categoryCandidate : nil

            let proposal = InboxTriageProposal(
                id: note.id,
                note: note,
                suggestedTags: Array(filteredTags.prefix(4)),
                suggestedSummary: proposedSummary,
                suggestedCategory: resolvedCategory,
                suggestedLinks: links,
                provenance: provenance,
                fallbackNotice: itemFallback,
                applyTags: !filteredTags.isEmpty,
                applySummary: !proposedSummary.isEmpty,
                applyCategory: resolvedCategory != nil,
                applyLinks: !links.isEmpty
            )
            proposals.append(proposal)
        }

        return (proposals, anyAPIUsed, firstFallback)
    }

    private struct APIInboxProposalDTO: Decodable {
        let summary: String?
        let tags: [String]?
        let category: String?
    }

    private enum APIProposalOutcome {
        case success((summary: String, tags: [String], category: String))
        case failure(String)
    }

    private static func requestInboxProposalWithAPI(
        api: APIClient,
        title: String,
        body: String,
        sourceURL: String
    ) async -> APIProposalOutcome {
        let allowed = Category.standardNames.joined(separator: "、")
        let instructions = """
        你是一个本地知识库收件箱整理助手，只输出整理提议，不改写原文。
        仅基于提供的数据生成：
        1. summary：不超过 60 字的一句话中文摘要（内容不足则空字符串）。
        2. tags：1 到 4 个简短中文或英文关键词标签，不能重复分类名。
        3. category：从以下 11 个标准分类中选最合适的一项：\(allowed)。拿不准就填"未分类"。
        """
        let prompt = """
        标题：\(title)
        来源链接：\(sourceURL)
        正文片段：
        \(body)
        """
        do {
            let dto = try await api.generate(
                instructions: instructions,
                prompt: prompt,
                shape: #"{"summary":"","tags":[""],"category":"未分类"}"#,
                purpose: "收件箱整理提议",
                as: APIInboxProposalDTO.self
            )
            return .success((
                summary: (dto.summary ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                tags: dto.tags ?? [],
                category: (dto.category ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            ))
        } catch {
            return .failure(APIClient.briefReason(for: error))
        }
    }

    /// 仅将用户明确确认的单项提议写入 SwiftData；绝不改动 note.body / note.title / note.sourceURL。
    @discardableResult
    static func applyInboxProposal(
        _ proposal: InboxTriageProposal,
        categories: [Category],
        existingLinks: [NoteLink],
        in context: ModelContext
    ) -> Bool {
        guard !proposal.isApplied, !proposal.isDismissed, proposal.hasSelectedChange else { return false }
        let note = proposal.note
        var changed = false

        if proposal.applyTags && !proposal.suggestedTags.isEmpty {
            var existingUser = Set(note.userTags.map { LocalOrganizer.normalizedTag($0) })
            for tag in proposal.suggestedTags {
                let norm = LocalOrganizer.normalizedTag(tag)
                guard !norm.isEmpty, existingUser.insert(norm).inserted else { continue }
                note.userTags.append(tag)
                note.suppressedAutoTags.removeAll { LocalOrganizer.normalizedTag($0) == norm }
                changed = true
            }
            note.refreshTags()
        }

        if proposal.applySummary && !proposal.suggestedSummary.isEmpty {
            note.summary = proposal.suggestedSummary
            if note.organizationSource.isEmpty {
                note.organizationSource = proposal.provenance.rawValue
            }
            changed = true
        }

        if proposal.applyCategory, let targetName = proposal.suggestedCategory, targetName != "未分类" {
            let targetCategory = resolveCategory(named: targetName, in: categories, context: context)
            if note.category?.name != targetCategory.name {
                note.category = targetCategory
                note.manuallyClassified = true
                changed = true
            }
        }

        if proposal.applyLinks && !proposal.suggestedLinks.isEmpty {
            for linkSuggestion in proposal.suggestedLinks {
                if LinkDiscoveryService.confirmLink(
                    from: note,
                    to: linkSuggestion.target,
                    contextSnippet: linkSuggestion.contextSnippet,
                    in: context,
                    existingLinks: existingLinks
                ) != nil {
                    changed = true
                }
            }
        }

        if changed {
            note.updatedAt = Date()
            try? context.save()
        }
        return changed
    }

    // MARK: - 2. 每日简报（读昨天日记与收件箱 → 生成新笔记存入「未分类」，不覆盖已有笔记）

    /// 昨天（按当前自然日历）创建的在库笔记。
    static func yesterdayNotes(from notes: [Note], now: Date = Date()) -> [Note] {
        let cal = Calendar.current
        let startOfToday = cal.startOfDay(for: now)
        guard let startOfYesterday = cal.date(byAdding: .day, value: -1, to: startOfToday) else { return [] }
        return notes
            .filter { !$0.isTrashed && $0.createdAt >= startOfYesterday && $0.createdAt < startOfToday }
            .sorted { $0.createdAt > $1.createdAt }
    }

    /// 手动生成今日简报草稿（先预览、确认后才写库）。
    static func generateDailyBriefingDraft(
        notes: [Note],
        now: Date = Date()
    ) async -> DailyBriefingDraft {
        let yesterday = yesterdayNotes(from: notes, now: now)
        let inbox = inboxNotes(from: notes)

        // 去重合并引用笔记（昨日记录优先，其次收件箱前 12 条）
        var seen = Set<UUID>()
        var referenced: [Note] = []
        for item in yesterday.prefix(10) + inbox.prefix(12) {
            if seen.insert(item.id).inserted {
                referenced.append(item)
            }
        }

        let todayLabel = dayFormatter.string(from: now)
        let generatedLabel = dateTimeFormatter.string(from: now)
        let title = "今日简报 · \(todayLabel)"

        var provenance: OrganizationProvenance = .local
        var fallbackNotice: String? = nil
        var aiOverview: String? = nil
        var aiHighlights: [String] = []

        if !referenced.isEmpty, let api = APIClient.configured {
            let apiOutcome = await requestDailyBriefingWithAPI(
                api: api,
                todayLabel: todayLabel,
                yesterday: Array(yesterday.prefix(8)),
                inbox: Array(inbox.prefix(10))
            )
            switch apiOutcome {
            case .success(let dto):
                aiOverview = dto.overview
                aiHighlights = dto.highlights
                provenance = .api(model: api.model)
            case .failure(let reason):
                fallbackNotice = "API 调用失败（\(reason)），已回退本地规则生成简报。"
            }
        }

        let engineLabel = provenance.displayLabel.isEmpty ? "本地规则 (LOCAL)" : provenance.displayLabel
        var lines: [String] = [
            "【AI 生成 · 每日简报】",
            "生成时间：\(generatedLabel) · 引擎：\(engineLabel)",
            "说明：本简报由系统读取昨日笔记与收件箱整理生成，仅作回顾参考，未修改或覆盖任何已有笔记。",
            ""
        ]

        if let aiOverview, !aiOverview.isEmpty {
            lines.append("## 今日总览")
            lines.append(aiOverview)
            lines.append("")
        } else {
            lines.append("## 今日总览")
            lines.append("昨日新增笔记 \(yesterday.count) 篇，当前收件箱（未分类）待整理笔记 \(inbox.count) 篇。")
            lines.append("")
        }

        if !aiHighlights.isEmpty {
            lines.append("## 重点提炼")
            for point in aiHighlights {
                lines.append("- \(point)")
            }
            lines.append("")
        }

        lines.append("## 昨日记录（\(yesterday.count) 篇）")
        if yesterday.isEmpty {
            lines.append("昨日无新增笔记。")
        } else {
            for note in yesterday.prefix(10) {
                let snippet = briefingSnippet(for: note)
                lines.append("- 《\(displayTitle(for: note))》：\(snippet)")
            }
        }
        lines.append("")

        lines.append("## 收件箱待整理（\(inbox.count) 篇）")
        if inbox.isEmpty {
            lines.append("收件箱为空，所有在库笔记均已分类。")
        } else {
            for note in inbox.prefix(12) {
                let snippet = briefingSnippet(for: note)
                lines.append("- 《\(displayTitle(for: note))》：\(snippet)")
            }
            if inbox.count > 12 {
                lines.append("（其余 \(inbox.count - 12) 篇可在「未分类」或「整理收件箱」中查看）")
            }
        }
        lines.append("")

        lines.append("## 来源出处")
        if referenced.isEmpty {
            lines.append("本次简报未引用具体笔记。")
        } else {
            for (idx, note) in referenced.enumerated() {
                let urlPart = note.sourceURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? "（库内笔记 · \(dayFormatter.string(from: note.createdAt))）"
                    : "（\(note.sourceURL)）"
                lines.append("[\(idx + 1)] \(displayTitle(for: note)) \(urlPart)")
            }
        }

        let summaryText: String
        if let aiOverview, !aiOverview.isEmpty {
            summaryText = String(aiOverview.prefix(100))
        } else {
            summaryText = "昨日新增 \(yesterday.count) 篇，收件箱待整理 \(inbox.count) 篇。"
        }

        return DailyBriefingDraft(
            title: title,
            body: lines.joined(separator: "\n"),
            summary: summaryText,
            generatedAt: now,
            provenance: provenance,
            yesterdayCount: yesterday.count,
            inboxCount: inbox.count,
            referencedNotes: referenced,
            fallbackNotice: fallbackNotice
        )
    }

    private struct APIBriefingDTO: Decodable {
        let overview: String?
        let highlights: [String]?
    }

    private enum APIBriefingOutcome {
        case success((overview: String, highlights: [String]))
        case failure(String)
    }

    private static func requestDailyBriefingWithAPI(
        api: APIClient,
        todayLabel: String,
        yesterday: [Note],
        inbox: [Note]
    ) async -> APIBriefingOutcome {
        let instructions = """
        你是一个本地知识库每日简报助手。只基于提供的昨日笔记与收件箱笔记做简洁汇总，绝不编造未提供的内容。
        overview 为 2-3 句中文总览；highlights 为 2-5 条要点（每条不超过 50 字）。
        """
        let yText = yesterday.isEmpty
            ? "（无）"
            : yesterday.map { "- \($0.title)：\(briefingSnippet(for: $0))" }.joined(separator: "\n")
        let iText = inbox.isEmpty
            ? "（无）"
            : inbox.map { "- \($0.title)：\(briefingSnippet(for: $0))" }.joined(separator: "\n")
        let prompt = """
        日期：\(todayLabel)
        【昨日笔记】
        \(yText)

        【收件箱（未分类）】
        \(iText)
        """
        do {
            let dto = try await api.generate(
                instructions: instructions,
                prompt: prompt,
                shape: #"{"overview":"","highlights":[""]}"#,
                purpose: "每日简报",
                as: APIBriefingDTO.self
            )
            let overview = (dto.overview ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let highlights = (dto.highlights ?? [])
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            return .success((overview: overview, highlights: highlights))
        } catch {
            return .failure(APIClient.briefReason(for: error))
        }
    }

    /// 确认将今日简报草稿存为「未分类」新笔记，并建立出处关联链接（绝不覆盖任何已有笔记）。
    @discardableResult
    static func saveDailyBriefing(
        _ draft: DailyBriefingDraft,
        categories: [Category],
        existingLinks: [NoteLink],
        in context: ModelContext
    ) -> Note {
        let uncategorized = resolveCategory(named: "未分类", in: categories, context: context)
        let note = Note(
            title: draft.title,
            sourceURL: "",
            category: uncategorized,
            status: .fullText
        )
        note.body = draft.body
        note.summary = draft.summary
        note.sourceKind = NoteSourceKind.webpage.rawValue
        note.sourceName = "AI 每日简报"
        note.organizationSource = draft.provenance.rawValue
        note.userTags = ["每日简报"]
        note.refreshTags()
        note.createdAt = draft.generatedAt
        note.updatedAt = draft.generatedAt
        context.insert(note)

        var currentLinks = existingLinks
        for ref in draft.referencedNotes {
            if let created = LinkDiscoveryService.confirmLink(
                from: note,
                to: ref,
                contextSnippet: "每日简报引用出处：\(displayTitle(for: ref))",
                in: context,
                existingLinks: currentLinks
            ) {
                currentLinks.append(created)
            }
        }
        try? context.save()
        return note
    }

    // MARK: - 3. 好回答存笔记（问知识库答案 + 出处 → 存入「未分类」新笔记）

    /// 将「问知识库」的一条有效回答存成「未分类」新笔记，标明 AI 回答并附出处链接。
    @discardableResult
    static func saveAskAnswerAsNote(
        question: String,
        passages: [NotePassage],
        engineLabel: String,
        provenance: OrganizationProvenance,
        categories: [Category],
        existingLinks: [NoteLink],
        in context: ModelContext,
        now: Date = Date()
    ) -> Note? {
        guard !passages.isEmpty else { return nil }

        var seen = Set<UUID>()
        var citedNotes: [Note] = []
        for p in passages {
            if seen.insert(p.note.id).inserted {
                citedNotes.append(p.note)
            }
        }

        let cleanQuestion = question
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let clippedQuestion = cleanQuestion.count > 36 ? String(cleanQuestion.prefix(36)) + "…" : cleanQuestion
        let title = "问答笔记：\(clippedQuestion)"

        var lines: [String] = [
            "【AI 回答 · 问知识库沉淀】",
            "保存时间：\(dateTimeFormatter.string(from: now)) · 引擎：\(engineLabel)",
            "说明：以下内容基于本地知识库检索整理，原文出处附于文末。",
            "",
            "## 提问",
            cleanQuestion,
            "",
            "## 回答摘录"
        ]

        for passage in passages {
            let num = (citedNotes.firstIndex(where: { $0.id == passage.note.id }) ?? 0) + 1
            lines.append("[\(num)] \(passage.text)")
        }

        lines.append("")
        lines.append("## 出处链接")
        for (idx, sourceNote) in citedNotes.enumerated() {
            let trimmedURL = sourceNote.sourceURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedURL.isEmpty {
                lines.append("[\(idx + 1)] \(displayTitle(for: sourceNote)) — \(trimmedURL)")
            } else {
                lines.append("[\(idx + 1)] \(displayTitle(for: sourceNote))（库内笔记 · \(dayFormatter.string(from: sourceNote.createdAt))）")
            }
        }

        let uncategorized = resolveCategory(named: "未分类", in: categories, context: context)
        let saved = Note(
            title: title,
            sourceURL: "",
            category: uncategorized,
            status: .fullText
        )
        saved.body = lines.joined(separator: "\n")
        saved.summary = "基于 \(citedNotes.count) 篇库内笔记整理的问答沉淀：\(clippedQuestion)"
        saved.sourceName = "问知识库"
        saved.organizationSource = provenance.rawValue
        saved.userTags = ["问答沉淀"]
        saved.refreshTags()
        saved.createdAt = now
        saved.updatedAt = now
        context.insert(saved)

        var currentLinks = existingLinks
        for sourceNote in citedNotes {
            if let link = LinkDiscoveryService.confirmLink(
                from: saved,
                to: sourceNote,
                contextSnippet: "问知识库回答引用：\(clippedQuestion)",
                in: context,
                existingLinks: currentLinks
            ) {
                currentLinks.append(link)
            }
        }
        try? context.save()
        return saved
    }

    // MARK: - 4. 库体检（孤立笔记 / 失效链接 / 重复标题 / 未链接提及；只读检查，绝不自动修）

    /// 只读全库体检：绝不修改任何笔记或链接。
    static func runLibraryHealthCheck(
        notes: [Note],
        links: [NoteLink],
        now: Date = Date()
    ) -> LibraryHealthReport {
        let activeNotes = notes
            .filter { !$0.isTrashed }
            .sorted {
                if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
                return $0.id.uuidString < $1.id.uuidString
            }

        let validLinks = LinkDiscoveryService.activeLinks(from: links)

        // 1. 孤立笔记（无链入也无链出）
        var connectedIDs = Set<UUID>()
        for link in validLinks {
            if let a = link.first?.id { connectedIDs.insert(a) }
            if let b = link.second?.id { connectedIDs.insert(b) }
        }
        let orphanNotes = activeNotes.filter { !connectedIDs.contains($0.id) }

        // 2. 失效链接（悬空/目标在垃圾桶/自环的 NoteLink + 来源 URL 格式异常）
        var brokenLinks: [BrokenLinkIssue] = []
        for link in links {
            let reason: String?
            if link.first == nil || link.second == nil {
                reason = "关联的一端笔记已不存在（悬空关系）"
            } else if let a = link.first, let b = link.second, a.id == b.id {
                reason = "笔记链接指向了自身（无效自环）"
            } else if link.first?.isTrashed == true || link.second?.isTrashed == true {
                reason = "关联的笔记已移入垃圾桶"
            } else {
                reason = nil
            }
            if let reason {
                let left = link.first.map { displayTitle(for: $0) } ?? "已删除笔记"
                let right = link.second.map { displayTitle(for: $0) } ?? "已删除笔记"
                brokenLinks.append(BrokenLinkIssue(
                    id: "rel-\(ObjectIdentifier(link).hashValue)",
                    kind: .danglingRelation(reason: reason),
                    link: link,
                    note: link.first ?? link.second,
                    title: "\(left) → \(right)",
                    detail: reason
                ))
            }
        }

        for note in activeNotes {
            let rawURL = note.sourceURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawURL.isEmpty else { continue }
            if !isValidHTTPURL(rawURL) {
                brokenLinks.append(BrokenLinkIssue(
                    id: "url-\(note.id.uuidString)",
                    kind: .malformedSourceURL(rawURL: rawURL),
                    link: nil,
                    note: note,
                    title: displayTitle(for: note),
                    detail: "来源链接格式无效：\(rawURL)"
                ))
            }
        }

        // 3. 重复标题（去除首尾空白并忽略大小写后相同的在库笔记）
        var groupedByTitle: [String: [Note]] = [:]
        for note in activeNotes {
            let norm = note.title
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            guard !norm.isEmpty else { continue }
            groupedByTitle[norm, default: []].append(note)
        }
        let duplicateGroups: [DuplicateTitleGroup] = groupedByTitle
            .filter { $0.value.count >= 2 }
            .map { key, groupNotes in
                let sorted = groupNotes.sorted { $0.createdAt > $1.createdAt }
                return DuplicateTitleGroup(
                    id: key,
                    normalizedTitle: key,
                    displayTitle: sorted.first?.title ?? key,
                    notes: sorted
                )
            }
            .sorted { a, b in
                if a.notes.count != b.notes.count { return a.notes.count > b.notes.count }
                return a.displayTitle.localizedCompare(b.displayTitle) == .orderedAscending
            }

        // 4. 未链接提及（复用阶段 3 全库扫描，纯只读）
        let unlinkedMentions = LinkDiscoveryService.findUnlinkedMentions(notes: notes, links: links)

        return LibraryHealthReport(
            scannedAt: now,
            activeNoteCount: activeNotes.count,
            activeLinkCount: validLinks.count,
            orphanNotes: orphanNotes,
            brokenLinks: brokenLinks,
            duplicateTitleGroups: duplicateGroups,
            unlinkedMentions: unlinkedMentions
        )
    }

    /// 手动按需在线探测外部来源 URL 可达性（仅在用户主动点击时执行，只报告 404/410/无法连接，不改动笔记）。
    static func probeExternalSourceURLs(in notes: [Note], maxCount: Int = 30) async -> [BrokenLinkIssue] {
        let targets: [(id: UUID, title: String, url: URL, note: Note)] = notes
            .filter { !$0.isTrashed }
            .compactMap { note in
                let raw = note.sourceURL.trimmingCharacters(in: .whitespacesAndNewlines)
                guard isValidHTTPURL(raw), let url = URL(string: raw) else { return nil }
                return (note.id, displayTitle(for: note), url, note)
            }
            .prefix(maxCount)
            .map { $0 }

        guard !targets.isEmpty else { return [] }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 8
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        var issues: [BrokenLinkIssue] = []
        for item in targets {
            if Task.isCancelled { break }
            var req = URLRequest(url: item.url)
            req.httpMethod = "HEAD"
            do {
                let (_, response) = try await session.data(for: req)
                if let http = response as? HTTPURLResponse, (http.statusCode == 404 || http.statusCode == 410 || http.statusCode >= 500) {
                    issues.append(BrokenLinkIssue(
                        id: "http-\(item.id.uuidString)",
                        kind: .unreachableSourceURL(url: item.url.absoluteString, statusDetail: "HTTP \(http.statusCode)"),
                        link: nil,
                        note: item.note,
                        title: item.title,
                        detail: "外链返回 HTTP \(http.statusCode)：\(item.url.absoluteString)"
                    ))
                }
            } catch let urlError as URLError where urlError.code == .cannotFindHost || urlError.code == .dnsLookupFailed || urlError.code == .cannotConnectToHost {
                issues.append(BrokenLinkIssue(
                    id: "http-\(item.id.uuidString)",
                    kind: .unreachableSourceURL(url: item.url.absoluteString, statusDetail: "无法连接主机"),
                    link: nil,
                    note: item.note,
                    title: item.title,
                    detail: "外链无法连接：\(item.url.absoluteString)"
                ))
            } catch {
                continue
            }
        }
        return issues
    }

    // MARK: - 内部工具

    private static func resolveCategory(
        named name: String,
        in categories: [Category],
        context: ModelContext
    ) -> Category {
        if let existing = categories.first(where: { $0.name == name }) {
            return existing
        }
        let created = Category(name: name)
        context.insert(created)
        return created
    }

    private static func displayTitle(for note: Note) -> String {
        let trimmed = note.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "未命名笔记" : trimmed
    }

    private static func briefingSnippet(for note: Note) -> String {
        let summary = note.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !summary.isEmpty {
            return String(summary.prefix(80))
        }
        let preview = NoteTextQuality.cardPreview(for: note).trimmingCharacters(in: .whitespacesAndNewlines)
        if !preview.isEmpty {
            return String(preview.prefix(80))
        }
        let cleanBody = note.body
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleanBody.isEmpty ? "（无正文摘要）" : String(cleanBody.prefix(80))
    }

    private static func isValidHTTPURL(_ raw: String) -> Bool {
        guard let components = URLComponents(string: raw),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty else {
            return false
        }
        return true
    }
}
