import SwiftUI
import SwiftData
#if os(macOS)
import AppKit
#endif

// MARK: - 屏 4：问知识库（独立整屏 · 严格本地溯源）

/// 独立整屏「问知识库」：
/// - 严格复用 `LibraryTools.retrieve`（含 Turn 13 相关性门槛与同笔记去重）与 `OrganizationService.answer`；
/// - 会话记录仅保留在本屏 `@State` 内，不写入 SwiftData、不新建笔记；
/// - 库中无命中或低于相关性门槛时，直接返回固定文案「笔记中没有相关内容。」绝不编造外部信息。
struct AskLibraryView: View {
    var onSelectNote: ((UUID) -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.modelContext) private var context
    @Environment(ThemeStore.self) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    @Query private var notes: [Note]
    @Query private var categories: [Category]
    @Query private var allLinks: [NoteLink]

    private var isRegularIOS: Bool {
        #if os(iOS)
        return horizontalSizeClass == .regular
        #else
        return false
        #endif
    }

    @State private var question = ""
    @State private var exchanges: [AskExchange] = []
    @State private var busy = false
    @State private var engineState: EngineBadgeState = .localRetrieval

    private enum EngineBadgeState: Equatable {
        case onDevice
        case api(model: String)
        case localRetrieval

        var label: String {
            switch self {
            case .onDevice: return "本机模型"
            case .api: return "API 模式"
            case .localRetrieval: return "本地检索"
            }
        }

        var icon: String {
            switch self {
            case .onDevice, .localRetrieval: return "sparkles"
            case .api: return "network"
            }
        }

        var provenance: OrganizationProvenance {
            switch self {
            case .onDevice: return .onDevice
            case .api(let model): return .api(model: model)
            case .localRetrieval: return .local
            }
        }

        var helpText: String {
            switch self {
            case .onDevice:
                return "当前推理引擎：Apple 本机模型（完全端侧离线运行）"
            case .api(let model):
                return model.isEmpty
                    ? "当前推理引擎：自带 API 模式（仅发送本地命中片段）"
                    : "当前推理引擎：API 模式 · \(model)（仅发送本地命中片段）"
            case .localRetrieval:
                return "当前为本地关键词严格溯源检索（未启用本机模型或 API 时仍可完整离线问答）"
            }
        }
    }

    private var activeNotes: [Note] {
        notes.filter { !$0.isTrashed }
    }

    /// 沿用现有预置快捷问题逻辑：取库内频次最高的 2 个非噪音标签 + 1 条防幻觉兜底测试题。
    private var starterPrompts: [String] {
        var tagCounts: [String: Int] = [:]
        for note in activeNotes {
            for tag in note.tags where !OrganizationService.isNoiseTag(tag) && tag.count >= 2 {
                tagCounts[tag, default: 0] += 1
            }
        }
        let topTags = tagCounts
            .sorted { a, b in
                if a.value != b.value { return a.value > b.value }
                return a.key < b.key
            }
            .prefix(2)
            .map { "关于「\($0.key)」我存过哪些内容？" }

        let emptyTestPrompt = activeNotes.contains(where: {
            $0.title.localizedCaseInsensitiveContains("量子计算") || $0.body.localizedCaseInsensitiveContains("量子计算")
        }) ? "我存过火星基地建设计划的资料吗？" : "我存过量子计算的资料吗？"

        return topTags + [emptyTestPrompt]
    }

