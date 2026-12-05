import SwiftUI
import SwiftData
#if os(macOS)
import AppKit
#endif

// MARK: - 阶段 4：自生长工作台（收件箱整理 / 每日简报 / 库体检；全部按「AI 只提议、用户确认」）

enum SelfGrowthTab: String, CaseIterable, Identifiable {
    case inbox = "收件箱整理"
    case briefing = "每日简报"
    case health = "库体检"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .inbox: return "tray.full"
        case .briefing: return "newspaper"
        case .health: return "stethoscope"
        }
    }
}

struct SelfGrowthWorkspaceView: View {
    var initialTab: SelfGrowthTab = .inbox
    var onSelectNote: ((UUID) -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.modelContext) private var context
    @Environment(ThemeStore.self) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Query private var notes: [Note]
    @Query private var categories: [Category]
    @Query private var allLinks: [NoteLink]

    @State private var selectedTab: SelfGrowthTab = .inbox
    @State private var apiLabel: String = "本地规则 (LOCAL)"

    // 1. 收件箱整理状态
    @State private var inboxProposals: [InboxTriageProposal] = []
    @State private var isProposingInbox = false
    @State private var inboxFallbackNotice: String? = nil
    @State private var inboxStatusMessage: String? = nil

    // 2. 每日简报状态
    @State private var briefingDraft: DailyBriefingDraft? = nil
    @State private var isGeneratingBriefing = false
    @State private var savedBriefingNote: Note? = nil

    // 3. 库体检状态
    @State private var healthReport: LibraryHealthReport? = nil
    @State private var externalBrokenLinks: [BrokenLinkIssue] = []
    @State private var isProbingExternalLinks = false
    @State private var healthActionNotice: String? = nil
    @State private var confirmTrashDuplicate: Note? = nil

    private var inboxNotes: [Note] {
        SelfGrowthService.inboxNotes(from: notes)
    }

    private var yesterdayNotes: [Note] {
        SelfGrowthService.yesterdayNotes(from: notes)
    }

    init(initialTab: SelfGrowthTab = .inbox, onSelectNote: ((UUID) -> Void)? = nil) {
        self.initialTab = initialTab
        self.onSelectNote = onSelectNote
        _selectedTab = State(initialValue: initialTab)
    }

    var body: some View {
        VStack(spacing: 0) {
            #if os(macOS)
            macTopBar
            #endif
            guardrailBanner
            tabSwitcherBar
            Divider().overlay(Notion.Palette.hairline)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch selectedTab {
                    case .inbox:
                        inboxTriageSection
                    case .briefing:
                        dailyBriefingSection
                    case .health:
                        libraryHealthSection
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
                .frame(maxWidth: 780, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { AmbientBackgroundView() }
        #if !os(macOS)
        .navigationTitle("自生长")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                enginePill
            }
        }
        #endif
        .onAppear {
            refreshEngineLabel()
        }
        #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshEngineLabel()
        }
        #endif
        .alert("将这篇重复标题笔记移到垃圾桶？", isPresented: Binding(
            get: { confirmTrashDuplicate != nil },
            set: { if !$0 { confirmTrashDuplicate = nil } }
        )) {
            Button("移到垃圾桶", role: .destructive) {
                if let target = confirmTrashDuplicate {
                    TrashService.trash(target)
                    try? context.save()
                    healthActionNotice = "已将「\(target.title)」移入垃圾桶（可在垃圾桶恢复）。"
                    healthReport = SelfGrowthService.runLibraryHealthCheck(notes: notes, links: allLinks)
                }
                confirmTrashDuplicate = nil
            }
            Button("取消", role: .cancel) { confirmTrashDuplicate = nil }
        } message: {
            Text("不会直接彻底删除，\(TrashService.retentionText)，期间随时可恢复。")
        }
    }

    // MARK: - 顶部栏与原则横幅