    var body: some View {
        VStack(spacing: 0) {
            #if os(macOS)
            macTopBar
            #endif
            groundingBanner
            Divider().overlay(Notion.Palette.hairline)

            conversationStream

            Divider().overlay(Notion.Palette.hairline)
            bottomComposerDock
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { AmbientBackgroundView() }
        #if !os(macOS)
        .navigationTitle("问知识库")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 8) {
                    engineBadgePill
                    if !exchanges.isEmpty && !busy {
                        clearSessionButton
                    }
                }
            }
        }
        #endif
        .onAppear { refreshEngineBadge() }
        #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshEngineBadge()
        }
        #endif
    }

    // MARK: - 顶部栏与红线横幅

    #if os(macOS)
    private var macTopBar: some View {
        HStack(alignment: .center, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(theme.accentColor(for: colorScheme))
                Text("问知识库")
                    .font(.title3.bold())
                    .foregroundStyle(Notion.Palette.ink)
            }
            Text("\(activeNotes.count) 条本地笔记")
                .v2MonospacedMeta()
                .foregroundStyle(Notion.Palette.tertiary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    Capsule().fill(Notion.Palette.ink.opacity(colorScheme == .dark ? 0.06 : 0.045))
                )
            Spacer(minLength: 8)
            engineBadgePill
            if !exchanges.isEmpty && !busy {
                clearSessionButton
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }
    #endif

    private var engineBadgePill: some View {
        let accent = theme.accentColor(for: colorScheme)
        return HStack(spacing: 5) {
            Image(systemName: engineState.icon)
                .font(.system(size: 10.5, weight: .semibold))
            Text(engineState.label)
                .v2MonospacedMeta()
                .lineLimit(1)
        }
        .foregroundStyle(accent)
        .padding(.horizontal, 10)
        .padding(.vertical, 4.5)
        .background(
            Capsule().fill(accent.opacity(colorScheme == .dark ? 0.14 : 0.10))
        )
        .overlay(
            Capsule().strokeBorder(accent.opacity(colorScheme == .dark ? 0.34 : 0.28), lineWidth: 0.7)
        )
        .help(engineState.helpText)
    }

    private var clearSessionButton: some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                exchanges.removeAll()
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "trash")
                    .font(.system(size: 11, weight: .medium))
                #if os(macOS)
                Text("清空会话")
                    .font(Notion.Font.caption)
                #endif
            }
            .foregroundStyle(Notion.Palette.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4.5)
            .background(
                Capsule().fill(Notion.Palette.ink.opacity(colorScheme == .dark ? 0.07 : 0.05))
            )
            .overlay(
                Capsule().strokeBorder(Notion.Palette.hairline, lineWidth: 0.6)
            )
        }
        .buttonStyle(.plain)
        .help("清空本次对话记录（对话仅保留在本屏，不写入笔记库）")
        .accessibilityLabel("清空本次对话")
    }

    /// 常驻红线横幅：任何滚动状态下都保持可见。
    private var groundingBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(AppTheme.Semantic.localGreen)
            Text("严格溯源：仅按本地笔记作答，库中无记录则如实告知")
                .font(Notion.Font.caption)
                .foregroundStyle(Notion.Palette.secondary)
                .lineLimit(2)
            Spacer(minLength: 8)
            Text("\(activeNotes.count) 篇可检")
                .v2MonospacedMeta()
                .foregroundStyle(Notion.Palette.tertiary)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(
                    colorScheme == .dark
                        ? Color.white.opacity(0.04)
                        : Notion.Palette.cardBackground
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Notion.Palette.hairline, lineWidth: 0.65)
        )
        .padding(.horizontal, isRegularIOS ? 28 : 16)
        .padding(.top, topBannerPadding)
        .padding(.bottom, 10)
        .frame(maxWidth: isRegularIOS ? 820 : .infinity)
        .frame(maxWidth: .infinity)
    }

    private var topBannerPadding: CGFloat {
        #if os(macOS)
        return 0
        #else
        return 10
        #endif
    }

    // MARK: - 对话流

    private var conversationStream: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if exchanges.isEmpty {
                        emptyGuideCard
                    }
                    ForEach(exchanges) { exchange in
                        AskExchangeCard(
                            exchange: exchange,
                            onSelectNote: onSelectNote,
                            onSaveAsNote: {
                                saveExchangeAsNote(exchangeID: exchange.id)
                            }
                        )
                        .id(exchange.id)
                    }
                    Color.clear
                        .frame(height: 1)
                        .id("ask-stream-bottom")
                }
                .frame(maxWidth: isRegularIOS ? 820 : 780, alignment: .leading)
                .padding(.horizontal, isRegularIOS ? 28 : 18)
                .padding(.vertical, isRegularIOS ? 20 : 16)
                .frame(maxWidth: .infinity)
            }
            .onChange(of: exchanges.count) { _, _ in
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) {
                    proxy.scrollTo("ask-stream-bottom", anchor: .bottom)
                }
            }
            .onChange(of: busy) { _, isBusy in
                if !isBusy {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) {
                        proxy.scrollTo("ask-stream-bottom", anchor: .bottom)
                    }
                }
            }
        }
    }

    private var emptyGuideCard: some View {
        let accent = theme.accentColor(for: colorScheme)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(accent)
                Text("向你的本地知识库提问")
                    .font(Notion.Font.listTitle)
                    .foregroundStyle(Notion.Palette.ink)
            }

            Text("只检索你在本地资料库中保存过的原文片段，并附带可点击角标与出处卡片；库里没有相关记录时会直接回复「笔记中没有相关内容。」绝不编造外部知识。")
                .font(Notion.Font.secondary)
                .foregroundStyle(Notion.Palette.secondary)
                .lineSpacing(4)

            FlowLayout(spacing: 8) {
                guideCapabilityPill(icon: "doc.text.magnifyingglass", text: "原文片段摘录")
                guideCapabilityPill(icon: "link", text: "角标直达笔记")
                guideCapabilityPill(icon: "shield.lefthalf.filled", text: "无记录如实拒答")
            }

            HStack(spacing: 6) {
                Circle()
                    .fill(AppTheme.Semantic.localGreen)
                    .frame(width: 5, height: 5)
                Text("会话仅保存在当前页面，不写入笔记库、不新建笔记")
                    .v2MonospacedMeta()
                    .foregroundStyle(Notion.Palette.tertiary)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .v2GlassCard(cornerRadius: 16)
    }

    private func guideCapabilityPill(icon: String, text: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(theme.accentColor(for: colorScheme))
            Text(text)
                .font(Notion.Font.caption)
                .foregroundStyle(Notion.Palette.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            Capsule().fill(Notion.Palette.ink.opacity(colorScheme == .dark ? 0.06 : 0.04))
        )
        .overlay(
            Capsule().strokeBorder(Notion.Palette.hairline, lineWidth: 0.6)
        )
    }

    // MARK: - 底部快捷问题胶囊 + 自由提问输入框

    private var bottomComposerDock: some View {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let solidAccent = theme.accentSolidColor(for: colorScheme)
        let accent = theme.accentColor(for: colorScheme)

        return VStack(alignment: .leading, spacing: 10) {
            // 预设快捷问题胶囊（常驻输入框上方，随时一键点问）
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(starterPrompts, id: \.self) { prompt in
                        Button {
                            ask(prompt)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "arrow.turn.down.right")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(accent)
                                Text(prompt)
                                    .font(Notion.Font.caption)
                                    .foregroundStyle(Notion.Palette.ink)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(
                                Capsule().fill(Notion.Palette.ink.opacity(colorScheme == .dark ? 0.08 : 0.05))
                            )
                            .overlay(
                                Capsule().strokeBorder(Notion.Palette.hairline, lineWidth: 0.65)
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(busy)
                    }
                }
            }

            // 自由文本输入栏
            HStack(spacing: 10) {
                TextField("向你的本地知识库提问…", text: $question)
                    .font(Notion.Font.body)
                    .foregroundStyle(Notion.Palette.ink)
                    .textFieldStyle(.plain)
                    .disabled(busy)
                    .onSubmit { ask(question) }

                Button {
                    ask(question)
                } label: {
                    Group {
                        if busy {
                            ProgressView()
                                .controlSize(.small)
                                .tint(.white)
                        } else {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(Color.white)
                        }
                    }
                    .frame(width: 30, height: 30)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous).fill(
                            trimmed.isEmpty || busy
                                ? Notion.Palette.tertiary.opacity(0.42)
                                : solidAccent
                        )
                    )
                }
                .buttonStyle(.plain)
                .disabled(busy || trimmed.isEmpty)
                .accessibilityLabel("发送提问")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(
                        colorScheme == .dark
                            ? Color(hex: AppTheme.V2DarkHex.surface).opacity(0.88)
                            : Notion.Palette.cardBackground
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(
                        trimmed.isEmpty ? Notion.Palette.hairline : accent.opacity(0.55),
                        lineWidth: 1
                    )
            )
        }
        .frame(maxWidth: isRegularIOS ? 820 : 780)
        .padding(.horizontal, isRegularIOS ? 28 : 18)
        .padding(.vertical, isRegularIOS ? 14 : 12)
        .frame(maxWidth: .infinity)
        .background(
            colorScheme == .dark
                ? Color(hex: AppTheme.V2DarkHex.sidebar).opacity(0.86)
                : Notion.Palette.sidebarBackground
        )
    }

    // MARK: - 推理引擎状态与检索调用（严守既有检索门槛与防幻觉红线）

    private func refreshEngineBadge() {
        if OrganizationService.onDeviceAvailable {
            engineState = .onDevice
        } else if let api = APIClient.configured {
            engineState = .api(model: api.model)
        } else {
            engineState = .localRetrieval
        }
    }

    private func ask(_ rawQuestion: String) {
        let trimmed = rawQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !busy else { return }
        question = ""
        busy = true

        let exchange = AskExchange(question: trimmed, passages: [], isPending: true)
        let exchangeID = exchange.id
        exchanges.append(exchange)
        let snapshotNotes = activeNotes

        Task { @MainActor in
            let candidates = LibraryTools.retrieve(question: trimmed, notes: snapshotNotes)
            let outcome: AnswerSynthesisResult
            if candidates.isEmpty {
                outcome = AnswerSynthesisResult(
                    passages: [],
                    synthesizedPoints: [],
                    provenance: .local,
                    fallbackNotice: nil
                )
            } else {
                outcome = await OrganizationService.answerSynthesized(question: trimmed, candidates: candidates)
            }
            if let index = exchanges.firstIndex(where: { $0.id == exchangeID }) {
                exchanges[index].passages = outcome.passages
                exchanges[index].synthesizedPoints = outcome.synthesizedPoints
                exchanges[index].provenance = outcome.provenance
                exchanges[index].fallbackNotice = outcome.fallbackNotice
                exchanges[index].isPending = false
            }
            busy = false
        }
    }
    private func saveExchangeAsNote(exchangeID: UUID) {
        guard let index = exchanges.firstIndex(where: { $0.id == exchangeID }),
              !exchanges[index].isPending,
              !exchanges[index].passages.isEmpty,
              exchanges[index].savedNote == nil else { return }

        let item = exchanges[index]
        if let saved = SelfGrowthService.saveAskAnswerAsNote(
            question: item.question,
            passages: item.passages,
            engineLabel: engineState.label,
            provenance: engineState.provenance,
            categories: categories,
            existingLinks: allLinks,
            in: context
        ) {
            exchanges[index].savedNote = saved
        }
    }
}

// MARK: - 会话模型与气泡卡片（仅内存会话，仅在用户主动点「存成笔记」时写入未分类）

private struct AskExchange: Identifiable {
    let id = UUID()
    let question: String
    var passages: [NotePassage] = []
    var synthesizedPoints: [SynthesizedAnswerPoint] = []
    var provenance: OrganizationProvenance = .local
    var fallbackNotice: String? = nil
    var isPending: Bool = true
    var savedNote: Note? = nil
}

private struct AskExchangeCard: View {
    let exchange: AskExchange
    let onSelectNote: ((UUID) -> Void)?
    let onSaveAsNote: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(ThemeStore.self) private var theme

    private var citedNotes: [Note] {
        var seen = Set<UUID>()
        var ordered: [Note] = []
        for passage in exchange.passages {
            if seen.insert(passage.note.id).inserted {
                ordered.append(passage.note)
            }
        }
        return ordered
    }

    private func citationNumber(for noteID: UUID) -> Int {
        (citedNotes.firstIndex(where: { $0.id == noteID }) ?? 0) + 1
    }

    private func sourceLabel(for note: Note) -> String {
        let raw = note.sourceName.isEmpty ? (LocalOrganizer.domain(note.sourceURL) ?? "") : note.sourceName
        if !raw.isEmpty {
            return raw.hasPrefix("www.") ? String(raw.dropFirst(4)) : raw
        }
        return note.createdAt.formatted(.dateTime.month().day())
    }