    #if os(macOS)
    private var macTopBar: some View {
        HStack(alignment: .center, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "leaf.arrow.triangle.circlepath")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(theme.accentColor(for: colorScheme))
                Text("自生长")
                    .font(.title3.bold())
                    .foregroundStyle(Notion.Palette.ink)
            }
            Text("未分类 \(inboxNotes.count) · 在库 \(notes.filter { !$0.isTrashed }.count)")
                .v2MonospacedMeta()
                .foregroundStyle(Notion.Palette.tertiary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    Capsule().fill(Notion.Palette.ink.opacity(colorScheme == .dark ? 0.06 : 0.045))
                )
            Spacer(minLength: 8)
            enginePill
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }
    #endif

    private var enginePill: some View {
        let hasAPI = APIClient.configured != nil
        let tint = hasAPI ? theme.accentColor(for: colorScheme) : AppTheme.Semantic.localGreen
        return HStack(spacing: 5) {
            Image(systemName: hasAPI ? "network" : "cpu")
                .font(.system(size: 10.5, weight: .semibold))
            Text(apiLabel)
                .v2MonospacedMeta()
                .lineLimit(1)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 10)
        .padding(.vertical, 4.5)
        .background(
            Capsule().fill(tint.opacity(colorScheme == .dark ? 0.14 : 0.10))
        )
        .overlay(
            Capsule().strokeBorder(tint.opacity(0.32), lineWidth: 0.7)
        )
    }

    private var guardrailBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "hand.raised.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(AppTheme.Semantic.localGreen)
            Text("AI 只提议、用户确认才落盘：绝不擅自改动正文、标题或移动分类；未填 API Key 时自动走本地规则回退。")
                .font(Notion.Font.caption)
                .foregroundStyle(Notion.Palette.secondary)
                .lineLimit(2)
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .background(Notion.Palette.ink.opacity(colorScheme == .dark ? 0.03 : 0.02))
    }

    private var tabSwitcherBar: some View {
        HStack(spacing: 8) {
            ForEach(SelfGrowthTab.allCases) { tab in
                let selected = selectedTab == tab
                let accent = theme.accentColor(for: colorScheme)
                Button {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
                        selectedTab = tab
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: tab.icon)
                            .font(.system(size: 11.5, weight: .semibold))
                        Text(tab.rawValue)
                            .font(Notion.Font.secondary.weight(selected ? .semibold : .medium))
                    }
                    .foregroundStyle(selected ? accent : Notion.Palette.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(
                        Capsule().fill(
                            selected
                                ? accent.opacity(colorScheme == .dark ? 0.16 : 0.11)
                                : Notion.Palette.ink.opacity(colorScheme == .dark ? 0.045 : 0.035)
                        )
                    )
                    .overlay(
                        Capsule().strokeBorder(
                            selected ? accent.opacity(0.4) : Notion.Palette.hairline,
                            lineWidth: 0.7
                        )
                    )
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    // MARK: - 1. 收件箱整理

    private var inboxTriageSection: some View {
        let pendingCount = inboxProposals.filter { !$0.isApplied && !$0.isDismissed && $0.hasSelectedChange }.count

        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("收件箱整理（未分类 \(inboxNotes.count) 篇）")
                            .font(Notion.Font.h2)
                            .foregroundStyle(Notion.Palette.ink)
                        Text("为每条未分类笔记生成标签、一句话摘要、相关链接与目标分类提议，逐条确认后才应用。")
                            .font(Notion.Font.caption)
                            .foregroundStyle(Notion.Palette.secondary)
                    }
                    Spacer(minLength: 8)
                    Button {
                        runInboxTriage()
                    } label: {
                        HStack(spacing: 6) {
                            if isProposingInbox {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "wand.and.stars")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            Text(isProposingInbox ? "生成提议中…" : "整理收件箱")
                                .font(Notion.Font.secondary.weight(.semibold))
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(theme.accentSolidColor(for: colorScheme))
                    .disabled(isProposingInbox || inboxNotes.isEmpty)
                }

                if let inboxFallbackNotice {
                    subtleNoticeBanner(icon: "info.circle", text: inboxFallbackNotice, tint: AppTheme.Semantic.partialAmber)
                }
                if let inboxStatusMessage {
                    subtleNoticeBanner(icon: "checkmark.circle.fill", text: inboxStatusMessage, tint: AppTheme.Semantic.localGreen)
                }
            }
            .padding(16)
            .v2GlassCard(cornerRadius: 16, highlighted: true)

            if inboxNotes.isEmpty && inboxProposals.isEmpty {
                emptyStateCard(
                    icon: "tray",
                    title: "收件箱暂无未分类笔记",
                    detail: "所有在库笔记均已有明确分类；以后新收录进「未分类」的笔记可随时在这里一键生成整理提议。"
                )
            } else if inboxProposals.isEmpty {
                emptyStateCard(
                    icon: "checklist",
                    title: "等待生成整理提议",
                    detail: "点击上方「整理收件箱」扫描这 \(inboxNotes.count) 篇未分类笔记。扫描本身只读，不会修改任何笔记。"
                )
            } else {
                if pendingCount > 0 {
                    HStack(spacing: 10) {
                        Text("已勾选 \(pendingCount) 条待确认提议")
                            .font(Notion.Font.caption)
                            .foregroundStyle(Notion.Palette.secondary)
                        Spacer()
                        Button {
                            applyAllSelectedInboxProposals()
                        } label: {
                            Label("确认应用全部已勾选（\(pendingCount)）", systemImage: "checkmark.circle.fill")
                                .font(Notion.Font.caption.weight(.semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 4)
                }

                ForEach($inboxProposals) { $proposal in
                    inboxProposalCard(proposal: $proposal)
                }
            }
        }
    }

    private func inboxProposalCard(proposal: Binding<InboxTriageProposal>) -> some View {
        let item = proposal.wrappedValue
        let accent = theme.accentColor(for: colorScheme)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                noteJumpControl(note: item.note) {
                    Text(item.note.title.isEmpty ? "未命名笔记" : item.note.title)
                        .font(Notion.Font.listTitle)
                        .foregroundStyle(Notion.Palette.ink)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 6)
                if item.isApplied {
                    statusPill("已应用", tint: AppTheme.Semantic.localGreen)
                } else if item.isDismissed {
                    statusPill("已忽略", tint: Notion.Palette.tertiary)
                } else {
                    statusPill(item.provenance.monoBadge.isEmpty ? "LOCAL" : item.provenance.monoBadge, tint: accent)
                }
            }

            if !item.hasAnyActionableSuggestion {
                Text("这条笔记当前没有新增提议（内容较短或已有完整摘要与标签），无需改动。")
                    .font(Notion.Font.caption)
                    .foregroundStyle(Notion.Palette.tertiary)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    if let category = item.suggestedCategory {
                        Toggle(isOn: proposal.applyCategory) {
                            HStack(spacing: 6) {
                                Text("目标分类")
                                    .font(Notion.Font.caption.weight(.semibold))
                                    .foregroundStyle(Notion.Palette.secondary)
                                Text("未分类 → \(category)")
                                    .v2MonospacedMeta()
                                    .foregroundStyle(accent)
                            }
                        }
                        .disabled(item.isApplied || item.isDismissed)
                    }

                    if !item.suggestedTags.isEmpty {
                        Toggle(isOn: proposal.applyTags) {
                            HStack(spacing: 6) {
                                Text("标签提议")
                                    .font(Notion.Font.caption.weight(.semibold))
                                    .foregroundStyle(Notion.Palette.secondary)
                                Text(item.suggestedTags.map { "#\($0)" }.joined(separator: "  "))
                                    .font(Notion.Font.caption)
                                    .foregroundStyle(Notion.Palette.ink)
                                    .lineLimit(2)
                            }
                        }
                        .disabled(item.isApplied || item.isDismissed)
                    }

                    if !item.suggestedSummary.isEmpty {
                        Toggle(isOn: proposal.applySummary) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("一句话摘要")
                                    .font(Notion.Font.caption.weight(.semibold))
                                    .foregroundStyle(Notion.Palette.secondary)
                                Text(item.suggestedSummary)
                                    .font(Notion.Font.caption)
                                    .foregroundStyle(Notion.Palette.ink)
                                    .lineLimit(3)
                            }
                        }
                        .disabled(item.isApplied || item.isDismissed)
                    }

                    if !item.suggestedLinks.isEmpty {
                        Toggle(isOn: proposal.applyLinks) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("相关链接提议（\(item.suggestedLinks.count) 条，仅建关系不改正文）")
                                    .font(Notion.Font.caption.weight(.semibold))
                                    .foregroundStyle(Notion.Palette.secondary)
                                Text(item.suggestedLinks.map { $0.target.title }.joined(separator: " · "))
                                    .font(Notion.Font.caption)
                                    .foregroundStyle(Notion.Palette.ink)
                                    .lineLimit(2)
                            }
                        }
                        .disabled(item.isApplied || item.isDismissed)
                    }
                }
                #if os(macOS)
                .toggleStyle(.checkbox)
                #endif

                if !item.isApplied && !item.isDismissed {
                    Divider().overlay(Notion.Palette.hairline)
                    HStack(spacing: 10) {
                        Button("忽略") {
                            proposal.wrappedValue.isDismissed = true
                        }
                        .buttonStyle(.plain)
                        .font(Notion.Font.caption)
                        .foregroundStyle(Notion.Palette.secondary)

                        Spacer()

                        Button {
                            if SelfGrowthService.applyInboxProposal(
                                proposal.wrappedValue,
                                categories: categories,
                                existingLinks: allLinks,
                                in: context
                            ) {
                                proposal.wrappedValue.isApplied = true
                                inboxStatusMessage = "已确认应用「\(item.note.title)」的勾选提议，原文未改动。"
                            }
                        } label: {
                            Label("确认应用", systemImage: "checkmark")
                                .font(Notion.Font.caption.weight(.semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(!item.hasSelectedChange)
                    }
                }
            }
        }
        .padding(14)
        .v2GlassCard(cornerRadius: 14)
    }

    // MARK: - 2. 每日简报

    private var dailyBriefingSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("每日简报")
                            .font(Notion.Font.h2)
                            .foregroundStyle(Notion.Palette.ink)
                        Text("读取昨日笔记（\(yesterdayNotes.count) 篇）与收件箱（\(inboxNotes.count) 篇），生成一篇新简报并存入「未分类」，绝不覆盖已有笔记。")
                            .font(Notion.Font.caption)
                            .foregroundStyle(Notion.Palette.secondary)
                    }
                    Spacer(minLength: 8)
                    Button {
                        runDailyBriefing()
                    } label: {
                        HStack(spacing: 6) {
                            if isGeneratingBriefing {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "doc.text.magnifyingglass")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            Text(isGeneratingBriefing ? "生成中…" : "生成今日简报")
                                .font(Notion.Font.secondary.weight(.semibold))
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(theme.accentSolidColor(for: colorScheme))
                    .disabled(isGeneratingBriefing)
                }

                if let draft = briefingDraft, let fallback = draft.fallbackNotice {
                    subtleNoticeBanner(icon: "info.circle", text: fallback, tint: AppTheme.Semantic.partialAmber)
                }
            }
            .padding(16)
            .v2GlassCard(cornerRadius: 16, highlighted: true)

            if let draft = briefingDraft {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Text(draft.title)
                            .font(Notion.Font.h2)
                            .foregroundStyle(Notion.Palette.ink)
                        Spacer()
                        statusPill(
                            draft.provenance.monoBadge.isEmpty ? "LOCAL" : draft.provenance.monoBadge,
                            tint: theme.accentColor(for: colorScheme)
                        )
                    }

                    Text(draft.body)
                        .font(Notion.Font.secondary)
                        .foregroundStyle(Notion.Palette.ink)
                        .lineSpacing(5)
                        .textSelection(.enabled)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Notion.Palette.ink.opacity(colorScheme == .dark ? 0.04 : 0.03))
                        )

                    if !draft.referencedNotes.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("附带出处笔记（\(draft.referencedNotes.count) 篇，保存后自动建出处链接）")
                                .v2MonospacedMeta()
                                .foregroundStyle(Notion.Palette.tertiary)
                            FlowLayout(spacing: 6) {
                                ForEach(draft.referencedNotes) { ref in
                                    noteJumpControl(note: ref) {
                                        Text(ref.title.isEmpty ? "未命名笔记" : ref.title)
                                            .font(Notion.Font.caption)
                                            .foregroundStyle(theme.accentColor(for: colorScheme))
                                            .lineLimit(1)
                                            .padding(.horizontal, 9)
                                            .padding(.vertical, 4)
                                            .background(
                                                Capsule().fill(theme.accentColor(for: colorScheme).opacity(0.11))
                                            )
                                    }
                                }
                            }
                        }
                    }

                    Divider().overlay(Notion.Palette.hairline)

                    HStack(spacing: 10) {
                        if let saved = savedBriefingNote {
                            HStack(spacing: 5) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(AppTheme.Semantic.localGreen)
                                Text("已作为新笔记存入「未分类」")
                                    .font(Notion.Font.caption.weight(.medium))
                                    .foregroundStyle(Notion.Palette.secondary)
                            }
                            Spacer()
                            noteJumpControl(note: saved) {
                                Label("打开简报笔记", systemImage: "arrow.up.right.square")
                                    .font(Notion.Font.caption.weight(.semibold))
                                    .foregroundStyle(theme.accentColor(for: colorScheme))
                            }
                        } else {
                            Text("确认后新建笔记进「未分类」，不改动任何已有笔记。")
                                .font(Notion.Font.caption)
                                .foregroundStyle(Notion.Palette.tertiary)
                            Spacer()
                            Button {
                                savedBriefingNote = SelfGrowthService.saveDailyBriefing(
                                    draft,
                                    categories: categories,
                                    existingLinks: allLinks,
                                    in: context
                                )
                            } label: {
                                Label("存为未分类新笔记", systemImage: "square.and.arrow.down")
                                    .font(Notion.Font.caption.weight(.semibold))
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    }
                }
                .padding(16)
                .v2GlassCard(cornerRadius: 16)
            } else {
                emptyStateCard(
                    icon: "newspaper",
                    title: "尚未生成今日简报",
                    detail: "点击「生成今日简报」先预览内容，确认后再存入「未分类」；不会覆盖任何已有笔记。"
                )
            }
        }
    }

    // MARK: - 3. 库体检

    private var libraryHealthSection: some View {
        let allBrokenLinks = (healthReport?.brokenLinks ?? []) + externalBrokenLinks

        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("知识库体检")
                            .font(Notion.Font.h2)
                            .foregroundStyle(Notion.Palette.ink)
                        Text("只读列出孤立笔记、失效链接、重复标题与未链接提及；不自动修改，由你逐条决定如何处理。")
                            .font(Notion.Font.caption)
                            .foregroundStyle(Notion.Palette.secondary)
                    }
                    Spacer(minLength: 8)
                    Button {
                        runHealthCheck()
                    } label: {
                        Label("检查知识库", systemImage: "stethoscope")
                            .font(Notion.Font.secondary.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(theme.accentSolidColor(for: colorScheme))
                }

                if healthReport != nil {
                    HStack(spacing: 10) {
                        Button {
                            runExternalURLProbe()
                        } label: {
                            HStack(spacing: 5) {
                                if isProbingExternalLinks {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Image(systemName: "network")
                                        .font(.system(size: 11, weight: .semibold))
                                }
                                Text(isProbingExternalLinks ? "探测外链中…" : "联网检测外链可达性（可选）")
                                    .font(Notion.Font.caption.weight(.medium))
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isProbingExternalLinks)

                        Spacer()
                    }
                }

                if let healthActionNotice {
                    subtleNoticeBanner(icon: "checkmark.circle.fill", text: healthActionNotice, tint: AppTheme.Semantic.localGreen)
                }
            }
            .padding(16)
            .v2GlassCard(cornerRadius: 16, highlighted: true)

            if let report = healthReport {
                // 概览统计条
                FlowLayout(spacing: 8) {
                    statChip(label: "在库笔记", value: "\(report.activeNoteCount)")
                    statChip(label: "已建链接", value: "\(report.activeLinkCount)")
                    statChip(label: "孤立笔记", value: "\(report.orphanNotes.count)")
                    statChip(label: "失效链接", value: "\(allBrokenLinks.count)")
                    statChip(label: "重复标题", value: "\(report.duplicateTitleGroups.count) 组")
                    statChip(label: "未链接提及", value: "\(report.unlinkedMentions.count)")
                }

                // A. 孤立笔记
                healthCategoryCard(
                    icon: "circle.dotted",
                    title: "孤立笔记（无链入也无链出）",
                    count: report.orphanNotes.count,
                    emptyText: "没有孤立笔记，每篇笔记都已融入知识网络。"
                ) {
                    ForEach(report.orphanNotes.prefix(25)) { note in
                        let topSuggestion = LinkDiscoveryService.suggestedLinks(
                            for: note,
                            in: notes,
                            existingLinks: allLinks,
                            limit: 1
                        ).first
                        HStack(alignment: .center, spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                noteJumpControl(note: note) {
                                    Text(note.title.isEmpty ? "未命名笔记" : note.title)
                                        .font(Notion.Font.listTitle)
                                        .foregroundStyle(Notion.Palette.ink)
                                        .lineLimit(1)
                                }
                                if let topSuggestion {
                                    Text("可关联：\(topSuggestion.target.title)（\(topSuggestion.reason)）")
                                        .font(Notion.Font.caption)
                                        .foregroundStyle(Notion.Palette.secondary)
                                        .lineLimit(1)
                                } else {
                                    Text(note.category?.name ?? "未分类")
                                        .v2MonospacedMeta()
                                        .foregroundStyle(Notion.Palette.tertiary)
                                }
                            }
                            Spacer(minLength: 6)
                            if let topSuggestion {
                                Button("确认建链") {
                                    LinkDiscoveryService.confirmLink(
                                        from: note,
                                        to: topSuggestion.target,
                                        contextSnippet: topSuggestion.contextSnippet,
                                        in: context,
                                        existingLinks: allLinks
                                    )
                                    healthActionNotice = "已确认建立「\(note.title)」→「\(topSuggestion.target.title)」链接。"
                                    runHealthCheck()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    if report.orphanNotes.count > 25 {
                        Text("共 \(report.orphanNotes.count) 篇孤立笔记，当前展示前 25 篇。")
                            .font(Notion.Font.caption)
                            .foregroundStyle(Notion.Palette.tertiary)
                    }
                }

                // B. 失效链接
                healthCategoryCard(
                    icon: "link.badge.plus",
                    title: "失效链接（悬空关系与异常来源网址）",
                    count: allBrokenLinks.count,
                    emptyText: "未发现失效的笔记关系或格式异常的来源链接。"
                ) {
                    ForEach(allBrokenLinks) { issue in
                        HStack(alignment: .center, spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(issue.title)
                                    .font(Notion.Font.listTitle)
                                    .foregroundStyle(Notion.Palette.ink)
                                    .lineLimit(1)
                                Text(issue.detail)
                                    .font(Notion.Font.caption)
                                    .foregroundStyle(Notion.Palette.secondary)
                                    .lineLimit(2)
                            }
                            Spacer(minLength: 6)
                            if let link = issue.link {
                                Button("清理失效关系", role: .destructive) {
                                    LinkDiscoveryService.removeLink(link, in: context)
                                    healthActionNotice = "已清理失效链接关系：\(issue.title)。"
                                    runHealthCheck()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            } else if let note = issue.note {
                                noteJumpControl(note: note) {
                                    Text("打开检查")
                                        .font(Notion.Font.caption.weight(.semibold))
                                        .foregroundStyle(theme.accentColor(for: colorScheme))
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }

                // C. 重复标题
                healthCategoryCard(
                    icon: "doc.on.doc",
                    title: "重复标题",
                    count: report.duplicateTitleGroups.count,
                    emptyText: "未发现标题重复的在库笔记。"
                ) {
                    ForEach(report.duplicateTitleGroups) { group in
                        VStack(alignment: .leading, spacing: 6) {
                            Text("「\(group.displayTitle)」（\(group.notes.count) 篇）")
                                .font(Notion.Font.listTitle)
                                .foregroundStyle(Notion.Palette.ink)
                            ForEach(group.notes) { note in
                                HStack(spacing: 8) {
                                    Text(note.createdAt.formatted(.dateTime.year().month().day().hour().minute()))
                                        .v2MonospacedMeta()
                                        .foregroundStyle(Notion.Palette.tertiary)
                                    Text(note.category?.name ?? "未分类")
                                        .font(Notion.Font.caption)
                                        .foregroundStyle(Notion.Palette.secondary)
                                    Spacer()
                                    noteJumpControl(note: note) {
                                        Text("查看")
                                            .font(Notion.Font.caption.weight(.medium))
                                            .foregroundStyle(theme.accentColor(for: colorScheme))
                                    }
                                    Button("移入垃圾桶", role: .destructive) {
                                        confirmTrashDuplicate = note
                                    }
                                    .buttonStyle(.plain)
                                    .font(Notion.Font.caption)
                                    .foregroundStyle(Color.red)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }

                // D. 未链接提及
                healthCategoryCard(
                    icon: "text.magnifyingglass",
                    title: "未链接提及",
                    count: report.unlinkedMentions.count,
                    emptyText: "未发现漏链的正文提及。"
                ) {
                    ForEach(report.unlinkedMentions.prefix(30)) { mention in
                        HStack(alignment: .top, spacing: 10) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(mention.source.title) → \(mention.target.title)")
                                    .font(Notion.Font.listTitle)
                                    .foregroundStyle(Notion.Palette.ink)
                                    .lineLimit(1)
                                Text(mention.contextSentence)
                                    .font(Notion.Font.caption)
                                    .foregroundStyle(Notion.Palette.secondary)
                                    .lineLimit(2)
                            }
                            Spacer(minLength: 6)
                            Button("补建链接") {
                                LinkDiscoveryService.confirmLink(
                                    from: mention.source,
                                    to: mention.target,
                                    contextSnippet: mention.contextSentence,
                                    in: context,
                                    existingLinks: allLinks
                                )
                                healthActionNotice = "已补建「\(mention.source.title)」→「\(mention.target.title)」链接（未改动正文）。"
                                runHealthCheck()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                        .padding(.vertical, 4)
                    }
                    if report.unlinkedMentions.count > 30 {
                        Text("共 \(report.unlinkedMentions.count) 条未链接提及，当前展示前 30 条。")
                            .font(Notion.Font.caption)
                            .foregroundStyle(Notion.Palette.tertiary)
                    }
                }
            } else {
                emptyStateCard(
                    icon: "stethoscope",
                    title: "点击「检查知识库」开始体检",
                    detail: "只读扫描孤立笔记、失效链接、重复标题与未链接提及，不会自动做任何修改。"
                )
            }
        }
    }

    // MARK: - 通用子组件

    private func healthCategoryCard<Content: View>(
        icon: String,
        title: String,
        count: Int,
        emptyText: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(theme.accentColor(for: colorScheme))
                Text(title)
                    .font(Notion.Font.listTitle)
                    .foregroundStyle(Notion.Palette.ink)
                Spacer()
                statusPill("\(count)", tint: count == 0 ? AppTheme.Semantic.localGreen : AppTheme.Semantic.partialAmber)
            }
            if count == 0 {
                Text(emptyText)
                    .font(Notion.Font.caption)
                    .foregroundStyle(Notion.Palette.tertiary)
            } else {
                content()
            }
        }
        .padding(14)
        .v2GlassCard(cornerRadius: 14)
    }

    private func statChip(label: String, value: String) -> some View {
        HStack(spacing: 5) {
            Text(label)
                .font(Notion.Font.caption)
                .foregroundStyle(Notion.Palette.secondary)
            Text(value)
                .v2MonospacedMeta()
                .foregroundStyle(Notion.Palette.ink)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .v2GlassCard(cornerRadius: 10)
    }

    private func statusPill(_ text: String, tint: Color) -> some View {
        Text(text)
            .v2MonospacedMeta()
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(tint.opacity(colorScheme == .dark ? 0.16 : 0.11)))
    }

    private func subtleNoticeBanner(icon: String, text: String, tint: Color) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
            Text(text)
                .font(Notion.Font.caption)
                .foregroundStyle(Notion.Palette.secondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(tint.opacity(colorScheme == .dark ? 0.10 : 0.07))
        )
    }

    private func emptyStateCard(icon: String, title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(theme.accentColor(for: colorScheme))
                Text(title)
                    .font(Notion.Font.listTitle)
                    .foregroundStyle(Notion.Palette.ink)
            }
            Text(detail)
                .font(Notion.Font.secondary)
                .foregroundStyle(Notion.Palette.secondary)
                .lineSpacing(3)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .v2GlassCard(cornerRadius: 14)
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

    // MARK: - 动作

    private func refreshEngineLabel() {
        if let api = APIClient.configured {
            apiLabel = api.model.isEmpty ? "API 模式" : "API·\(api.model)"
        } else {
            apiLabel = "本地规则 (LOCAL)"
        }
    }

    private func runInboxTriage() {
        guard !isProposingInbox else { return }
        isProposingInbox = true
        inboxFallbackNotice = nil
        inboxStatusMessage = nil
        let snapshotNotes = notes
        let snapshotLinks = allLinks
        Task { @MainActor in
            let result = await SelfGrowthService.proposeInboxTriage(
                notes: snapshotNotes,
                existingLinks: snapshotLinks
            )
            inboxProposals = result.proposals
            inboxFallbackNotice = result.fallbackNotice
            if !result.usedAPI && result.fallbackNotice == nil && APIClient.configured == nil {
                inboxFallbackNotice = "当前未配置 API Key，已使用本地规则（LOCAL）生成提议；勾选并确认后才会应用。"
            }
            isProposingInbox = false
        }
    }

    private func applyAllSelectedInboxProposals() {
        var appliedCount = 0
        for idx in inboxProposals.indices {
            if SelfGrowthService.applyInboxProposal(
                inboxProposals[idx],
                categories: categories,
                existingLinks: allLinks,
                in: context
            ) {
                inboxProposals[idx].isApplied = true
                appliedCount += 1
            }
        }
        if appliedCount > 0 {
            inboxStatusMessage = "已确认应用 \(appliedCount) 条收件箱提议（未改动任何正文与标题）。"
        }
    }

    private func runDailyBriefing() {
        guard !isGeneratingBriefing else { return }
        isGeneratingBriefing = true
        savedBriefingNote = nil
        let snapshotNotes = notes
        Task { @MainActor in
            let draft = await SelfGrowthService.generateDailyBriefingDraft(notes: snapshotNotes)
            briefingDraft = draft
            isGeneratingBriefing = false
        }
    }

    private func runHealthCheck() {
        healthReport = SelfGrowthService.runLibraryHealthCheck(notes: notes, links: allLinks)
    }

    private func runExternalURLProbe() {
        guard !isProbingExternalLinks else { return }
        isProbingExternalLinks = true
        let snapshotNotes = notes
        Task { @MainActor in
            let probed = await SelfGrowthService.probeExternalSourceURLs(in: snapshotNotes)
            externalBrokenLinks = probed
            healthActionNotice = probed.isEmpty
                ? "已在线探测外链，未发现 HTTP 404/410 或无法连接的失效来源链接。"
                : "在线探测发现 \(probed.count) 条外链异常，请按需打开对应笔记核对。"
            isProbingExternalLinks = false
        }
    }
}