    private var answerStatusText: String {
        if exchange.isPending { return "检索中…" }
        if exchange.passages.isEmpty { return "0 条命中" }
        if !exchange.synthesizedPoints.isEmpty {
            return "API 综合 \(exchange.synthesizedPoints.count) 条 · \(citedNotes.count) 篇出处"
        }
        return "命中 \(exchange.passages.count) 段 · \(citedNotes.count) 篇笔记"
    }

    private var answerHeaderTitle: String {
        if !exchange.synthesizedPoints.isEmpty {
            return "API 综合溯源回答"
        }
        return "本地溯源回答"
    }

    var body: some View {
        let accent = theme.accentColor(for: colorScheme)
        let userBubbleShape = UnevenRoundedRectangle(
            topLeadingRadius: 16,
            bottomLeadingRadius: 16,
            bottomTrailingRadius: 4,
            topTrailingRadius: 16,
            style: .continuous
        )

        VStack(alignment: .leading, spacing: 10) {
            // 用户提问气泡（右对齐冷蓝玻璃）
            HStack {
                Spacer(minLength: 44)
                Text(exchange.question)
                    .font(Notion.Font.body)
                    .foregroundStyle(colorScheme == .dark ? Color.white : Notion.Palette.ink)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background {
                        if colorScheme == .dark {
                            userBubbleShape.fill(
                                LinearGradient(
                                    colors: [
                                        theme.accentSolidColor(for: colorScheme).opacity(0.36),
                                        Color(hex: theme.darkAccentStyle.secondaryHex).opacity(0.30)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                        } else {
                            userBubbleShape.fill(accent.opacity(0.11))
                        }
                    }
                    .overlay(
                        userBubbleShape.strokeBorder(
                            accent.opacity(colorScheme == .dark ? 0.45 : 0.30),
                            lineWidth: 0.75
                        )
                    )
                    .textSelection(.enabled)
            }

            // AI 溯源回答卡片（左对齐深色/浅色液态玻璃卡片）
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 6) {
                    Image(systemName: exchange.synthesizedPoints.isEmpty ? "sparkles" : "network")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(accent)
                    Text(answerHeaderTitle)
                        .font(Notion.Font.caption.weight(.semibold))
                        .foregroundStyle(Notion.Palette.secondary)
                    Spacer(minLength: 8)
                    Text(answerStatusText)
                        .v2MonospacedMeta()
                        .foregroundStyle(Notion.Palette.tertiary)
                }

                if exchange.isPending {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("正在检索本地笔记…")
                            .font(Notion.Font.secondary)
                            .foregroundStyle(Notion.Palette.secondary)
                    }
                } else if exchange.passages.isEmpty {
                    // 防幻觉硬规则固定文案（一字不改）
                    Text("笔记中没有相关内容。")
                        .font(Notion.Font.body)
                        .foregroundStyle(Notion.Palette.ink)
                        .textSelection(.enabled)

                    HStack(spacing: 5) {
                        Circle()
                            .fill(AppTheme.Semantic.localGreen)
                            .frame(width: 5, height: 5)
                        Text("严格溯源防幻觉 · 未编造外部信息")
                            .v2MonospacedMeta()
                    }
                    .foregroundStyle(Notion.Palette.tertiary)
                } else {
                    if let fallbackNotice = exchange.fallbackNotice, !fallbackNotice.isEmpty {
                        Text(fallbackNotice)
                            .font(Notion.Font.caption)
                            .foregroundStyle(Notion.Palette.tertiary)
                    }

                    if !exchange.synthesizedPoints.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(exchange.synthesizedPoints) { point in
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(point.text)
                                        .font(Notion.Font.body)
                                        .foregroundStyle(Notion.Palette.ink)
                                        .lineSpacing(5)
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)

                                    FlowLayout(spacing: 6) {
                                        ForEach(point.citationNumbers, id: \.self) { num in
                                            let idx = num - 1
                                            if citedNotes.indices.contains(idx) {
                                                let citedNote = citedNotes[idx]
                                                noteJumpControl(note: citedNote) {
                                                    Text("[\(num)] \(citedNote.title)")
                                                        .v2MonospacedMeta()
                                                        .foregroundStyle(accent)
                                                        .lineLimit(1)
                                                        .padding(.horizontal, 7)
                                                        .padding(.vertical, 2.5)
                                                        .background(
                                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                                .fill(accent.opacity(colorScheme == .dark ? 0.16 : 0.11))
                                                        )
                                                        .overlay(
                                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                                .strokeBorder(accent.opacity(0.35), lineWidth: 0.6)
                                                        )
                                                }
                                                .help("点击打开出处笔记：\(citedNote.title)")
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 11) {
                            ForEach(exchange.passages) { passage in
                                let citeNum = citationNumber(for: passage.note.id)
                                HStack(alignment: .top, spacing: 9) {
                                    noteJumpControl(note: passage.note) {
                                        Text("[\(citeNum)]")
                                            .v2MonospacedMeta()
                                            .foregroundStyle(accent)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2.5)
                                            .background(
                                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                    .fill(accent.opacity(colorScheme == .dark ? 0.16 : 0.11))
                                            )
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                    .strokeBorder(accent.opacity(0.35), lineWidth: 0.6)
                                            )
                                    }
                                    .help("点击打开出处笔记：\(passage.note.title)")

                                    Text(passage.text)
                                        .font(Notion.Font.body)
                                        .foregroundStyle(Notion.Palette.ink)
                                        .lineSpacing(5)
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                    }

                    Divider().overlay(Notion.Palette.hairline)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("引用出处（点击打开原文）")
                            .v2MonospacedMeta()
                            .foregroundStyle(Notion.Palette.tertiary)

                        ForEach(Array(citedNotes.enumerated()), id: \.element.id) { index, note in
                            noteJumpControl(note: note) {
                                HStack(spacing: 8) {
                                    Text("[\(index + 1)]")
                                        .v2MonospacedMeta()
                                        .foregroundStyle(accent)
                                    Text(note.title)
                                        .font(Notion.Font.secondary.weight(.medium))
                                        .foregroundStyle(Notion.Palette.ink)
                                        .lineLimit(1)
                                    Spacer(minLength: 8)
                                    Text(sourceLabel(for: note))
                                        .v2MonospacedMeta()
                                        .foregroundStyle(Notion.Palette.tertiary)
                                        .lineLimit(1)
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(Notion.Palette.tertiary)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7.5)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(Notion.Palette.ink.opacity(colorScheme == .dark ? 0.055 : 0.04))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(Notion.Palette.hairline, lineWidth: 0.55)
                                )
                                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                        }
                    }

                    Divider().overlay(Notion.Palette.hairline)

                    HStack(spacing: 10) {
                        if let saved = exchange.savedNote {
                            HStack(spacing: 5) {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(AppTheme.Semantic.localGreen)
                                Text("已存入「未分类」")
                                    .font(Notion.Font.caption.weight(.medium))
                                    .foregroundStyle(Notion.Palette.secondary)
                            }
                            Spacer(minLength: 6)
                            noteJumpControl(note: saved) {
                                Label("打开笔记", systemImage: "arrow.up.right.square")
                                    .font(Notion.Font.caption.weight(.semibold))
                                    .foregroundStyle(accent)
                            }
                        } else {
                            Text("觉得这条回答有价值？")
                                .font(Notion.Font.caption)
                                .foregroundStyle(Notion.Palette.tertiary)
                            Spacer(minLength: 6)
                            Button {
                                onSaveAsNote()
                            } label: {
                                Label("存成笔记", systemImage: "square.and.arrow.down")
                                    .font(Notion.Font.caption.weight(.semibold))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help("把本次回答与出处存成一篇新笔记，自动放进「未分类」")
                        }
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .v2GlassCard(cornerRadius: 16)
        }
    }

    @ViewBuilder
    private func noteJumpControl<Label: View>(note: Note, @ViewBuilder label: () -> Label) -> some View {
        if let onSelectNote {
            Button { onSelectNote(note.id) } label: { label() }
                .buttonStyle(.plain)
        } else {
            NavigationLink { NoteDetailView(note: note) } label: { label() }
                .buttonStyle(.plain)
        }
    }
}
