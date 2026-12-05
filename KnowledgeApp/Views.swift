import SwiftUI
import SwiftData
#if os(macOS)
import AppKit
#endif

// 注：Notion 浅色 token、V2 深色 token 及十六进制色扩展已统一收口至 DesignSystem.swift。

struct LibraryView: View {
    @Query private var notes: [Note]
    @Environment(\.modelContext) private var context
    @Environment(\.colorScheme) private var colorScheme
    @Environment(ThemeStore.self) private var theme
    @State private var search = ""
    @State private var categoryName: String?
    @State private var tag: String?
    @State private var source: String?
    @State private var favoritesOnly = false
    @State private var importing = false
    @State private var settings = false
    @State private var selectedNoteID: UUID?
    @State private var sidebarSelection: String? = "all"
    @State private var showingTrash = false
    @State private var showingGraph = false
    @State private var showingAsk = false
    @State private var showingFactCheck = false
    @State private var showingSelfGrowth = false

    private var isProMember: Bool { ProEntitlementStore.shared.isPro }
    // 剪贴板感知条（检测到未入库的新链接时提示一键收录）。
    @State private var clipboardURL: URL?
    @State private var dismissedClipboardCanonical: String?
    // 待清空的分类名（点右键「删除该分类下全部笔记」后弹确认框）。
    @State private var clearCategory: String?
    @State private var confirmEmptyTrash = false
    @State private var dropTargeted = false
    @State private var suggestionEpoch = 0
    // 2026-11-17：取消搜索后列表偶发不刷新（搜空了点取消，列表还停在「没有匹配的笔记」）。
    // 搜索词从非空变回空时强制重建一次列表，丢掉陈旧的列表状态。
    @State private var listEpoch = 0
    @Environment(CaptureController.self) private var capture
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 垃圾桶之外的笔记：列表、计数、提议、「那天的笔记」都只看这些。
    private var activeNotes: [Note] { notes.filter { !$0.isTrashed } }

    private var trashNotes: [Note] {
        notes.filter { $0.isTrashed }.sorted {
            let a = $0.trashedAt ?? $0.updatedAt, b = $1.trashedAt ?? $1.updatedAt
            if a != b { return a > b }
            return $0.id.uuidString < $1.id.uuidString
        }
    }

    /// 垃圾桶里也支持搜索（侧栏搜索框在垃圾桶模式下筛垃圾桶）。
    private var searchedTrashNotes: [Note] {
        trashNotes.filter { note in
            search.isEmpty || note.title.localizedCaseInsensitiveContains(search) ||
            note.body.localizedCaseInsensitiveContains(search) ||
            note.tags.contains { $0.localizedCaseInsensitiveContains(search) }
        }
    }

    private var filteredNotes: [Note] {
        notes.filter { note in
            !note.isTrashed &&
            (categoryName == nil || note.category?.name == categoryName) &&
            (tag.map { note.tags.contains($0) } ?? true) &&
            (source == nil || note.sourceName == source) &&
            (!favoritesOnly || note.favorite) &&
            (search.isEmpty || note.title.localizedCaseInsensitiveContains(search) ||
             note.body.localizedCaseInsensitiveContains(search) ||
             note.tags.contains { $0.localizedCaseInsensitiveContains(search) })
        }.sorted {
            if $0.pinned != $1.pinned { return $0.pinned }
            if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
            return $0.id.uuidString < $1.id.uuidString
        }
    }

    private var noFilters: Bool {
        search.isEmpty && categoryName == nil && tag == nil && source == nil && !favoritesOnly
    }

    /// 分类提议（一次一条）：suggestionEpoch 只用来在确认 / 关掉后强制重算一次。
    private var categorySuggestion: CategorySuggestion? {
        let _ = suggestionEpoch
        return SuggestionService.suggestion(notes: activeNotes)
    }

    var body: some View {
        #if os(macOS)
        macBody
        #else
        phoneBody
        #endif
    }

    // MARK: Mac — sidebar / list / detail, per visual spec V1 §6
    #if os(macOS)
    /// 某分类下在库笔记的条数（不含垃圾桶）：侧栏、右键菜单、确认框三处共用，
    /// 抽成函数免得同一条 filter 闭包在侧栏表达式里写三遍、把类型检查拖超时。
    private func categoryCount(_ name: String) -> Int {
        activeNotes.filter { ($0.category?.name ?? "未分类") == name }.count
    }

    /// 侧栏单独抽出来：macBody 整段太大，编译器会报 type-check 超时。
    private var sidebarView: some View {
        List(selection: $sidebarSelection) {
            Section(header: Text("智能视图").font(Notion.Font.sectionLabel).foregroundStyle(Notion.Palette.tertiary)) {
                SidebarCategoryRow(name: "全部笔记", icon: "books.vertical", count: activeNotes.count).tag("all")
                SidebarCategoryRow(name: "收藏", icon: "star", count: activeNotes.filter { $0.favorite }.count).tag("fav")
                SidebarCategoryRow(name: "问知识库", icon: "sparkles",
                                   count: activeNotes.count, badgeText: "问答").tag("ask")
                SidebarCategoryRow(name: "自生长", icon: "leaf.arrow.triangle.circlepath",
                                   count: categoryCount("未分类"), badgeText: "生长").tag("growth")
                if isProMember {
                    SidebarCategoryRow(name: "核实真假", icon: "checkmark.shield",
                                       count: 0, badgeText: "核查").tag("factcheck")
                }
                SidebarCategoryRow(name: "神经知识星图", icon: "point.3.connected.trianglepath.dotted",
                                   count: activeNotes.count, badgeText: "星图").tag("graph")
                SidebarCategoryRow(name: "垃圾桶", icon: "trash", count: trashNotes.count).tag("trash")
            }
            Section(header: Text("11 个分类").font(Notion.Font.sectionLabel).foregroundStyle(Notion.Palette.tertiary)) {
                ForEach(Category.usedNames(notes: notes), id: \.self) { name in
                    SidebarCategoryRow(name: name, icon: CategoryVisual.icon(for: name),
                                       count: categoryCount(name), locked: name == "未分类")
                        .tag("cat:" + name)
                        .contextMenu {
                            // 未分类也算一个分类，照样能一键清空；0 条时不给入口。
                            if categoryCount(name) > 0 {
                                Button("删除该分类下全部笔记", systemImage: "trash", role: .destructive) {
                                    clearCategory = name
                                }
                            }
                        }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Notion.Palette.sidebarBackground)
        .onChange(of: sidebarSelection) { _, value in
            showingAsk = value == "ask"
            showingSelfGrowth = value == "growth"
            showingFactCheck = value == "factcheck" && isProMember
            showingGraph = value == "graph"
            showingTrash = value == "trash"
            favoritesOnly = value == "fav"
            if let value, value.hasPrefix("cat:") { categoryName = String(value.dropFirst(4)) }
            else { categoryName = nil }
            if showingTrash { selectedNoteID = nil }
        }
        .onChange(of: isProMember) { _, pro in
            if !pro && showingFactCheck {
                showingFactCheck = false
                if sidebarSelection == "factcheck" { sidebarSelection = "all" }
            }
        }
        // 分类一键清空确认：只进垃圾桶，不直接删；分类本身保留。
        .alert("将「\(clearCategory ?? "")」的笔记移到垃圾桶？", isPresented: Binding(
            get: { clearCategory != nil },
            set: { if !$0 { clearCategory = nil } }
        )) {
            Button("移到垃圾桶", role: .destructive) {
                if let name = clearCategory { trashCategory(name) }
                clearCategory = nil
            }
            Button("取消", role: .cancel) { clearCategory = nil }
        } message: {
            Text("共 \(categoryCount(clearCategory ?? "")) 条笔记会进入垃圾桶，\(TrashService.retentionText)，期间可以在垃圾桶里恢复。分类本身会保留。")
        }
    }

    private var macBody: some View {
        NavigationSplitView {
            sidebarView
                .navigationSplitViewColumnWidth(min: 184, ideal: 204, max: 250)
        } content: {
            macContent
                .navigationSplitViewColumnWidth(min: 332, ideal: 356, max: 440)
        } detail: {
            macDetailPane
                .navigationSplitViewColumnWidth(min: 300, ideal: 338)
        }
        .onAppear {
            capture.selectedNoteID = selectedNoteID
            refreshClipboardCandidate()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshClipboardCandidate()
        }
        .onChange(of: notes.count) { _, _ in refreshClipboardCandidate() }
        .onChange(of: selectedNoteID) { _, id in
            capture.selectedNoteID = id
            if id != nil {
                if showingGraph { showingGraph = false }
                if showingAsk { showingAsk = false }
                if showingSelfGrowth { showingSelfGrowth = false }
                if showingFactCheck { showingFactCheck = false }
                if sidebarSelection == "ask" || sidebarSelection == "graph" || sidebarSelection == "factcheck" || sidebarSelection == "growth" {
                    sidebarSelection = "all"
                }
            }
        }
        .onChange(of: capture.selectedNoteID) { _, id in
            if id != selectedNoteID { selectedNoteID = id }
        }
        .onDrop(of: [.url, .fileURL, .pdf, .plainText, .utf8PlainText], isTargeted: $dropTargeted) { providers in
            capture.handleDrop(providers: providers)
        }
        .onChange(of: capture.wantsImportSheet) { _, want in
            // 粘贴框已常驻列表栏顶部，不再弹面板；待填内容由 ImportView 接走，这里只复位
            if want { capture.wantsImportSheet = false }
        }
        .alert(
            "导入 PDF 文档",
            isPresented: Binding(
                get: { capture.isShowingPDFConfirmation },
                set: { isPresented in
                    if !isPresented { capture.dismissPDFConfirmationSheet() }
                }
            ),
            presenting: capture.pendingPDFConfirmation
        ) { pending in
            Button(pending.hasConfiguredAPI && pending.inspection.needsLongDocConfirm ? "确认并分段提炼" : "继续导入") {
                Task { @MainActor in
                    await capture.confirmPendingPDFImport(pending, allowAPI: true)
                }
            }
            if pending.hasConfiguredAPI && pending.inspection.needsLongDocConfirm {
                Button("仅用本地规则提炼") {
                    Task { @MainActor in
                        await capture.confirmPendingPDFImport(pending, allowAPI: false)
                    }
                }
            }
            Button("取消", role: .cancel) {
                capture.cancelPendingPDFImport(pending)
            }
        } message: { pending in
            Text(pending.message)
        }
        .alert("收录", isPresented: Binding(
            get: { capture.lastMessage != nil },
            set: { if !$0 { capture.lastMessage = nil } }
        )) {
            Button("好") { capture.lastMessage = nil }
        } message: {
            Text(capture.lastMessage ?? "")
        }
    }

    @ViewBuilder
    private var macDetailPane: some View {
        if showingFactCheck && isProMember {
            FactCheckView()
        } else if showingSelfGrowth {
            SelfGrowthWorkspaceView(onSelectNote: { id in
                selectedNoteID = id
                showingSelfGrowth = false
                showingAsk = false
                showingFactCheck = false
                showingGraph = false
                if sidebarSelection == "ask" || sidebarSelection == "graph" || sidebarSelection == "factcheck" || sidebarSelection == "growth" || sidebarSelection == "trash" {
                    sidebarSelection = "all"
                }
            })
        } else if showingAsk {
            AskLibraryView(onSelectNote: { id in
                selectedNoteID = id
                showingAsk = false
                showingSelfGrowth = false
                showingFactCheck = false
                showingGraph = false
                if sidebarSelection == "ask" || sidebarSelection == "graph" || sidebarSelection == "factcheck" || sidebarSelection == "growth" || sidebarSelection == "trash" {
                    sidebarSelection = "all"
                }
            })
        } else if showingGraph {
            KnowledgeGraphView(
                notes: activeNotes,
                onSelectNote: { id in
                    selectedNoteID = id
                    showingGraph = false
                    showingAsk = false
                    if sidebarSelection == "graph" || sidebarSelection == "ask" { sidebarSelection = "all" }
                },
                onFilterCategory: { name in
                    sidebarSelection = "cat:" + name
                    showingGraph = false
                    showingAsk = false
                },
                onFilterSource: { domain in
                    source = domain
                    showingGraph = false
                    showingAsk = false
                    sidebarSelection = "all"
                }
            )
        } else if let id = selectedNoteID, let note = notes.first(where: { $0.id == id }) {
            NavigationStack { NoteDetailView(note: note) }
        } else {
            TodayOverviewView(
                notes: activeNotes,
                dateText: rowDate,
                onSelectNote: { id in
                    selectedNoteID = id
                    showingAsk = false
                    showingGraph = false
                    if sidebarSelection == "ask" || sidebarSelection == "graph" || sidebarSelection == "trash" {
                        sidebarSelection = "all"
                    }
                }
            )
        }
    }

    private var macContent: some View {
        VStack(spacing: 0) {
            if showingTrash {
                // 垃圾桶栏：提示保留期 + 列表 + 清空垃圾桶（彻底删除前再提醒一次）。
                HStack {
                    Text("垃圾桶里的笔记\(TrashService.retentionText)。")
                        .font(Notion.Font.secondary)
                        .foregroundStyle(Notion.Palette.secondary)
                    Spacer()
                    Button("清空垃圾桶", role: .destructive) { confirmEmptyTrash = true }
                        .disabled(trashNotes.isEmpty)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                TrashNotesList(notes: searchedTrashNotes)
                    .overlay {
                        if searchedTrashNotes.isEmpty {
                            ContentUnavailableView("垃圾桶是空的", systemImage: "trash")
                        }
                    }
            } else {
                ImportView()
                if let url = clipboardURL {
                    ClipboardDetectBar(
                        url: url,
                        onCapture: {
                            let target = url
                            dismissedClipboardCanonical = ImportService.canonicalURL(target.absoluteString)
                            clipboardURL = nil
                            Task { await capture.captureURL(target) }
                        },
                        onDismiss: {
                            dismissedClipboardCanonical = ImportService.canonicalURL(url.absoluteString)
                            clipboardURL = nil
                        }
                    )
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
                    .transition(reduceMotion ? .identity : .opacity.combined(with: .move(edge: .top)))
                }
                if let duplicateID = capture.duplicateNoteID, capture.duplicateText != nil {
                    DuplicateLinkPrompt(
                        isRefetching: capture.isRefetchingDuplicate,
                        onRefetch: { Task { await capture.refetchDuplicate() } },
                        onSaveNew: { Task { await capture.saveDuplicateAsNew() } },
                        onView: {
                            selectedNoteID = duplicateID
                            showingAsk = false
                            showingGraph = false
                            if sidebarSelection == "ask" || sidebarSelection == "graph" {
                                sidebarSelection = "all"
                            }
                            capture.clearDuplicate()
                        },
                        onDismiss: { capture.clearDuplicate() }
                    )
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
                }
                if noFilters, let suggestion = categorySuggestion {
                    SuggestionBannerView(suggestion: suggestion) {
                        SuggestionService.confirm(suggestion, notes: activeNotes, context: context)
                        suggestionEpoch += 1
                    } onDismiss: {
                        SuggestionService.dismiss(suggestion)
                        suggestionEpoch += 1
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 6)
                }
                if capture.isImportingPDF, let label = capture.importingPDFLabel {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.mini)
                        Text(label)
                            .font(Notion.Font.caption.weight(.medium))
                            .foregroundStyle(Notion.Palette.ink)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .v2GlassCard(cornerRadius: 10, highlighted: true)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
                    .transition(reduceMotion ? .identity : .opacity)
                } else if let notice = capture.notice {
                    SavedFootnote(
                        text: notice,
                        showUndo: capture.undoNoteID != nil,
                        onUndo: { capture.undoLast() }
                    )
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
                    .transition(reduceMotion ? .identity : .opacity)
                    .task(id: notice) {
                        try? await Task.sleep(for: .seconds(3.5))
                        dismissCaptureNotice()
                    }
                }
                if tag != nil || source != nil {
                    activeFilterStrip
                        .padding(.horizontal, 14)
                        .padding(.bottom, 6)
                }
                macNoteList
                    .id(listEpoch)
                    .overlay {
                        if filteredNotes.isEmpty {
                            ContentUnavailableView(search.isEmpty ? "暂无笔记" : "没有匹配的笔记",
                                                   systemImage: search.isEmpty ? "books.vertical" : "magnifyingglass")
                        }
                    }
                    .animation(reduceMotion ? nil : .default, value: filteredNotes.first?.id)
            }
        }
        .background { AmbientBackgroundView() }
        .onChange(of: search) { old, new in
            if !old.isEmpty && new.isEmpty { listEpoch += 1 }
        }
        .animation(reduceMotion ? nil : .default, value: capture.notice)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: clipboardURL)
        .navigationTitle(sidebarTitle)
        .searchable(text: $search, placement: .sidebar, prompt: "搜索标题、正文、标签")
        .toolbar {
            ToolbarItemGroup {
                LocalPrivacyPill()
                Button {
                    showingGraph.toggle()
                    if showingGraph {
                        showingAsk = false
                        showingSelfGrowth = false
                        showingFactCheck = false
                        sidebarSelection = "graph"
                    } else if sidebarSelection == "graph" {
                        sidebarSelection = "all"
                    }
                } label: {
                    Label("星图", systemImage: "point.3.connected.trianglepath.dotted")
                }
                .appGlassButtonStyle()
                .help("切换神经知识星图")
                Button {
                    showingAsk.toggle()
                    if showingAsk {
                        showingGraph = false
                        showingSelfGrowth = false
                        showingFactCheck = false
                        sidebarSelection = "ask"
                    } else if sidebarSelection == "ask" {
                        sidebarSelection = "all"
                    }
                } label: {
                    Label("问答", systemImage: "sparkles")
                }
                .appGlassButtonStyle()
                .help("打开问知识库（严格按本地笔记溯源作答）")
                Button {
                    showingSelfGrowth.toggle()
                    if showingSelfGrowth {
                        showingAsk = false
                        showingGraph = false
                        showingFactCheck = false
                        sidebarSelection = "growth"
                    } else if sidebarSelection == "growth" {
                        sidebarSelection = "all"
                    }
                } label: {
                    Label("自生长", systemImage: "leaf.arrow.triangle.circlepath")
                }
                .appGlassButtonStyle()
                .help("打开自生长工作台（收件箱整理、每日简报、库体检）")
                if isProMember {
                    Button {
                        showingFactCheck.toggle()
                        if showingFactCheck {
                            showingAsk = false
                            showingSelfGrowth = false
                            showingGraph = false
                            sidebarSelection = "factcheck"
                        } else if sidebarSelection == "factcheck" {
                            sidebarSelection = "all"
                        }
                    } label: {
                        Label("核实", systemImage: "checkmark.shield")
                    }
                    .appGlassButtonStyle()
                    .help("联网核实新闻或文章真假")
                }
                filterMenu
            }
        }
        .alert("清空垃圾桶？", isPresented: $confirmEmptyTrash) {
            Button("彻底删除", role: .destructive) { emptyTrash() }
            Button("取消", role: .cancel) { }
        } message: {
            Text("共 \(trashNotes.count) 条，真的就没有了，找不回来了。")
        }
    }

    private var activeFilterStrip: some View {
        HStack(spacing: 6) {
            Image(systemName: "line.3.horizontal.decrease.circle.fill")
                .font(.caption)
                .foregroundStyle(theme.accentColor(for: colorScheme))
            if let tag {
                Text("#\(tag)").v2MonospacedMeta().foregroundStyle(Notion.Palette.ink)
            }
            if let source {
                Text(source.isEmpty ? "无来源" : source).v2MonospacedMeta().foregroundStyle(Notion.Palette.ink)
            }
            Spacer()
            Button("清除筛选") {
                tag = nil
                source = nil
            }
            .buttonStyle(.plain)
            .font(Notion.Font.caption)
            .foregroundStyle(theme.accentColor(for: colorScheme))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .v2GlassCard(cornerRadius: 10)
    }

    private var macNoteList: some View {
        List(selection: $selectedNoteID) {
            if noFilters {
                TimelineView(.periodic(from: .now, by: 60)) { timeline in
                    let items = dailyItems(now: timeline.date)
                    if !items.isEmpty {
                        Section(header: Text("那天的笔记").font(Notion.Font.sectionLabel).foregroundStyle(Notion.Palette.tertiary)) {
                            ForEach(items, id: \.note.id) { item in
                                dailySlot(item.label, note: item.note)
                                    .listRowBackground(Color.clear)
                                    .listRowSeparator(.hidden)
                                    .listRowInsets(EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12))
                            }
                        }
                    }
                }
            }
            Section(header: Text("笔记").font(Notion.Font.sectionLabel).foregroundStyle(Notion.Palette.tertiary)) {
                ForEach(filteredNotes) { note in macRow(note) }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .onPasteCommand(of: [.url, .plainText, .utf8PlainText]) { providers in
            // 自动保存开着直接存；关着进粘贴框待确认（由 ImportView 接 pendingInput）
            _ = capture.handleDrop(providers: providers)
        }
    }

    private func macRow(_ note: Note) -> some View {
        MacNoteCardRow(
            note: note,
            search: search,
            dateText: rowDate(note.createdAt),
            isSelected: selectedNoteID == note.id
        )
        .tag(note.id)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8))
        .contextMenu {
            Button(note.pinned ? "取消置顶" : "置顶", systemImage: note.pinned ? "pin.slash" : "pin") { note.pinned.toggle() }
            Button(note.favorite ? "取消收藏" : "收藏", systemImage: note.favorite ? "star.slash" : "star") { note.favorite.toggle() }
            Divider()
            Button("删除", systemImage: "trash", role: .destructive) { trashNote(note) }
        }
    }

    private func refreshClipboardCandidate() {
        guard let raw = CaptureService.clipboardText()?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = CaptureService.httpURL(from: raw) else {
            clipboardURL = nil
            return
        }
        let key = ImportService.canonicalURL(url.absoluteString)
        if dismissedClipboardCanonical == key {
            clipboardURL = nil
            return
        }
        let exists = activeNotes.contains { ImportService.canonicalURL($0.sourceURL) == key }
        clipboardURL = exists ? nil : url
    }

    private var sidebarTitle: String {
        if showingFactCheck && isProMember { return "核实真假" }
        if showingSelfGrowth { return "自生长" }
        if showingAsk { return "问知识库" }
        if showingGraph { return "神经知识星图" }
        if showingTrash { return "垃圾桶" }
        if favoritesOnly { return "收藏" }
        return categoryName ?? "资料库"
    }

    private var filterMenu: some View {
        Menu {
            Picker("标签", selection: $tag) {
                Text("全部标签").tag(nil as String?)
                ForEach(Array(Set(activeNotes.flatMap(\.tags))).sorted(), id: \.self) { Text($0).tag(Optional($0)) }
            }
            Picker("来源", selection: $source) {
                Text("全部来源").tag(nil as String?)
                ForEach(Array(Set(activeNotes.map(\.sourceName))).sorted(), id: \.self) {
                    Text($0.isEmpty ? "无来源" : $0).tag(Optional($0))
                }
            }
        } label: {
            Label("筛选", systemImage: (tag != nil || source != nil)
                  ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
        .help("按标签或来源筛选")
        .appGlassButtonStyle()
    }

    /// 单条删除现在是「移到垃圾桶」，不是直接删（2026-11-18 第六轮）。
    private func trashNote(_ note: Note) {
        if selectedNoteID == note.id { selectedNoteID = nil }
        TrashService.trash(note)
        try? context.save()
    }

    /// 分类一键清空：该分类下全部笔记进垃圾桶，分类本身保留。
    private func trashCategory(_ name: String) {
        for note in activeNotes where (note.category?.name ?? "未分类") == name {
            TrashService.trash(note)
        }
        try? context.save()
    }

    /// 清空垃圾桶：彻底删除，删前调用处已提醒「真的就没有了，找不回来了」。
    private func emptyTrash() {
        for note in trashNotes { context.delete(note) }
        try? context.save()
    }

    private func dismissCaptureNotice() {
        if reduceMotion {
            capture.notice = nil
            capture.undoNoteID = nil
        } else {
            withAnimation(.easeOut) {
                capture.notice = nil
                capture.undoNoteID = nil
            }
        }
    }
    #endif

    // MARK: iPhone / iPad — unchanged structure (陈舟 owns this shell)
    private var phoneBody: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        chip("全部", selected: categoryName == nil) { categoryName = nil }
                        ForEach(Category.usedNames(notes: notes), id: \.self) { name in
                            chip(name, selected: categoryName == name) { categoryName = name }
                        }
                    }.padding(.horizontal).padding(.vertical, 8)
                }
                List {
                    if noFilters {
                        TimelineView(.periodic(from: .now, by: 60)) { timeline in
                            let items = dailyItems(now: timeline.date)
                            if !items.isEmpty {
                                Section(header: Text("那天的笔记").font(Notion.Font.sectionLabel).foregroundStyle(Notion.Palette.tertiary)) {
                                    ForEach(items, id: \.note.id) { item in
                                        dailySlot(item.label, note: item.note)
                                    }
                                }
                            }
                        }
                    }
                    Section(header: Text("笔记").font(Notion.Font.sectionLabel).foregroundStyle(Notion.Palette.tertiary)) {
                        ForEach(filteredNotes) { note in
                            NavigationLink { NoteDetailView(note: note) } label: { noteRow(note) }
                        }
                        .onDelete { offsets in
                            let items = offsets.map { filteredNotes[$0] }
                            for item in items { TrashService.trash(item) }
                            try? context.save()
                        }
                    }
                }
                .overlay {
                    if filteredNotes.isEmpty {
                        ContentUnavailableView("暂无笔记", systemImage: "square.stack")
                    }
                }
            }
            .navigationTitle("库")
            .searchable(text: $search, prompt: "搜索标题、正文、标签")
            .toolbar {
                ToolbarItem { NavigationLink("问答") { AskLibraryView() } }
                ToolbarItem { Button("收录", systemImage: "plus") { importing = true } }
                ToolbarItem { Button("设置", systemImage: "gearshape") { settings = true } }
            }
            .sheet(isPresented: $importing) { ImportView() }
            .sheet(isPresented: $settings) { SettingsView() }
        }
    }

    // 列表行（2026-11-23 Notion 式改版）：一行只有标题 + 日期，下面一行小字摘要；
    // 分类、标签不再铺在行里（点进详情才看），也不再放缩略图。
    private func noteRow(_ note: Note) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if note.pinned {
                        Image(systemName: "pin.fill").font(.caption).foregroundStyle(Notion.Palette.secondary)
                            .accessibilityLabel("已置顶")
                    }
                    Text(LibraryTools.highlighted(note.title, query: search))
                        .font(Notion.Font.listTitle)
                        .foregroundStyle(Notion.Palette.ink)
                        .lineLimit(2)
                    if note.favorite {
                        Image(systemName: "star.fill").font(.caption).foregroundStyle(Notion.Palette.secondary)
                            .accessibilityLabel("已收藏")
                    }
                    Spacer(minLength: 8)
                    Text(rowDate(note.createdAt))
                        .font(Notion.Font.secondary).foregroundStyle(Notion.Palette.tertiary)
                }
                let snippet = LibraryTools.snippet(note.body, query: search)
                if !snippet.isEmpty {
                    Text(LibraryTools.highlighted(snippet, query: search))
                        .font(Notion.Font.secondary).foregroundStyle(Notion.Palette.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
        }
        .padding(.vertical, 8)
    }

    private struct DailyItem {
        let label: String
        let note: Note
    }

    private func dailyItems(now: Date) -> [DailyItem] {
        var items: [DailyItem] = []
        if let note = LibraryTools.dailyPick(notes: activeNotes, days: 4...10, target: 7, now: now) {
            items.append(DailyItem(label: "约一周前", note: note))
        }
        if let note = LibraryTools.dailyPick(notes: activeNotes, days: 25...35, target: 30, now: now) {
            items.append(DailyItem(label: "约一个月前", note: note))
        }
        return items
    }

    // 列表行日期：今年的只写月日（11月18日），往年的才带年，避免窄栏里折两行。
    private func rowDate(_ date: Date) -> String {
        if Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year) {
            return date.formatted(.dateTime.month().day())
        }
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    @ViewBuilder
    private func dailySlot(_ label: String, note: Note) -> some View {
        #if os(macOS)
        Button {
            selectedNoteID = note.id
            if showingGraph { showingGraph = false }
            if showingAsk { showingAsk = false }
            if sidebarSelection == "ask" || sidebarSelection == "graph" { sidebarSelection = "all" }
        } label: {
            DailyMemoryCard(label: label, title: note.title)
        }
        .buttonStyle(.plain)
        #else
        NavigationLink { NoteDetailView(note: note) } label: {
            DailyMemoryCard(label: label, title: note.title)
        }
        #endif
    }

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(Notion.Font.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .appGlassCapsule(tint: selected ? Notion.Palette.accent.opacity(0.45) : nil)
                .foregroundStyle(selected ? Color.white : Notion.Palette.ink)
        }
        .buttonStyle(.plain)
    }
}

/// 剪贴板感知条（三处允许流光之一）：检测到未入库的新 URL 时滑出，支持一键收录或忽略。
struct ClipboardDetectBar: View {
    let url: URL
    var onCapture: () -> Void
    var onDismiss: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(ThemeStore.self) private var theme

    private var shortDisplay: String {
        let host = (url.host ?? "").replacingOccurrences(of: "www.", with: "")
        let path = url.path == "/" ? "" : url.path
        let combined = host + path
        return combined.count > 34 ? String(combined.prefix(34)) + "…" : combined
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "link")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(theme.accentColor(for: colorScheme))
            VStack(alignment: .leading, spacing: 1) {
                Text("检测到剪贴板链接")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Notion.Palette.secondary)
                Text(shortDisplay)
                    .v2MonospacedMeta()
                    .foregroundStyle(Notion.Palette.ink)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            Button("收录", action: onCapture)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Notion.Palette.tertiary)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("忽略剪贴板链接")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .v2NeuralPod(cornerRadius: 13)
    }
}

/// 「那天的笔记」回忆卡（时间窗严格沿用 4–10 天 / 25–35 天）。
struct DailyMemoryCard: View {
    let label: String
    let title: String
    @Environment(\.colorScheme) private var colorScheme
    @Environment(ThemeStore.self) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: "sparkles")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(colorScheme == .dark ? Color(hex: theme.darkAccentStyle.secondaryHex) : theme.accentColor(for: colorScheme))
                Text("那天的笔记 · \(label)")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(colorScheme == .dark ? Color(hex: theme.darkAccentStyle.secondaryHex) : theme.accentColor(for: colorScheme))
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Notion.Palette.tertiary)
            }
            Text(title)
                .font(Notion.Font.listTitle)
                .foregroundStyle(Notion.Palette.ink)
                .lineLimit(2)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .v2GlassCard(cornerRadius: 14, highlighted: false)
    }
}

/// Mac 中栏笔记卡片（V2 深空玻璃分层 / 浅色纯净文档卡，保留置顶、搜索高亮、状态诚实标注）。
struct MacNoteCardRow: View {
    let note: Note
    let search: String
    let dateText: String
    let isSelected: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(ThemeStore.self) private var theme

    private var displayDomain: String {
        let raw = note.sourceName.isEmpty ? (LocalOrganizer.domain(note.sourceURL) ?? "") : note.sourceName
        return raw.hasPrefix("www.") ? String(raw.dropFirst(4)) : raw
    }

    private var visibleTags: [String] {
        note.tags.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// 估算等宽小字文本的最小可读宽度上限，保证短词不撑出多余空白、长词窄屏时也保留清晰可读字符。
    private func estimatedMonoMinWidth(_ text: String, cap: CGFloat) -> CGFloat {
        var total: CGFloat = 0
        for ch in text {
            total += ch.isASCII ? 5.8 : 10.0
        }
        return min(total, cap)
    }

    @ViewBuilder
    private func tagStrip(shownCount: Int, accent: Color, allowTruncateSingle: Bool) -> some View {
        let shown = Array(visibleTags.prefix(shownCount))
        let overflow = max(0, visibleTags.count - shown.count)
        HStack(spacing: 5) {
            ForEach(shown, id: \.self) { tag in
                Group {
                    if allowTruncateSingle {
                        Text("#\(tag)")
                            .lineLimit(1)
                            .truncationMode(.tail)
                    } else {
                        Text("#\(tag)")
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(Notion.Palette.secondary)
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(colorScheme == .dark ? Color.white.opacity(0.06) : Notion.Palette.ink.opacity(0.05))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Notion.Palette.hairline, lineWidth: 0.6)
                )
            }
            if overflow > 0 {
                Text("+\(overflow)")
                    .v2MonospacedMeta()
                    .foregroundStyle(accent)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(2)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(accent.opacity(colorScheme == .dark ? 0.14 : 0.10))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(accent.opacity(0.28), lineWidth: 0.6)
                    )
            }
        }
    }

    var body: some View {
        let accent = theme.accentColor(for: colorScheme)
        let categoryName = note.category?.name ?? "未分类"

        VStack(alignment: .leading, spacing: 6) {
            // 首行：置顶标 + 单行截断标题 + 收藏星标 + 横排日期（不折两行、不竖排）
            HStack(alignment: .center, spacing: 6) {
                if note.pinned {
                    HStack(spacing: 2) {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9, weight: .semibold))
                        Text("置顶")
                            .font(.system(size: 10, weight: .semibold))
                            .lineLimit(1)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(2)
                    .foregroundStyle(accent)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(accent.opacity(colorScheme == .dark ? 0.16 : 0.12), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
                Text(LibraryTools.highlighted(note.title, query: search))
                    .font(Notion.Font.listTitle)
                    .foregroundStyle(Notion.Palette.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(0)
                Spacer(minLength: 6)
                if note.favorite {
                    Image(systemName: "star.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(AppTheme.Semantic.partialAmber)
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(2)
                        .accessibilityLabel("已收藏")
                }
                Text(dateText)
                    .v2MonospacedMeta()
                    .foregroundStyle(Notion.Palette.tertiary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(3)
            }

            let excerptSource = search.isEmpty
                ? NoteTextQuality.cardPreview(for: note)
                : LibraryTools.snippet(note.body, query: search)
            if !excerptSource.isEmpty {
                Text(LibraryTools.highlighted(excerptSource, query: search))
                    .font(Notion.Font.secondary)
                    .foregroundStyle(Notion.Palette.secondary)
                    .lineLimit(2)
                    .truncationMode(.tail)
            }

            // 标签行：严格单行、最多 3 个，窄窗口下按实际宽度自动退为 2 个或 1 个 +「+N」，绝不压成纯「…」
            if !visibleTags.isEmpty {
                ViewThatFits(in: .horizontal) {
                    if visibleTags.count >= 3 {
                        tagStrip(shownCount: 3, accent: accent, allowTruncateSingle: false)
                    }
                    if visibleTags.count >= 2 {
                        tagStrip(shownCount: 2, accent: accent, allowTruncateSingle: false)
                    }
                    tagStrip(shownCount: 1, accent: accent, allowTruncateSingle: false)
                    tagStrip(shownCount: 1, accent: accent, allowTruncateSingle: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            // 底行：域名（中间省略且保留最小可读宽，绝不零宽消失）+ 分类 + 状态胶囊
            HStack(spacing: 4) {
                if !displayDomain.isEmpty {
                    Circle()
                        .fill(accent.opacity(0.75))
                        .frame(width: 4.5, height: 4.5)
                        .fixedSize()
                        .layoutPriority(3)
                    Text(displayDomain)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(minWidth: estimatedMonoMinWidth(displayDomain, cap: 46), alignment: .leading)
                        .layoutPriority(1)
                    Text("·")
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(3)
                }
                Text(categoryName)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(minWidth: estimatedMonoMinWidth(categoryName, cap: 24), alignment: .leading)
                    .layoutPriority(1)
                Spacer(minLength: 2)
                NoteStatusChip(note: note)
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(3)
            }
            .v2MonospacedMeta()
            .foregroundStyle(Notion.Palette.tertiary)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .v2GlassCard(cornerRadius: 14, highlighted: isSelected || note.pinned)
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(accent.opacity(colorScheme == .dark ? 0.72 : 0.65), lineWidth: 1.25)
            }
        }
        .background {
            if isSelected {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(accent.opacity(colorScheme == .dark ? 0.10 : 0.06))
            }
        }
    }
}

/// Mac 右栏未选笔记时的「今日概览」空状态：全部数字实时取自当前在库笔记，无假数据。
struct TodayOverviewView: View {
    let notes: [Note]
    let dateText: (Date) -> String
    var onSelectNote: (UUID) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(ThemeStore.self) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showingAnniversaryList = false

    private var activeCategoryCount: Int {
        var counts: [String: Int] = [:]
        for note in notes {
            counts[note.category?.name ?? "未分类", default: 0] += 1
        }
        return Category.usedNames(notes: notes).filter { (counts[$0] ?? 0) > 0 }.count
    }

    private var uniqueSourceCount: Int {
        var sources = Set<String>()
        for note in notes {
            let raw = note.sourceName.isEmpty ? (LocalOrganizer.domain(note.sourceURL) ?? "") : note.sourceName
            let cleaned = raw.hasPrefix("www.") ? String(raw.dropFirst(4)) : raw
            if !cleaned.isEmpty { sources.insert(cleaned) }
        }
        return sources.count
    }

    private var recentNotes: [Note] {
        Array(
            notes
                .sorted {
                    if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
                    return $0.id.uuidString < $1.id.uuidString
                }
                .prefix(3)
        )
    }

    private func oneYearAgoNotes(now: Date) -> [Note] {
        let cal = Calendar.current
        guard let targetDay = cal.date(byAdding: .year, value: -1, to: now) else { return [] }
        return notes
            .filter { cal.isDate($0.createdAt, inSameDayAs: targetDay) }
            .sorted {
                if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
                return $0.id.uuidString < $1.id.uuidString
            }
    }

    var body: some View {
        let accent = theme.accentColor(for: colorScheme)
        TimelineView(.periodic(from: .now, by: 60)) { timeline in
            let now = timeline.date
            let anniversaryNotes = oneYearAgoNotes(now: now)

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    // 顶标题 + 当日日期
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        HStack(spacing: 8) {
                            Image(systemName: "rectangle.3.group")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(accent)
                            Text("今日概览")
                                .font(.title2.bold())
                                .foregroundStyle(Notion.Palette.ink)
                        }
                        Spacer(minLength: 8)
                        Text(now.formatted(.dateTime.year().month().day().weekday(.abbreviated)))
                            .v2MonospacedMeta()
                            .foregroundStyle(Notion.Palette.tertiary)
                    }

                    // 一行真实库统计（等宽数字）
                    HStack(spacing: 8) {
                        Circle()
                            .fill(AppTheme.Semantic.localGreen)
                            .frame(width: 6, height: 6)
                        Text("\(notes.count) 条笔记 · \(activeCategoryCount) 个活跃分类 · \(uniqueSourceCount) 个来源")
                            .v2MonospacedMeta()
                            .foregroundStyle(Notion.Palette.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .v2GlassCard(cornerRadius: 12)

                    // 最近收录（最近 3 条：标题 + 日期，点击直达详情）
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 6) {
                            Image(systemName: "clock")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(accent)
                            Text("最近收录")
                                .font(Notion.Font.sectionLabel)
                                .foregroundStyle(Notion.Palette.tertiary)
                        }

                        if recentNotes.isEmpty {
                            Text("暂无笔记，在左侧粘贴链接或文字即可开始收录。")
                                .font(Notion.Font.secondary)
                                .foregroundStyle(Notion.Palette.tertiary)
                                .padding(14)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .v2GlassCard(cornerRadius: 14)
                        } else {
                            VStack(spacing: 0) {
                                ForEach(Array(recentNotes.enumerated()), id: \.element.id) { index, note in
                                    Button {
                                        onSelectNote(note.id)
                                    } label: {
                                        HStack(spacing: 10) {
                                            Image(systemName: "doc.text")
                                                .font(.system(size: 12, weight: .medium))
                                                .foregroundStyle(accent.opacity(0.85))
                                                .frame(width: 16)
                                            Text(note.title.isEmpty ? "未命名笔记" : note.title)
                                                .font(Notion.Font.sidebarName.weight(.medium))
                                                .foregroundStyle(Notion.Palette.ink)
                                                .lineLimit(1)
                                                .truncationMode(.tail)
                                            Spacer(minLength: 10)
                                            Text(dateText(note.createdAt))
                                                .v2MonospacedMeta()
                                                .foregroundStyle(Notion.Palette.tertiary)
                                                .lineLimit(1)
                                                .fixedSize(horizontal: true, vertical: false)
                                            Image(systemName: "chevron.right")
                                                .font(.system(size: 10, weight: .semibold))
                                                .foregroundStyle(Notion.Palette.tertiary)
                                        }
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 12)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)

                                    if index < recentNotes.count - 1 {
                                        Divider()
                                            .overlay(Notion.Palette.hairline)
                                            .padding(.leading, 40)
                                    }
                                }
                            }
                            .v2GlassCard(cornerRadius: 14)
                        }
                    }

                    // 「那天的笔记」：一年前的今天有记录才展示，没有则隐藏整节、绝不编造
                    if !anniversaryNotes.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 6) {
                                Image(systemName: "clock.arrow.circlepath")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(accent)
                                Text("那天的笔记")
                                    .font(Notion.Font.sectionLabel)
                                    .foregroundStyle(Notion.Palette.tertiary)
                            }

                            VStack(alignment: .leading, spacing: 0) {
                                Button {
                                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                                        showingAnniversaryList.toggle()
                                    }
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: "calendar")
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(accent)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text("一年前的今天收了 \(anniversaryNotes.count) 条笔记")
                                                .font(Notion.Font.sidebarName.weight(.medium))
                                                .foregroundStyle(Notion.Palette.ink)
                                            if let oneYearAgoDate = Calendar.current.date(byAdding: .year, value: -1, to: now) {
                                                Text(oneYearAgoDate.formatted(.dateTime.year().month().day()))
                                                    .v2MonospacedMeta()
                                                    .foregroundStyle(Notion.Palette.tertiary)
                                            }
                                        }
                                        Spacer(minLength: 8)
                                        Text(showingAnniversaryList ? "收起" : "查看列表")
                                            .font(Notion.Font.caption)
                                            .foregroundStyle(accent)
                                        Image(systemName: showingAnniversaryList ? "chevron.down" : "chevron.right")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(accent)
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 12)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                if showingAnniversaryList {
                                    Divider().overlay(Notion.Palette.hairline)
                                    ForEach(Array(anniversaryNotes.enumerated()), id: \.element.id) { index, note in
                                        Button {
                                            onSelectNote(note.id)
                                        } label: {
                                            HStack(spacing: 10) {
                                                Text(note.title.isEmpty ? "未命名笔记" : note.title)
                                                    .font(Notion.Font.secondary.weight(.medium))
                                                    .foregroundStyle(Notion.Palette.ink)
                                                    .lineLimit(1)
                                                    .truncationMode(.tail)
                                                Spacer(minLength: 8)
                                                Text(note.category?.name ?? "未分类")
                                                    .v2MonospacedMeta()
                                                    .foregroundStyle(Notion.Palette.tertiary)
                                                    .lineLimit(1)
                                                Image(systemName: "chevron.right")
                                                    .font(.system(size: 10, weight: .semibold))
                                                    .foregroundStyle(Notion.Palette.tertiary)
                                            }
                                            .padding(.horizontal, 14)
                                            .padding(.vertical, 10)
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)

                                        if index < anniversaryNotes.count - 1 {
                                            Divider()
                                                .overlay(Notion.Palette.hairline)
                                                .padding(.leading, 14)
                                        }
                                    }
                                }
                            }
                            .v2GlassCard(cornerRadius: 14)
                        }
                    }

                    Text("从左侧列表选择任意笔记查看详情，或打开「问知识库」「神经知识星图」。")
                        .font(Notion.Font.caption)
                        .foregroundStyle(Notion.Palette.tertiary)
                }
                .frame(maxWidth: 600, alignment: .leading)
                .padding(.horizontal, 28)
                .padding(.vertical, 32)
                .frame(maxWidth: .infinity, alignment: .top)
            }
            .background { AmbientBackgroundView() }
        }
    }
}

struct SavedFootnote: View {
    let text: String
    var showUndo = false
    var onUndo: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(AppTheme.Semantic.localGreen)
            Text(text)
                .font(Notion.Font.secondary)
                .foregroundStyle(Notion.Palette.ink)
            Spacer(minLength: 8)
            if showUndo, let onUndo {
                Button("撤销", action: onUndo)
                    .buttonStyle(.borderless)
                    .font(Notion.Font.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .v2GlassCard(cornerRadius: 11)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }
}

/// 重复链接的提示卡：提示保留，但允许再次粘贴。
/// onView 为 nil 时不显示「查看已有」（iPhone 收录页没有可跳的详情栏）。
struct DuplicateLinkPrompt: View {
    var isRefetching = false
    var onRefetch: () -> Void
    var onSaveNew: () -> Void
    var onView: (() -> Void)?
    var onDismiss: () -> Void
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "link")
                    .font(Notion.Font.secondary)
                    .foregroundStyle(AppTheme.Semantic.partialAmber)
                Text("库里已有这条链接")
                    .font(Notion.Font.secondary)
                    .foregroundStyle(Notion.Palette.ink)
                Spacer()
                Button(expanded ? "收起" : "处理") { expanded.toggle() }
                    .buttonStyle(.plain)
                    .font(Notion.Font.secondary)
                    .foregroundStyle(Notion.Palette.accent)
            }
            if expanded {
                HStack(spacing: 8) {
                    Button(isRefetching ? "抓取中…" : "重新抓取更新", action: onRefetch)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isRefetching)
                    Button("再存一条", action: onSaveNew)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isRefetching)
                    if let onView {
                        Button("查看已有", action: onView)
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(isRefetching)
                    }
                    Button("不用了", action: onDismiss)
                        .buttonStyle(.plain)
                        .controlSize(.small)
                        .foregroundStyle(Notion.Palette.secondary)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .v2GlassCard(cornerRadius: 12)
    }
}

/// 侧栏分类行：SF Symbols + 等宽计数，锁定分类附锁图标。
struct SidebarCategoryRow: View {
    let name: String
    let icon: String
    let count: Int
    var locked: Bool = false
    var badgeText: String? = nil

    @Environment(\.colorScheme) private var colorScheme
    @Environment(ThemeStore.self) private var theme

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.footnote)
                .foregroundStyle(badgeText != nil ? theme.accentColor(for: colorScheme) : Notion.Palette.secondary)
                .frame(width: 20, height: 20)
            Text(name)
                .font(Notion.Font.sidebarName)
                .foregroundStyle(Notion.Palette.ink)
                .lineLimit(1)
            if locked {
                Image(systemName: "lock.fill")
                    .font(.system(size: 9.5))
                    .foregroundStyle(Notion.Palette.tertiary)
                    .accessibilityLabel("锁定分类")
            }
            Spacer(minLength: 4)
            if let badgeText {
                Text(badgeText)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(theme.accentColor(for: colorScheme))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(theme.accentColor(for: colorScheme).opacity(0.14), in: Capsule())
            } else {
                Text("\(count)")
                    .v2MonospacedMeta()
                    .foregroundStyle(Notion.Palette.tertiary)
            }
        }
    }
}

/// 垃圾桶列表（Mac / iPhone / iPad 共用）：只列已进垃圾桶的笔记，
/// 每行直接给恢复 / 彻底删除，不进详情（要看正文先恢复，恢复一点就回来了）。
struct TrashNotesList: View {
    @Environment(\.modelContext) private var context
    let notes: [Note]
    @State private var pendingPermanentDelete: Note?

    var body: some View {
        List {
            ForEach(notes) { note in
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(note.title)
                            .font(Notion.Font.listTitle)
                            .foregroundStyle(Notion.Palette.ink)
                            .lineLimit(2)
                        HStack(spacing: 6) {
                            Text(note.category?.name ?? "未分类")
                            if let trashedAt = note.trashedAt {
                                Text("·")
                                Text(trashedAt, style: .date)
                            }
                        }
                        .v2MonospacedMeta()
                        .foregroundStyle(Notion.Palette.secondary)
                        let snippet = LibraryTools.snippet(note.body, query: "")
                        if !snippet.isEmpty {
                            Text(snippet)
                                .font(Notion.Font.secondary)
                                .foregroundStyle(Notion.Palette.secondary)
                                .lineLimit(2)
                        }
                    }
                    Spacer()
                    VStack(spacing: 6) {
                        Button("恢复") {
                            TrashService.restore(note)
                            try? context.save()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        Button("彻底删除", role: .destructive) { pendingPermanentDelete = note }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .v2GlassCard(cornerRadius: 14)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12))
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .alert("彻底删除这条笔记？", isPresented: Binding(
            get: { pendingPermanentDelete != nil },
            set: { if !$0 { pendingPermanentDelete = nil } }
        )) {
            Button("彻底删除", role: .destructive) {
                if let note = pendingPermanentDelete {
                    context.delete(note)
                    try? context.save()
                }
                pendingPermanentDelete = nil
            }
            Button("取消", role: .cancel) { pendingPermanentDelete = nil }
        } message: {
            Text("真的就没有了，找不回来了。")
        }
    }
}

/// 把胶囊按行排满、自动换行的布局（标签云用）。
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        layout(proposal: proposal, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = layout(proposal: proposal, subviews: subviews)
        for (index, frame) in result.frames.enumerated() {
            subviews[index].place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(frame.size))
        }
    }

    private func layout(proposal: ProposedViewSize, subviews: Subviews) -> (size: CGSize, frames: [CGRect]) {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var frames: [CGRect] = []
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            frames.append(CGRect(x: x, y: y, width: size.width, height: size.height))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return (CGSize(width: maxWidth.isFinite ? maxWidth : x, height: y + rowHeight), frames)
    }
}

struct NoteDetailView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(CaptureController.self) private var capture // 相关卡片点开 = 选这条笔记（与列表同模型）
    @Environment(ThemeStore.self) private var theme
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(IOSLibrarySessionState.self) private var iosSession: IOSLibrarySessionState?
    #endif
    @Bindable var note: Note
    @Query private var categories: [Category]
    @Query private var notes: [Note]
    @Query private var allLinks: [NoteLink]
    @State private var message: String?
    @State private var confirmDelete = false
    @State private var editingBody = false
    @State private var bodyDraft = ""
    @State private var isRefetching = false
    @State private var showingUnlinkedMentions = false
    @State private var apiRerankedSuggestions: [LinkSuggestion]? = nil
    @State private var isRerankingLinks = false

    // 详情页布局（2026-11-23 Notion 式改版）：标准宽度 680、全幅；
    // 右栏已拿掉：大纲是右上角按钮点开的浮层，相关链接在文章底部。
    @AppStorage("detail.widthMode") private var widthMode = 0 // 0 标准，1 全幅
    @State private var showingOutline = false // 大纲浮层
    @State private var scrollTarget: Int?
    @State private var didInitialScroll = false // 首现回顶（点开卡片停在文中的修法）

    private var outgoingLinks: [ConfirmedLinkItem] {
        LinkDiscoveryService.confirmedOutgoingLinks(for: note, in: allLinks)
    }

    private var backlinks: [BacklinkItem] {
        LinkDiscoveryService.backlinks(for: note, in: allLinks)
    }

    private var linkSuggestions: [LinkSuggestion] {
        let base = LinkDiscoveryService.suggestedLinks(for: note, in: notes, existingLinks: allLinks, limit: 6)
        guard let reranked = apiRerankedSuggestions else { return base }
        let validIDs = Set(base.map(\.id))
        let filtered = reranked.filter { validIDs.contains($0.id) }
        return filtered.isEmpty ? base : filtered
    }

    private var bodyLines: [String] { note.body.components(separatedBy: .newlines) }

    /// 正文分块：标题行各成一块（带行号锚点供大纲跳转），标题之间的正文行并成一块。
    /// 块数 ≈ 标题数 × 2：游民星空 1,594 行只有 5 个标题，分块后是 11 个视图；
    /// 以前每行一个 Text，1,594 个视图，点开一条就多占 200MB、CPU 冲到 99%
    /// （2026-11-18 现场验明）。块内行与行之间用换行连起来，空行照常保留。
    private var bodyBlocks: [(index: Int, isHeading: Bool, level: Int, text: String)] {
        let headingByIndex = Dictionary(uniqueKeysWithValues: headings.map { ($0.index, $0) })
        var blocks: [(index: Int, isHeading: Bool, level: Int, text: String)] = []
        var pending: [String] = []
        var pendingStart = 0
        for (i, raw) in bodyLines.enumerated() {
            if let h = headingByIndex[i] {
                if !pending.isEmpty {
                    blocks.append((pendingStart, false, 0, pending.joined(separator: "\n")))
                    pending.removeAll()
                }
                blocks.append((i, true, h.level, h.text))
                pendingStart = i + 1
            } else {
                if pending.isEmpty { pendingStart = i }
                pending.append(raw)
            }
        }
        if !pending.isEmpty {
            blocks.append((pendingStart, false, 0, pending.joined(separator: "\n")))
        }
        return blocks
    }

    // 大纲：Markdown 标题（# 开头）照认；导入的正文没有 #，短行、无句末标点、
    // 后面跟正文长行的，算小节标题。≥2 个才出大纲页签（Notion 的规矩）。
    private var headings: [(index: Int, level: Int, text: String)] {
        var result: [(index: Int, level: Int, text: String)] = []
        let lines = bodyLines
        for (i, raw) in lines.enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            if line.hasPrefix("#") {
                let level = line.prefix(while: { $0 == "#" }).count
                let text = line.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
                if !text.isEmpty { result.append((i, min(level, 3), text)) }
                continue
            }
            let endsWithPunct = line.hasSuffix("。") || line.hasSuffix("！") || line.hasSuffix("？")
                || line.hasSuffix("；") || line.hasSuffix(".") || line.hasSuffix("!") || line.hasSuffix("?")
                || line.hasSuffix("，") || line.hasSuffix(",") || line.hasSuffix("：") || line.hasSuffix(":")
            // 信息框碎行不是标题：带逗号、数字开头、括号开头、“ by ”的都不要。
            let looksLikeInfobox = line.contains(",") || line.contains("，")
                || line.first?.isNumber == true || line.hasPrefix("(") || line.contains(" by ")
            guard line.count <= 40, !endsWithPunct, !looksLikeInfobox, !line.hasPrefix("• "),
                  !line.lowercased().hasPrefix("http"),
                  i + 1 < lines.count,
                  lines[i + 1].trimmingCharacters(in: .whitespaces).count > 40 else { continue }
            result.append((i, 2, line))
        }
        return result
    }

    private var isRegularIOS: Bool {
        #if os(iOS)
        return horizontalSizeClass == .regular
        #else
        return false
        #endif
    }

    private func contentWidth(paneWidth: CGFloat) -> CGFloat? {
        #if os(iOS)
        if horizontalSizeClass == .regular {
            // 宽屏（如折叠屏展开态 / iPad）详情内容区限宽并居中，留出阅读边距，避免单行过长。
            let rest = paneWidth - 64
            return min(680, max(360, rest))
        }
        if widthMode == 1 { return nil }
        let rest = paneWidth - 48
        return min(680, max(300, rest))
        #else
        if widthMode == 1 { return nil }
        let rest = paneWidth - 48
        return min(680, max(300, rest))
        #endif
    }

    private var sourceDomainLabel: String {
        let raw = note.sourceName.isEmpty ? (LocalOrganizer.domain(note.sourceURL) ?? "") : note.sourceName
        return raw.hasPrefix("www.") ? String(raw.dropFirst(4)) : raw
    }

    var body: some View {
        GeometryReader { geo in
            detailScroll(paneWidth: geo.size.width)
        }
        .background { AmbientBackgroundView() }
        .navigationTitle("详情")
        .onChange(of: note.reason) { _, _ in save() }
        .onChange(of: note.favorite) { _, _ in save() }
        .onChange(of: note.pinned) { _, _ in save() }
        .onChange(of: note.id) { _, _ in
            scrollTarget = nil
            editingBody = false
            apiRerankedSuggestions = nil
            isRerankingLinks = false
        }
        .sheet(isPresented: $showingUnlinkedMentions) {
            UnlinkedMentionsSheet(
                focusNoteID: note.id,
                onJumpToNote: { id in
                    capture.selectedNoteID = id
                }
            )
        }
        .alert("提示", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("好") { message = nil }
        } message: { Text(message ?? "") }
        #if os(macOS)
        .toolbar {
            // 大纲：≥2 个标题时右上角一个小按钮，点开浮层；相关笔记已挪到文章底部。
            // 宽度切换收进设置里（2026-11-23 Notion 式改版）。
            if headings.count >= 2 {
                ToolbarItem(placement: .primaryAction) {
                    Button { showingOutline.toggle() } label: {
                        Label("大纲", systemImage: "list.bullet")
                    }
                    .appGlassButtonStyle()
                    .help("大纲")
                    .popover(isPresented: $showingOutline) {
                        ScrollView { outlineRows }
                            .frame(width: 280)
                    }
                }
            }
        }
        #else
        .navigationBarTitleDisplayMode(isRegularIOS ? .inline : .automatic)
        .toolbar {
            if isRegularIOS {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !note.isTrashed {
                        Button {
                            note.pinned.toggle()
                        } label: {
                            Label(note.pinned ? "取消置顶" : "置顶", systemImage: note.pinned ? "pin.fill" : "pin")
                        }
                        Button {
                            note.favorite.toggle()
                        } label: {
                            Label(note.favorite ? "取消收藏" : "收藏", systemImage: note.favorite ? "star.fill" : "star")
                        }
                    }
                    if headings.count >= 2 {
                        Button {
                            showingOutline.toggle()
                        } label: {
                            Label("大纲", systemImage: "list.bullet")
                        }
                        .popover(isPresented: $showingOutline) {
                            ScrollView { outlineRows }
                                .frame(minWidth: 260, idealWidth: 280)
                        }
                    }
                }
            }
        }
        #endif
    }

    private func detailScroll(paneWidth: CGFloat) -> some View {
        ScrollViewReader { proxy in
            detailScrollContent(paneWidth: paneWidth, proxy: proxy)
                .alert(
                    note.isTrashed ? "彻底删除这条笔记？" : "移到垃圾桶？",
                    isPresented: $confirmDelete
                ) {
                    if note.isTrashed {
                        Button("彻底删除", role: .destructive) {
                            context.delete(note)
                            try? context.save()
                            dismiss()
                        }
                    } else {
                        Button("移到垃圾桶", role: .destructive) {
                            TrashService.trash(note)
                            try? context.save()
                            dismiss()
                        }
                    }
                    Button("取消", role: .cancel) { }
                } message: {
                    if note.isTrashed {
                        Text("真的就没有了，找不回来了。")
                    } else {
                        Text("这条笔记会进入垃圾桶，\(TrashService.retentionText)，期间可以在垃圾桶里恢复。")
                    }
                }
                .onChange(of: scrollTarget) { _, target in
                    if let target {
                        withAnimation { proxy.scrollTo("line-\(target)", anchor: .top) }
                        scrollTarget = nil
                    }
                }
        }
    }

    @ViewBuilder
    private func detailScrollContent(paneWidth: CGFloat, proxy: ScrollViewProxy) -> some View {
        let scroll = ScrollView {
            VStack(alignment: .leading, spacing: isRegularIOS ? 22 : 18) {
                detailHeaderSection
                NoteCategoryAndTagsBar(
                    note: note,
                    categories: categories,
                    categoryNames: Category.usedNames(notes: notes),
                    onSave: { save() }
                )
                NoteDistillationPod(
                    note: note,
                    isRefetching: isRefetching,
                    editingBody: editingBody,
                    onEditBody: {
                        bodyDraft = note.body
                        editingBody = true
                    },
                    onRefetch: { triggerRefetch() }
                )
                #if os(macOS)
                MacNoteMediaSection(note: note)
                #endif
                bodySection
                #if os(macOS)
                MacTruncationFootnote(note: note)
                #endif
                sourceLinkCard
                NoteReasonCard(reason: $note.reason)
                NoteDetailActionBar(
                    note: note,
                    onExportMarkdown: {
                        do { message = "已导出到：\(try ExportService.markdown(note: note).path)" }
                        catch { message = "导出失败：\(error.localizedDescription)" }
                    },
                    onRestore: {
                        TrashService.restore(note)
                        try? context.save()
                        dismiss()
                    },
                    onRequestDelete: { confirmDelete = true }
                )
                relatedNotesSection
            }
            .padding(.horizontal, isRegularIOS ? 32 : 24)
            .padding(.top, isRegularIOS ? 28 : 22)
            .padding(.bottom, isRegularIOS ? 44 : 32)
            .frame(maxWidth: contentWidth(paneWidth: paneWidth), alignment: .leading)
            .frame(maxWidth: .infinity)
        }

        #if os(iOS)
        if #available(iOS 18.0, *) {
            scroll.modifier(
                DetailScrollPersistenceModifier(
                    noteID: note.id,
                    proxy: proxy,
                    session: iosSession,
                    didInitialScroll: $didInitialScroll,
                    scrollTarget: scrollTarget
                )
            )
        } else {
            scroll
                .onAppear {
                    // 点开一张笔记必须从头看：同一详情视图换笔记时 ScrollView 的滚动位置
                    // 会带过来，相关卡片点开会停在文章中间（2026-11-18 现场验明：
                    // Jane Austen 点开后正文停在 [79] Tomalin）。首现回顶一次；
                    // 返回上一条时不重卷，位置留着。
                    if !didInitialScroll {
                        proxy.scrollTo("detail-top", anchor: .top)
                        didInitialScroll = true
                    }
                }
                .onChange(of: note.id) { _, _ in
                    proxy.scrollTo("detail-top", anchor: .top)
                }
        }
        #else
        scroll
            .onAppear {
                // 点开一张笔记必须从头看：同一详情视图换笔记时 ScrollView 的滚动位置
                // 会带过来，相关卡片点开会停在文章中间（2026-11-18 现场验明：
                // Jane Austen 点开后正文停在 [79] Tomalin）。首现回顶一次；
                // 返回上一条时不重卷，位置留着。
                if !didInitialScroll {
                    proxy.scrollTo("detail-top", anchor: .top)
                    didInitialScroll = true
                }
            }
            .onChange(of: note.id) { _, _ in
                proxy.scrollTo("detail-top", anchor: .top)
            }
        #endif
    }

    private var detailHeaderSection: some View {
        let accent = theme.accentColor(for: colorScheme)
        return VStack(alignment: .leading, spacing: isRegularIOS ? 12 : 10) {
            Text(note.title)
                .font(isRegularIOS ? .system(size: 26, weight: .bold) : Notion.Font.pageTitle)
                .foregroundStyle(Notion.Palette.ink)
                .textSelection(.enabled)
                .id("detail-top")

            FlowLayout(spacing: 8) {
                if let url = URL(string: note.sourceURL), !note.sourceURL.isEmpty, !sourceDomainLabel.isEmpty {
                    Link(destination: url) {
                        HStack(spacing: 4) {
                            Image(systemName: "globe")
                                .font(.system(size: 10, weight: .medium))
                            Text(sourceDomainLabel)
                                .lineLimit(1)
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .v2MonospacedMeta()
                        .foregroundStyle(accent)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3.5)
                        .background(
                            Capsule().fill(accent.opacity(colorScheme == .dark ? 0.14 : 0.10))
                        )
                        .overlay(
                            Capsule().strokeBorder(accent.opacity(0.28), lineWidth: 0.6)
                        )
                    }
                    .buttonStyle(.plain)
                    .help(note.sourceURL)
                } else if note.noteSourceKind == .document {
                    HStack(spacing: 4) {
                        Image(systemName: "doc.text")
                            .font(.system(size: 10, weight: .medium))
                        Text(note.sourceName.isEmpty ? "PDF 文档" : note.sourceName)
                            .lineLimit(1)
                    }
                    .v2MonospacedMeta()
                    .foregroundStyle(accent)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3.5)
                    .background(
                        Capsule().fill(accent.opacity(colorScheme == .dark ? 0.14 : 0.10))
                    )
                    .overlay(
                        Capsule().strokeBorder(accent.opacity(0.28), lineWidth: 0.6)
                    )
                }

                if !note.author.isEmpty {
                    HStack(spacing: 4) {
                        Image(systemName: "person")
                            .font(.system(size: 10))
                        Text(note.author)
                            .lineLimit(1)
                    }
                    .v2MonospacedMeta()
                    .foregroundStyle(Notion.Palette.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(
                        Capsule().fill(Notion.Palette.ink.opacity(colorScheme == .dark ? 0.07 : 0.05))
                    )
                }

                Text(note.createdAt.formatted(.dateTime.year().month().day()))
                    .v2MonospacedMeta()
                    .lineLimit(1)
                    .foregroundStyle(Notion.Palette.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(
                        Capsule().fill(Notion.Palette.ink.opacity(colorScheme == .dark ? 0.07 : 0.05))
                    )

                NoteStatusChip(note: note)

                organizationSourceBadge(accent: accent)

                if note.importStatus == ImportStatus.fullText.rawValue,
                   note.organizationProvenance == .unknown,
                   NoteTextQuality.distillation(for: note).tier != .aiSynthesized {
                    HStack(spacing: 3) {
                        Image(systemName: "doc.text")
                            .font(.system(size: 9, weight: .semibold))
                        Text("全文")
                            .font(.system(size: 10, weight: .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(Notion.Palette.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Notion.Palette.ink.opacity(colorScheme == .dark ? 0.08 : 0.05))
                    )
                }

                if note.isTrashed {
                    HStack(spacing: 3) {
                        Image(systemName: "trash")
                            .font(.system(size: 9, weight: .semibold))
                        Text("垃圾桶中")
                            .font(.system(size: 10, weight: .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(Color.red)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.red.opacity(colorScheme == .dark ? 0.16 : 0.10))
                    )
                }
            }
        }
    }

    @ViewBuilder
    private func organizationSourceBadge(accent: Color) -> some View {
        let provenance = note.organizationProvenance
        switch provenance {
        case .onDevice:
            HStack(spacing: 4) {
                Image(systemName: "sparkles")
                    .font(.system(size: 9.5, weight: .semibold))
                Text("本机模型")
                    .v2MonospacedMeta()
                    .lineLimit(1)
            }
            .foregroundStyle(colorScheme == .dark ? AppTheme.Semantic.localGreen : Color(hex: 0x15803D))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                Capsule().fill(AppTheme.Semantic.localGreen.opacity(colorScheme == .dark ? 0.14 : 0.10))
            )
            .overlay(
                Capsule().strokeBorder(AppTheme.Semantic.localGreen.opacity(0.28), lineWidth: 0.6)
            )
            .help("由 Apple 本机模型离线整理")
        case .api(let model):
            HStack(spacing: 4) {
                Image(systemName: "network")
                    .font(.system(size: 9.5, weight: .semibold))
                Text(model.isEmpty ? "API" : "API·\(model)")
                    .v2MonospacedMeta()
                    .lineLimit(1)
            }
            .foregroundStyle(accent)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                Capsule().fill(accent.opacity(colorScheme == .dark ? 0.16 : 0.11))
            )
            .overlay(
                Capsule().strokeBorder(accent.opacity(0.32), lineWidth: 0.6)
            )
            .help(model.isEmpty ? "由自带 API 整理" : "由自带 API（\(model)）整理")
        case .local:
            HStack(spacing: 4) {
                Image(systemName: "text.quote")
                    .font(.system(size: 9, weight: .semibold))
                Text("LOCAL")
                    .v2MonospacedMeta()
                    .lineLimit(1)
            }
            .foregroundStyle(Notion.Palette.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                Capsule().fill(Notion.Palette.ink.opacity(colorScheme == .dark ? 0.08 : 0.05))
            )
            .overlay(
                Capsule().strokeBorder(Notion.Palette.hairline, lineWidth: 0.6)
            )
            .help("由本地规则（LOCAL）整理")
        case .unknown:
            EmptyView()
        }
    }

    private var bodySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("正文")
                    .font(Notion.Font.h2)
                    .foregroundStyle(Notion.Palette.ink)
                Spacer()
                // 有来源链接才能重抓：正文存坏了（比如存进了地图 JSON）就按原链接重抓一遍，
                // 只更新标题/正文/整理结果，不动分类、用户标签与“为什么保存”。
                // 垃圾桶里的笔记不给重抓和编辑，先恢复再说。
                if !note.isTrashed, !note.sourceURL.isEmpty {
                    Button {
                        triggerRefetch()
                    } label: {
                        Label(isRefetching ? "抓取中…" : "重新抓取", systemImage: "arrow.clockwise")
                            .font(Notion.Font.secondary)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isRefetching || editingBody)
                }
                if !note.isTrashed {
                    Button {
                        if editingBody {
                            note.body = bodyDraft
                            save()
                            editingBody = false
                        } else {
                            bodyDraft = note.body
                            editingBody = true
                        }
                    } label: {
                        Label(editingBody ? "完成" : "编辑", systemImage: editingBody ? "checkmark" : "pencil")
                            .font(Notion.Font.secondary)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            if editingBody {
                TextEditor(text: $bodyDraft)
                    .font(Notion.Font.body)
                    .foregroundStyle(Notion.Palette.ink)
                    .scrollContentBackground(.hidden)
                    .padding(10)
                    .frame(minHeight: 220)
                    .v2GlassCard(cornerRadius: 14)
            } else if !note.body.isEmpty {
                if headings.count >= 2 {
                    // 有大纲才分块：标题行单独成块、带锚点，大纲点一下跳过去；
                    // 标题之间的正文行并成一个 Text（见 bodyBlocks）。
                    // 没大纲的笔记仍用整块 Text，整段全选不受影响。
                    VStack(alignment: .leading, spacing: isRegularIOS ? 14 : 12) {
                        ForEach(bodyBlocks, id: \.index) { block in
                            if block.isHeading {
                                Text(block.text)
                                    .font(block.level == 1 ? Notion.Font.h1 : Notion.Font.h2)
                                    .foregroundStyle(Notion.Palette.ink)
                                    .padding(.top, isRegularIOS ? 8 : 6)
                                    .id("line-\(block.index)")
                            } else {
                                Text(NoteTextQuality.formattedParagraphs(for: block.text))
                                    .font(isRegularIOS ? .system(size: 16.5) : Notion.Font.body)
                                    .foregroundStyle(Notion.Palette.ink)
                                    .lineSpacing(isRegularIOS ? 9 : 7)
                            }
                        }
                    }
                    .textSelection(.enabled)
                } else {
                    Text(NoteTextQuality.formattedParagraphs(for: note.body))
                        .font(isRegularIOS ? .system(size: 16.5) : Notion.Font.body)
                        .foregroundStyle(Notion.Palette.ink)
                        .lineSpacing(isRegularIOS ? 9 : 7)
                        .textSelection(.enabled)
                }
            }
        }
    }

    @ViewBuilder
    private var sourceLinkCard: some View {
        if let url = URL(string: note.sourceURL), !note.sourceURL.isEmpty {
            Link(destination: url) {
                HStack(spacing: 8) {
                    Image(systemName: "link")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(theme.accentColor(for: colorScheme))
                    Text(note.sourceURL)
                        .v2MonospacedMeta()
                        .foregroundStyle(Notion.Palette.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(theme.accentColor(for: colorScheme))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .v2GlassCard(cornerRadius: 12)
            }
            .buttonStyle(.plain)
        }
    }

    private var relatedNotesSection: some View {
        let accent = theme.accentColor(for: colorScheme)
        let confirmed = outgoingLinks
        let incoming = backlinks
        let proposals = linkSuggestions

        return VStack(alignment: .leading, spacing: 14) {
            // 顶部标题行：相关链接统计 + 全库未链接提及入口 + 可选 API 精排提议
            HStack(alignment: .center, spacing: 8) {
                Text("相关链接")
                    .font(Notion.Font.h2)
                    .foregroundStyle(Notion.Palette.ink)

                Text("已确认 \(confirmed.count) · 反向 \(incoming.count) · 提议 \(proposals.count)")
                    .v2MonospacedMeta()
                    .foregroundStyle(Notion.Palette.tertiary)
                    .lineLimit(1)

                Spacer(minLength: 6)

                if !proposals.isEmpty && APIClient.configured != nil {
                    Button {
                        rerankSuggestionsWithAPI(base: proposals)
                    } label: {
                        HStack(spacing: 4) {
                            if isRerankingLinks {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 10.5, weight: .semibold))
                            }
                            Text(isRerankingLinks ? "精排中…" : "API 精排")
                                .font(Notion.Font.caption.weight(.medium))
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isRerankingLinks)
                    .help("用已配置的 API 对提议链接重新排序并补充理由（仍需手动点确认）")
                }

                Button {
                    showingUnlinkedMentions = true
                } label: {
                    Label("未链接提及", systemImage: "text.magnifyingglass")
                        .font(Notion.Font.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("全库扫描正文里提到其他笔记标题、但尚未建链接的位置")
            }

            // 1. 已确认链接（用户手动确认的一等关系，独立存于 NoteLink，不改正文）
            if !confirmed.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    linkSubheader(icon: "link", title: "已确认链接", count: confirmed.count, color: accent)
                    ForEach(confirmed) { item in
                        HStack(spacing: 10) {
                            relatedCardLink(other: item.target) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.target.title.isEmpty ? "未命名笔记" : item.target.title)
                                        .font(Notion.Font.listTitle)
                                        .foregroundStyle(Notion.Palette.ink)
                                        .lineLimit(1)
                                    HStack(spacing: 6) {
                                        Text(item.target.category?.name ?? "未分类")
                                        if !item.target.tags.isEmpty {
                                            Text("·")
                                            Text(item.target.tags.prefix(3).joined(separator: "、")).lineLimit(1)
                                        }
                                    }
                                    .v2MonospacedMeta()
                                    .foregroundStyle(Notion.Palette.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Button {
                                LinkDiscoveryService.removeLink(item.link, in: context)
                            } label: {
                                Image(systemName: "xmark.circle")
                                    .font(.system(size: 13))
                                    .foregroundStyle(Notion.Palette.tertiary)
                            }
                            .buttonStyle(.plain)
                            .help("取消此链接关系（不改动笔记正文）")
                            .accessibilityLabel("取消链接")
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                        .v2GlassCard(cornerRadius: 14, highlighted: true)
                    }
                }
            }

            // 2. 反向链接（哪些笔记链向我，附带一句引用上下文）
            VStack(alignment: .leading, spacing: 8) {
                linkSubheader(
                    icon: "arrow.uturn.backward.circle",
                    title: "反向链接（链向我）",
                    count: incoming.count,
                    color: colorScheme == .dark ? AppTheme.Semantic.localGreen : Color(hex: 0x15803D)
                )
                if incoming.isEmpty {
                    Text("暂无其他笔记链向这篇笔记。")
                        .font(Notion.Font.caption)
                        .foregroundStyle(Notion.Palette.tertiary)
                        .padding(.vertical, 2)
                } else {
                    ForEach(incoming) { item in
                        relatedCardLink(other: item.source) {
                            VStack(alignment: .leading, spacing: 7) {
                                HStack(spacing: 8) {
                                    Text(item.source.title.isEmpty ? "未命名笔记" : item.source.title)
                                        .font(Notion.Font.listTitle)
                                        .foregroundStyle(Notion.Palette.ink)
                                        .lineLimit(1)
                                    Spacer(minLength: 4)
                                    Text(item.source.category?.name ?? "未分类")
                                        .v2MonospacedMeta()
                                        .foregroundStyle(Notion.Palette.tertiary)
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(Notion.Palette.tertiary)
                                }
                                HStack(alignment: .top, spacing: 8) {
                                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                                        .fill(AppTheme.Semantic.localGreen.opacity(0.75))
                                        .frame(width: 2.5)
                                    Text(item.contextSnippet)
                                        .font(Notion.Font.secondary)
                                        .foregroundStyle(Notion.Palette.secondary)
                                        .lineSpacing(3)
                                        .lineLimit(2)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 11)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .v2GlassCard(cornerRadius: 14)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // 3. 提议链接（按标签 + 标题/正文关键词算出，点「确认链接」才存成一等关系）
            VStack(alignment: .leading, spacing: 8) {
                linkSubheader(
                    icon: "sparkles",
                    title: "提议链接（确认后生效）",
                    count: proposals.count,
                    color: Notion.Palette.secondary
                )
                if proposals.isEmpty {
                    Text("暂无待确认的相关链接提议。")
                        .font(Notion.Font.caption)
                        .foregroundStyle(Notion.Palette.tertiary)
                        .padding(.vertical, 2)
                } else {
                    ForEach(proposals) { item in
                        HStack(alignment: .center, spacing: 10) {
                            relatedCardLink(other: item.target) {
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack(spacing: 6) {
                                        Text(item.isAIReranked ? "API 提议" : "提议")
                                            .v2MonospacedMeta()
                                            .foregroundStyle(item.isAIReranked ? accent : Notion.Palette.secondary)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1.5)
                                            .background(
                                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                                    .fill((item.isAIReranked ? accent : Notion.Palette.ink).opacity(colorScheme == .dark ? 0.14 : 0.08))
                                            )
                                        Text(item.target.title.isEmpty ? "未命名笔记" : item.target.title)
                                            .font(Notion.Font.listTitle)
                                            .foregroundStyle(Notion.Palette.ink)
                                            .lineLimit(1)
                                    }
                                    Text(item.reason)
                                        .font(Notion.Font.caption)
                                        .foregroundStyle(Notion.Palette.secondary)
                                        .lineLimit(2)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Button {
                                LinkDiscoveryService.confirmLink(
                                    from: note,
                                    to: item.target,
                                    contextSnippet: item.contextSnippet,
                                    in: context,
                                    existingLinks: allLinks
                                )
                            } label: {
                                Label("确认链接", systemImage: "link.badge.plus")
                                    .font(Notion.Font.caption.weight(.semibold))
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                        .v2GlassCard(cornerRadius: 14)
                    }
                }
            }
        }
    }

    private func linkSubheader(icon: String, title: String, count: Int, color: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(color)
            Text(title)
                .font(Notion.Font.sectionLabel)
                .foregroundStyle(Notion.Palette.tertiary)
            Text("\(count)")
                .v2MonospacedMeta()
                .foregroundStyle(Notion.Palette.tertiary)
        }
    }

    private func rerankSuggestionsWithAPI(base: [LinkSuggestion]) {
        guard !isRerankingLinks else { return }
        isRerankingLinks = true
        let targetNote = note
        Task { @MainActor in
            let enhanced = await LinkDiscoveryService.enhanceSuggestionsWithAPI(for: targetNote, candidates: base)
            if note.id == targetNote.id {
                apiRerankedSuggestions = enhanced
            }
            isRerankingLinks = false
        }
    }

    private func triggerRefetch() {
        isRefetching = true
        message = nil
        Task {
            let ok = await CaptureService.refetch(note, context: context)
            isRefetching = false
            message = ok ? "已重新抓取。" : "重新抓取失败：这条笔记没有可抓的链接。"
        }
    }

    /// 相关卡片的跳转：Mac 上点卡片 = 在列表里点开这条笔记（单选模型），
    /// 列表高亮、导出、问答都跟着走，不再另起一层导航栈（旧做法会让详情
    /// 与列表选中的不是同一条）；iPhone / iPad 保持原样，卡片照旧往导航栈里推。
    @ViewBuilder
    private func relatedCardLink<Label: View>(other: Note, @ViewBuilder label: () -> Label) -> some View {
        #if os(macOS)
        Button { capture.selectedNoteID = other.id } label: { label() }
        #else
        NavigationLink { NoteDetailView(note: other) } label: { label() }
        #endif
    }

    private var outlineRows: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: "list.bullet")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(theme.accentColor(for: colorScheme))
                Text("大纲")
                    .font(Notion.Font.sectionLabel)
                    .foregroundStyle(Notion.Palette.tertiary)
                Spacer()
                Text("\(headings.count)")
                    .v2MonospacedMeta()
                    .foregroundStyle(Notion.Palette.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 4)

            ForEach(headings.indices, id: \.self) { k in
                let heading = headings[k]
                Button { scrollTarget = heading.index; showingOutline = false } label: {
                    Text(heading.text)
                        .font(heading.level == 1 ? Notion.Font.outlineTitle : Notion.Font.outlineRow)
                        .foregroundStyle(heading.level == 1 ? Notion.Palette.ink : Notion.Palette.secondary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .padding(.leading, 16 + CGFloat(heading.level - 1) * 12)
                .padding(.trailing, 16)
                .padding(.vertical, 5)
            }
        }
        .padding(.bottom, 16)
    }

    private func save() {
        note.updatedAt = Date()
        do { try context.save() }
        catch { message = "保存失败：\(error.localizedDescription)" }
    }
}

#if os(iOS)
@available(iOS 18.0, *)
private struct DetailScrollMetrics: Equatable, Sendable {
    let scrolledY: CGFloat
    let maxOffset: CGFloat
    let containerWidth: CGFloat
    let containerHeight: CGFloat

    static let zero = DetailScrollMetrics(
        scrolledY: 0,
        maxOffset: 0,
        containerWidth: 0,
        containerHeight: 0
    )

    var progress: Double {
        guard maxOffset > 1 else { return 0 }
        return min(1, max(0, Double(scrolledY / maxOffset)))
    }
}

/// iOS 详情正文滚动位置保持器：
/// - 同一条笔记在 `.compact` / `.regular` 尺寸切换重建详情视图时，按归一化进度等比恢复滚动位置；
/// - 切换不同笔记或新点开笔记时，保留“点开一张笔记必须从头看”的回顶行为；
/// - 用户主动拖动或触发大纲跳转时立即让出控制权，不与用户抢位置。
@available(iOS 18.0, *)
private struct DetailScrollPersistenceModifier: ViewModifier {
    let noteID: UUID
    let proxy: ScrollViewProxy
    let session: IOSLibrarySessionState?
    @Binding var didInitialScroll: Bool
    let scrollTarget: Int?

    @State private var scrollPosition = ScrollPosition()
    @State private var scrollPhase: ScrollPhase = .idle
    @State private var latestMetrics: DetailScrollMetrics = .zero
    @State private var lastGeometrySizeStable = true
    @State private var hasCompletedInitialSetup = false
    @State private var isResettingToTop = false
    @State private var pendingRestoreProgress: Double? = nil
    @State private var restoreAttempts = 0
    @State private var settleTask: Task<Void, Never>? = nil

    private var isUserScrollPhase: Bool {
        scrollPhase == .tracking || scrollPhase == .interacting || scrollPhase == .decelerating
    }

    func body(content: Content) -> some View {
        content
            .scrollPosition($scrollPosition)
            .onScrollPhaseChange { oldPhase, newPhase in
                scrollPhase = newPhase
                if newPhase == .tracking || newPhase == .interacting {
                    cancelPendingTransition()
                } else if newPhase == .idle {
                    let wasUserScroll = oldPhase == .tracking || oldPhase == .interacting || oldPhase == .decelerating
                    if wasUserScroll || (oldPhase == .animating && lastGeometrySizeStable) {
                        persistCurrentProgressIfReady(metrics: latestMetrics)
                    }
                }
            }
            .onScrollGeometryChange(for: DetailScrollMetrics.self) { geo in
                // SwiftUI 的 containerSize 已扣除 contentInsets（导航栏/安全区），
                // contentOffset.y 在顶部等于 -contentInsets.top，在底部等于 contentSize.height - containerSize.height - contentInsets.top。
                let scrolledY = max(0, geo.contentOffset.y + geo.contentInsets.top)
                let maxOffset = max(0, geo.contentSize.height - geo.containerSize.height)
                return DetailScrollMetrics(
                    scrolledY: scrolledY,
                    maxOffset: maxOffset,
                    containerWidth: geo.containerSize.width,
                    containerHeight: geo.containerSize.height
                )
            } action: { oldMetrics, newMetrics in
                latestMetrics = newMetrics
                let sizeStable = abs(oldMetrics.containerWidth - newMetrics.containerWidth) < 1
                    && abs(oldMetrics.containerHeight - newMetrics.containerHeight) < 1
                lastGeometrySizeStable = sizeStable

                if pendingRestoreProgress != nil {
                    applyPendingRestoreIfPossible(metrics: newMetrics)
                    return
                }
                if isResettingToTop {
                    return
                }
                guard hasCompletedInitialSetup else { return }

                let offsetChanged = abs(oldMetrics.scrolledY - newMetrics.scrolledY) > 0.5
                if isUserScrollPhase || (sizeStable && offsetChanged && newMetrics.scrolledY > 2) {
                    persistCurrentProgressIfReady(metrics: newMetrics)
                }
            }
            .onAppear {
                handleAppear()
            }
            .onChange(of: noteID) { _, newID in
                handleNoteChange(newID: newID)
            }
            .onChange(of: scrollTarget) { _, target in
                if target != nil {
                    cancelPendingTransition()
                }
            }
            .onDisappear {
                settleTask?.cancel()
                settleTask = nil
            }
    }

    private func handleAppear() {
        if !didInitialScroll {
            didInitialScroll = true
            if let savedProgress = session?.savedDetailScrollProgress(for: noteID) {
                isResettingToTop = false
                pendingRestoreProgress = savedProgress
                restoreAttempts = 0
                hasCompletedInitialSetup = false
                applyPendingRestoreIfPossible(metrics: latestMetrics)
                scheduleRestoreSettle()
            } else {
                // 点开一张笔记必须从头看：无同笔记跨尺寸进度时首现回顶一次；
                // 返回上一条时 didInitialScroll 已为 true，不重卷。
                startResetToTop()
            }
        } else {
            hasCompletedInitialSetup = true
        }
    }

    private func handleNoteChange(newID: UUID) {
        didInitialScroll = true
        session?.clearDetailScroll(ifNotMatching: newID)
        startResetToTop()
    }

    private func startResetToTop() {
        settleTask?.cancel()
        settleTask = nil
        pendingRestoreProgress = nil
        restoreAttempts = 0
        isResettingToTop = true
        hasCompletedInitialSetup = false
        scrollToTopWithoutAnimation()

        settleTask = Task { @MainActor in
            await Task.yield()
            if Task.isCancelled { return }
            if latestMetrics.scrolledY > 2 {
                scrollToTopWithoutAnimation()
            }

            try? await Task.sleep(for: .milliseconds(80))
            if Task.isCancelled { return }
            if latestMetrics.scrolledY > 2 {
                scrollToTopWithoutAnimation()
            }
            isResettingToTop = false
            hasCompletedInitialSetup = true
            settleTask = nil
        }
    }

    private func cancelPendingTransition() {
        guard pendingRestoreProgress != nil || isResettingToTop else { return }
        settleTask?.cancel()
        settleTask = nil
        pendingRestoreProgress = nil
        isResettingToTop = false
        restoreAttempts = 0
        hasCompletedInitialSetup = true
    }

    private func scrollToTopWithoutAnimation() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            scrollPosition.scrollTo(edge: .top)
            proxy.scrollTo("detail-top", anchor: .top)
        }
    }

    private func scrollToOffsetWithoutAnimation(_ targetY: CGFloat) {
        let adjustedY = (scrollPosition.point?.y == targetY) ? max(0, targetY - 0.5) : targetY
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            scrollPosition.scrollTo(y: adjustedY)
        }
    }

    private func applyPendingRestoreIfPossible(metrics: DetailScrollMetrics, force: Bool = false) {
        guard let progress = pendingRestoreProgress,
              metrics.maxOffset > 1,
              metrics.containerWidth > 1,
              metrics.containerHeight > 1 else { return }
        let targetY = min(metrics.maxOffset, max(0, CGFloat(progress) * metrics.maxOffset))
        guard abs(metrics.scrolledY - targetY) > 8 else { return }
        guard force || restoreAttempts < 16 else { return }
        restoreAttempts += 1
        scrollToOffsetWithoutAnimation(targetY)
    }

    private func scheduleRestoreSettle() {
        settleTask?.cancel()
        settleTask = Task { @MainActor in
            await Task.yield()
            if Task.isCancelled { return }
            applyPendingRestoreIfPossible(metrics: latestMetrics)

            let delays: [Int] = [60, 100, 160, 180]
            for (idx, ms) in delays.enumerated() {
                try? await Task.sleep(for: .milliseconds(ms))
                if Task.isCancelled { return }
                let isFinal = idx == delays.count - 1
                applyPendingRestoreIfPossible(metrics: latestMetrics, force: isFinal)
            }

            pendingRestoreProgress = nil
            restoreAttempts = 0
            hasCompletedInitialSetup = true
            settleTask = nil
        }
    }

    private func persistCurrentProgressIfReady(metrics: DetailScrollMetrics) {
        guard hasCompletedInitialSetup,
              !isResettingToTop,
              pendingRestoreProgress == nil,
              metrics.maxOffset > 1 else { return }
        session?.saveDetailScroll(noteID: noteID, progress: metrics.progress)
    }
}
#endif

/// 独立抽出的分类与标签栏：将标签悬停、聚焦、选中与新增输入状态完全隔离在子视图内，
/// 避免在长文详情页上每次悬停/点按标签都触发整页正文（bodyBlocks / related）重算。
private struct NoteCategoryAndTagsBar: View {
    @Bindable var note: Note
    let categories: [Category]
    let categoryNames: [String]
    let onSave: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(ThemeStore.self) private var theme
    @State private var tagsExpanded = false
    @State private var managingTags = false
    @State private var addingTag = false
    @State private var newTag = ""
    @State private var selectedTag: String?
    @FocusState private var focusedTag: String?
    @FocusState private var addFieldFocused: Bool

    var body: some View {
        let currentCategory = note.category?.name ?? "未分类"
        VStack(alignment: .leading, spacing: 10) {
            // 轻量单行属性条（分类 + 标签入口），减少首屏堆叠卡片把正文挤出视口。
            HStack(spacing: 10) {
                HStack(spacing: 5) {
                    Image(systemName: CategoryVisual.icon(for: currentCategory))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(theme.accentColor(for: colorScheme))
                    Picker("分类", selection: Binding(
                        get: { note.category?.name ?? "未分类" },
                        set: { name in
                            note.category = categories.first { $0.name == name }
                            // 用户手动挪过分类：提议引擎不再动这条笔记。
                            note.manuallyClassified = true
                            LocalOrganizer.rememberCategory(name, sourceURL: note.sourceURL)
                            onSave()
                        })) {
                        ForEach(categoryNames, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .accessibilityLabel("分类")
                }

                Rectangle()
                    .fill(Notion.Palette.hairline)
                    .frame(width: 1, height: 14)

                // 标签（2026-11-16 Claire / Jonas 定）：收起只显示「标签」和数量加 chevron，
                // 不铺芯片；没有标签时写「添加标签」。展开后同大小，不加徽章。
                // Mac 删除用悬停、右键「删除标签」、聚焦后按 Delete、VoiceOver 动作；
                // iPhone / iPad 标签行右侧是「管理」，点了变成「完成」，长按也可以。
                if note.tags.isEmpty {
                    Button {
                        tagsExpanded = true
                        addingTag = true
                        addFieldFocused = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "tag")
                                .font(.system(size: 11))
                            Text("添加标签")
                        }
                        .foregroundStyle(Notion.Palette.secondary)
                    }
                    .buttonStyle(.plain)
                } else {
                    Button {
                        tagsExpanded.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "tag")
                                .font(.system(size: 11))
                                .foregroundStyle(Notion.Palette.secondary)
                            Text("标签")
                                .foregroundStyle(Notion.Palette.ink)
                            Text("\(note.tags.count)")
                                .v2MonospacedMeta()
                                .foregroundStyle(Notion.Palette.secondary)
                            Image(systemName: tagsExpanded ? "chevron.down" : "chevron.right")
                                .font(.caption2)
                                .foregroundStyle(Notion.Palette.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                }

                Spacer(minLength: 4)

                #if !os(macOS)
                if !note.tags.isEmpty {
                    Button(managingTags ? "完成" : "管理") {
                        managingTags.toggle()
                        if managingTags { tagsExpanded = true }
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(theme.accentColor(for: colorScheme))
                }
                #endif
            }
            .font(Notion.Font.secondary)

            if tagsExpanded {
                #if os(macOS)
                FlowLayout(spacing: 8) {
                    ForEach(note.tags, id: \.self) { tag in
                        TagCapsuleItem(
                            tag: tag,
                            isSelectedOrFocused: selectedTag == tag || focusedTag == tag,
                            managingTags: managingTags,
                            onSelect: {
                                selectedTag = tag
                                focusedTag = tag
                            },
                            onRemove: { removeTag(tag) },
                            onLongPressManage: { }
                        )
                        .focusable(true, interactions: .edit)
                        .focusEffectDisabled()
                        .focused($focusedTag, equals: tag)
                        .onDeleteCommand { removeTag(tag) }
                    }
                    addTagControl
                }
                #else
                ScrollView {
                    FlowLayout(spacing: 8) {
                        ForEach(note.tags, id: \.self) { tag in
                            TagCapsuleItem(
                                tag: tag,
                                isSelectedOrFocused: false,
                                managingTags: managingTags,
                                onSelect: { },
                                onRemove: { removeTag(tag) },
                                onLongPressManage: {
                                    managingTags = true
                                    tagsExpanded = true
                                }
                            )
                        }
                        addTagControl
                    }
                }
                .frame(maxHeight: 100)
                #endif
            }

            Divider()
                .overlay(Notion.Palette.hairline.opacity(0.75))
        }
        .onChange(of: note.id) { _, _ in
            selectedTag = nil
            focusedTag = nil
            addingTag = false
            newTag = ""
            managingTags = false
        }
        .onChange(of: tagsExpanded) { _, expanded in
            if !expanded {
                selectedTag = nil
                focusedTag = nil
                addingTag = false
                addFieldFocused = false
            }
        }
        .onChange(of: focusedTag) { oldFocus, newFocus in
            if let newFocus {
                selectedTag = newFocus
            } else if oldFocus != nil {
                selectedTag = nil
            }
        }
    }

    private func addTag() {
        let value = newTag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else {
            newTag = ""
            addingTag = false
            addFieldFocused = false
            return
        }
        // 用户加的写进 userTags；展示用的 tags 由三份名单合成。
        // 之前删掉又亲手加回来的，从屏蔽名单里拿掉。
        note.userTags = OrganizationService.normalize(note.userTags + [value])
        note.suppressedAutoTags.removeAll { $0 == value }
        note.refreshTags()
        newTag = ""
        addingTag = false
        addFieldFocused = false
        onSave()
    }

    private func removeTag(_ tag: String) {
        // 先清理选中/聚焦状态再从集合移除，避免 AppKit 在聚焦视图销毁时出现悬挂响应者。
        if selectedTag == tag { selectedTag = nil }
        if focusedTag == tag { focusedTag = nil }
        // 删掉自己加的，从 userTags 里去掉；删掉自动标签，放进 suppressedAutoTags，
        // 下次整理也不加回。展示用的 tags 由三份名单合成。
        note.userTags.removeAll { $0 == tag }
        if note.autoTags.contains(tag) {
            note.suppressedAutoTags = OrganizationService.normalize(note.suppressedAutoTags + [tag])
        }
        note.refreshTags()
        onSave()
    }

    @ViewBuilder
    private var addTagControl: some View {
        if addingTag {
            TextField("新标签", text: $newTag)
                .font(Notion.Font.secondary)
                .foregroundStyle(Notion.Palette.ink)
                .textFieldStyle(.plain)
                .focused($addFieldFocused)
                .onSubmit { addTag() }
                #if os(macOS)
                .onExitCommand {
                    newTag = ""
                    addingTag = false
                    addFieldFocused = false
                }
                #endif
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .frame(width: 120)
                .background(
                    Capsule().fill(Notion.Palette.ink.opacity(colorScheme == .dark ? 0.10 : 0.06))
                )
                .overlay(
                    Capsule().strokeBorder(theme.accentColor(for: colorScheme).opacity(0.55), lineWidth: 1)
                )
        } else {
            Button {
                addingTag = true
                addFieldFocused = true
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Notion.Palette.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Notion.Palette.ink.opacity(colorScheme == .dark ? 0.08 : 0.06)))
                    .overlay(Capsule().strokeBorder(Notion.Palette.hairline, lineWidth: 0.5))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("添加标签")
        }
    }
}

/// 单个标签胶囊：
/// 1. 保持单一稳定视图层级（用 Glass.identity 替代 if/else 分支），悬停/聚焦绝不销毁重建视图；
/// 2. 始终预留 × 按钮位置，避免胶囊宽度变化引发 FlowLayout 反复重排与悬停抖动；
/// 3. 每个胶囊独立管理自身 isHovered 状态，不干扰相邻胶囊，也不触发详情页重绘。
private struct TagCapsuleItem: View {
    let tag: String
    let isSelectedOrFocused: Bool
    let managingTags: Bool
    let onSelect: () -> Void
    let onRemove: () -> Void
    let onLongPressManage: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(ThemeStore.self) private var theme
    @State private var isHovered = false

    private var isHighlighted: Bool {
        #if os(macOS)
        return isHovered || isSelectedOrFocused
        #else
        return managingTags
        #endif
    }

    private var showDelete: Bool {
        #if os(macOS)
        return isHovered || isSelectedOrFocused
        #else
        return managingTags
        #endif
    }

    var body: some View {
        let highlighted = isHighlighted
        let accent = theme.accentColor(for: colorScheme)

        HStack(spacing: 2) {
            Text(tag)
                .font(Notion.Font.secondary)
                .foregroundStyle(highlighted ? accent : Notion.Palette.ink)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.leading, 12)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
                #if os(macOS)
                .onTapGesture { onSelect() }
                #endif

            // 预留固定 18×18pt 空间，常态隐藏、悬停/聚焦显现，胶囊尺寸全程零变化。
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(highlighted ? accent : Notion.Palette.secondary)
                    .frame(width: 18, height: 18)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .padding(.trailing, 5)
            .opacity(showDelete ? 1 : 0)
            .allowsHitTesting(showDelete)
            .accessibilityHidden(!showDelete)
            .accessibilityLabel("删除标签 \(tag)")
        }
        .background {
            Capsule()
                .fill(
                    highlighted
                        ? accent.opacity(colorScheme == .dark ? 0.22 : 0.14)
                        : Notion.Palette.ink.opacity(colorScheme == .dark ? 0.08 : 0.06)
                )
                .allowsHitTesting(false)
        }
        .appGlassCapsule(
            tint: accent.opacity(colorScheme == .dark ? 0.34 : 0.24),
            interactive: false,
            isEnabled: highlighted
        )
        .overlay {
            Capsule()
                .strokeBorder(
                    highlighted
                        ? accent.opacity(colorScheme == .dark ? 0.85 : 0.72)
                        : Notion.Palette.hairline,
                    lineWidth: highlighted ? 1.2 : 0.5
                )
                .allowsHitTesting(false)
        }
        .shadow(
            color: highlighted ? accent.opacity(colorScheme == .dark ? 0.28 : 0.16) : .clear,
            radius: highlighted ? 6 : 0,
            y: 0
        )
        .contentShape(Capsule())
        #if os(macOS)
        .onHover { hovering in
            isHovered = hovering
        }
        #else
        .onLongPressGesture {
            onLongPressManage()
        }
        #endif
        .contextMenu {
            Button("删除标签", role: .destructive, action: onRemove)
        }
        .accessibilityAction(named: "删除", onRemove)
    }
}

/// 笔记详情提炼舱（克制分级）：
/// 1. 真 AI 提炼（本机模型 / API 改写总结）：启用 .v2NeuralPod 流光提炼舱（全库三处流光限定位之一）；
/// 2. 本地规则原文摘录：降级为普通克制玻璃卡「正文摘录」、默认折叠，不亮流光；
/// 3. 噪音假摘要 / 仅标题或失败：假摘要直接隐藏，仅标题/失败诚实降级为普通提示卡，绝不编造。
struct NoteDistillationPod: View {
    let note: Note
    let isRefetching: Bool
    let editingBody: Bool
    let onEditBody: () -> Void
    let onRefetch: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.modelContext) private var context
    @Environment(ThemeStore.self) private var theme
    @State private var excerptExpanded = false
    @State private var isRedistilling = false
    @State private var redistillNotice: String? = nil

    private var hasConfiguredAPI: Bool {
        APIClient.configured != nil
    }

    private var showsHonestDegradation: Bool {
        note.importStatus == ImportStatus.titleOnly.rawValue ||
        note.importStatus == ImportStatus.failed.rawValue
    }

    var body: some View {
        let display = NoteTextQuality.distillation(for: note)
        Group {
            switch display.tier {
            case .aiSynthesized:
                aiPodCard(display)
            case .localExcerpt:
                localExcerptCard(display)
            case .hidden:
                if showsHonestDegradation {
                    honestDegradationCard
                }
            }
        }
        .onChange(of: note.id) { _, _ in
            excerptExpanded = false
            isRedistilling = false
            redistillNotice = nil
        }
    }

    private func triggerAPIRedistill() {
        guard !isRedistilling, hasConfiguredAPI, !note.isTrashed, !note.body.isEmpty else { return }
        isRedistilling = true
        redistillNotice = nil
        let targetNote = note
        Task { @MainActor in
            let outcome = await OrganizationService.redistillSummary(targetNote)
            try? context.save()
            if targetNote.id == note.id {
                redistillNotice = outcome.fallbackNotice ?? outcome.message
            }
            isRedistilling = false
        }
    }

    private func aiPodCard(_ display: NoteDistillationDisplay) -> some View {
        let accent = theme.accentColor(for: colorScheme)
        let provenance = note.organizationProvenance
        let headerIcon: String
        let headerTitle: String
        let badgeText: String
        let badgeIsGreen: Bool
        switch provenance {
        case .onDevice:
            headerIcon = "sparkles"
            headerTitle = display.tier.tierLabel
            badgeText = "本机模型 · ON-DEVICE"
            badgeIsGreen = true
        case .api(let model):
            headerIcon = "network"
            headerTitle = display.tier.tierLabel
            badgeText = model.isEmpty ? "API · 先抽后写" : "API·\(model) · 先抽后写"
            badgeIsGreen = false
        case .local, .unknown:
            headerIcon = "sparkles"
            headerTitle = display.tier.tierLabel
            badgeText = OrganizationService.onDeviceAvailable ? "ON-DEVICE · 0 CLOUD" : "AI SUMMARY"
            badgeIsGreen = true
        }
        let badgeColor = badgeIsGreen
            ? (colorScheme == .dark ? AppTheme.Semantic.localGreen : Color(hex: 0x15803D))
            : accent

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: headerIcon)
                        .font(.system(size: 12, weight: .semibold))
                    Text(headerTitle)
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(accent)

                Spacer(minLength: 8)

                Text(badgeText)
                    .v2MonospacedMeta()
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(badgeColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        Capsule().fill(badgeColor.opacity(colorScheme == .dark ? 0.14 : 0.10))
                    )
                    .overlay(
                        Capsule().strokeBorder(badgeColor.opacity(0.28), lineWidth: 0.6)
                    )
            }

            if !display.summary.isEmpty {
                HStack(alignment: .top, spacing: 10) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(accent)
                        .frame(width: 2.5)
                    Text(display.summary)
                        .font(Notion.Font.body)
                        .foregroundStyle(colorScheme == .dark ? Color(hex: 0xDCE5F5) : Notion.Palette.ink)
                        .lineSpacing(6)
                        .textSelection(.enabled)
                }
                .fixedSize(horizontal: false, vertical: true)
            }

            if !display.keyPoints.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(display.keyPoints.enumerated()), id: \.offset) { index, point in
                        HStack(alignment: .firstTextBaseline, spacing: 9) {
                            Text(String(format: "%02d", index + 1))
                                .v2MonospacedMeta()
                                .foregroundStyle(accent)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .fill(accent.opacity(colorScheme == .dark ? 0.16 : 0.12))
                                )
                            Text(point)
                                .font(.system(size: 15))
                                .foregroundStyle(Notion.Palette.ink)
                                .lineSpacing(4)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .v2NeuralPod(cornerRadius: 18)
    }

    /// 本地规则摘录：普通克制玻璃卡（无流光），默认折叠只露出 2 行预览，不喧宾夺主。
    private func localExcerptCard(_ display: NoteDistillationDisplay) -> some View {
        let previewText = display.summary.isEmpty ? (display.keyPoints.first ?? "") : display.summary
        let canExpand = !display.keyPoints.isEmpty || previewText.count > 72
        let toggleLabel: String = {
            if excerptExpanded { return "收起" }
            if !display.keyPoints.isEmpty { return "展开 \(display.keyPoints.count) 条" }
            return "展开"
        }()

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: "text.quote")
                        .font(.system(size: 11, weight: .semibold))
                    Text(note.noteSourceKind == .document ? "本地分段摘录" : display.tier.tierLabel)
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(Notion.Palette.secondary)

                Text("本地规则 · LOCAL")
                    .v2MonospacedMeta()
                    .foregroundStyle(Notion.Palette.tertiary)

                Spacer(minLength: 8)

                if !note.isTrashed && !note.body.isEmpty {
                    Button {
                        triggerAPIRedistill()
                    } label: {
                        HStack(spacing: 4) {
                            if isRedistilling {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 10, weight: .semibold))
                            }
                            Text(isRedistilling ? "提炼中…" : "API 提炼")
                                .font(Notion.Font.caption.weight(.medium))
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(isRedistilling || !hasConfiguredAPI)
                    .help(hasConfiguredAPI ? "基于原文证据句（先抽后写）升级为真 AI 提炼，不改动正文" : "在设置里填写 API Key 后，可基于原文证据句升级为真 AI 提炼")
                }

                if canExpand {
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            excerptExpanded.toggle()
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Text(toggleLabel)
                                .font(Notion.Font.caption)
                            Image(systemName: excerptExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .foregroundStyle(Notion.Palette.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }

            if let redistillNotice, !redistillNotice.isEmpty {
                Text(redistillNotice)
                    .font(Notion.Font.caption)
                    .foregroundStyle(Notion.Palette.tertiary)
            }

            if !excerptExpanded {
                if !previewText.isEmpty {
                    Text(previewText)
                        .font(Notion.Font.secondary)
                        .foregroundStyle(Notion.Palette.secondary)
                        .lineSpacing(4)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                if !display.summary.isEmpty {
                    Text(display.summary)
                        .font(Notion.Font.secondary)
                        .foregroundStyle(Notion.Palette.ink)
                        .lineSpacing(5)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if !display.keyPoints.isEmpty {
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(Array(display.keyPoints.enumerated()), id: \.offset) { index, point in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(String(format: "%02d", index + 1))
                                    .v2MonospacedMeta()
                                    .foregroundStyle(Notion.Palette.tertiary)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1.5)
                                    .background(
                                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                                            .fill(Notion.Palette.ink.opacity(colorScheme == .dark ? 0.08 : 0.05))
                                    )
                                Text(point)
                                    .font(Notion.Font.secondary)
                                    .foregroundStyle(Notion.Palette.secondary)
                                    .lineSpacing(4)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .v2GlassCard(cornerRadius: 14)
    }

    private var honestDegradationCard: some View {
        let isVideo = note.noteSourceKind == .video
        let isDocument = note.noteSourceKind == .document
        let isFailed = note.importStatus == ImportStatus.failed.rawValue
        let toneColor: Color = isVideo
            ? AppTheme.Semantic.videoPurple
            : (isFailed ? Notion.Palette.secondary : AppTheme.Semantic.partialAmber)
        let iconName = isVideo
            ? "play.rectangle"
            : (isDocument ? "doc.text" : (isFailed ? "exclamationmark.circle" : "exclamationmark.triangle"))
        let headline = isVideo
            ? "视频链接 · 仅保存标题与简介"
            : (isDocument
                ? "PDF 文档 · 未提取到文字"
                : (isFailed ? "未抓到页面正文" : "仅抓到标题 · 未获取全文"))
        let detail = isVideo
            ? "当前版本不自动转录视频内容，也不臆测编造摘要。"
            : (isDocument
                ? "已诚实保留文档记录，未提取到可整理的正文文字，不编造摘要。"
                : (isFailed ? "已诚实保留原始链接，未生成编造摘要。" : "受限于来源页面结构或登录墙，未自动生成臆测摘要。"))

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: iconName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(toneColor)
                Text(headline)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Notion.Palette.ink)
                Spacer()
                Text(note.importStatus)
                    .v2MonospacedMeta()
                    .foregroundStyle(toneColor)
            }
            Text(detail)
                .font(Notion.Font.secondary)
                .foregroundStyle(Notion.Palette.secondary)
            if !note.snapshotRemark.isEmpty {
                Text(note.snapshotRemark)
                    .font(Notion.Font.caption)
                    .foregroundStyle(Notion.Palette.tertiary)
            }
            if !note.isTrashed {
                HStack(spacing: 8) {
                    Button {
                        onEditBody()
                    } label: {
                        Label("编辑补全正文", systemImage: "square.and.pencil")
                            .font(Notion.Font.secondary)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(editingBody)

                    if !note.sourceURL.isEmpty {
                        Button {
                            onRefetch()
                        } label: {
                            Label(isRefetching ? "抓取中…" : "重新抓取", systemImage: "arrow.clockwise")
                                .font(Notion.Font.secondary)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isRefetching || editingBody)
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .v2GlassCard(cornerRadius: 16)
    }
}

/// 详情页「为什么保存」虚线备注卡（暗色下无白底刺眼框，输入即时落盘）。
struct NoteReasonCard: View {
    @Binding var reason: String
    @Environment(\.colorScheme) private var colorScheme
    @Environment(ThemeStore.self) private var theme

    var body: some View {
        let accent = theme.accentColor(for: colorScheme)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                HStack(spacing: 5) {
                    Image(systemName: "quote.bubble")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(accent)
                    Text("为什么保存")
                        .font(Notion.Font.secondary)
                        .foregroundStyle(Notion.Palette.secondary)
                }
                Spacer()
                Text("个人备注 · 自动保存")
                    .v2MonospacedMeta()
                    .foregroundStyle(Notion.Palette.tertiary)
            }

            ZStack(alignment: .topLeading) {
                if reason.isEmpty {
                    Text("写下保存这条笔记的原因、灵感或下一步行动…")
                        .font(Notion.Font.body)
                        .foregroundStyle(Notion.Palette.tertiary)
                        .padding(.top, 8)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $reason)
                    .font(Notion.Font.body)
                    .foregroundStyle(Notion.Palette.ink)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 88)
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(
                        colorScheme == .dark
                            ? Color(hex: AppTheme.V2DarkHex.surface).opacity(0.48)
                            : Notion.Palette.sidebarBackground
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        colorScheme == .dark ? accent.opacity(0.28) : Notion.Palette.hairline,
                        style: StrokeStyle(lineWidth: 1, dash: [5, 4])
                    )
            )
        }
    }
}

/// 详情页底部紧凑操作栏（收藏 / 置顶 / 导出 Markdown / 垃圾桶操作）。
struct NoteDetailActionBar: View {
    @Bindable var note: Note
    let onExportMarkdown: () -> Void
    let onRestore: () -> Void
    let onRequestDelete: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(ThemeStore.self) private var theme

    var body: some View {
        let accent = theme.accentColor(for: colorScheme)
        FlowLayout(spacing: 8) {
            Button {
                note.favorite.toggle()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: note.favorite ? "star.fill" : "star")
                        .font(.system(size: 12, weight: .semibold))
                    Text(note.favorite ? "已收藏" : "收藏")
                        .font(Notion.Font.secondary)
                }
                .foregroundStyle(note.favorite ? AppTheme.Semantic.partialAmber : Notion.Palette.ink)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(
                    Capsule().fill(
                        note.favorite
                            ? AppTheme.Semantic.partialAmber.opacity(colorScheme == .dark ? 0.16 : 0.12)
                            : Notion.Palette.ink.opacity(colorScheme == .dark ? 0.07 : 0.05)
                    )
                )
            }
            .buttonStyle(.plain)

            Button {
                note.pinned.toggle()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: note.pinned ? "pin.fill" : "pin")
                        .font(.system(size: 12, weight: .semibold))
                    Text(note.pinned ? "已置顶" : "置顶")
                        .font(Notion.Font.secondary)
                }
                .foregroundStyle(note.pinned ? accent : Notion.Palette.ink)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(
                    Capsule().fill(
                        note.pinned
                            ? accent.opacity(colorScheme == .dark ? 0.16 : 0.12)
                            : Notion.Palette.ink.opacity(colorScheme == .dark ? 0.07 : 0.05)
                    )
                )
            }
            .buttonStyle(.plain)

            Button(action: onExportMarkdown) {
                HStack(spacing: 5) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 12, weight: .semibold))
                    Text("导出 Markdown")
                        .font(Notion.Font.secondary)
                }
                .foregroundStyle(Notion.Palette.ink)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(
                    Capsule().fill(Notion.Palette.ink.opacity(colorScheme == .dark ? 0.07 : 0.05))
                )
            }
            .buttonStyle(.plain)

            if note.isTrashed {
                Button("恢复", action: onRestore)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                Button("彻底删除", role: .destructive, action: onRequestDelete)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            } else {
                Button(role: .destructive, action: onRequestDelete) {
                    HStack(spacing: 5) {
                        Image(systemName: "trash")
                            .font(.system(size: 12, weight: .semibold))
                        Text("删除这条笔记")
                            .font(Notion.Font.secondary)
                    }
                    .foregroundStyle(Color.red)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(
                        Capsule().fill(Color.red.opacity(colorScheme == .dark ? 0.14 : 0.08))
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .v2GlassCard(cornerRadius: 14)
    }
}

// ImportView 与 SettingsView 已拆分至 CaptureWorkspaceView.swift 与 SettingsWorkspaceView.swift。

/// 分类提议（2026-11-16，他亲口「你来做」）：未分类里同一主题攒到 5 条，
/// 出一条可确认的提议。主题按标签聚：一个标签出现在 5 条及以上未分类笔记上，
/// 就是一个主题。一次只出一条横幅（条数最多那组）。
struct CategorySuggestion: Identifiable {
    let id: String
    let theme: String
    let noteCount: Int
    let targetCategoryName: String
    let isNewCategory: Bool
    let noteIDs: [UUID]
}

enum SuggestionService {
    static let threshold = 5
    private static let dismissalsKey = "suggestion.dismissals"

    /// 从未分类笔记里找一个提议。没有够 5 条的主题、或都被关掉了，返回 nil。
    static func suggestion(notes: [Note]) -> CategorySuggestion? {
        let uncategorized = notes.filter {
            ($0.category?.name ?? "未分类") == "未分类" && !$0.manuallyClassified
        }
        guard !uncategorized.isEmpty else { return nil }
        var groups: [String: [Note]] = [:]
        for note in uncategorized {
            // 噪音标签（虚词、单字母、纯数字、网址残片）不成主题。
            for tag in note.tags where !OrganizationService.isNoiseTag(tag) {
                groups[tag, default: []].append(note)
            }
        }
        let ranked = groups.filter { $0.value.count >= threshold }
            .sorted { ($0.value.count, $0.key) > ($1.value.count, $1.key) }
        let dismissals = dismissals()
        let categoryNames = Set(notes.compactMap { $0.category?.name })
        for (theme, group) in ranked {
            let dismissedAt = dismissals[theme] ?? 0
            // 关掉后不再反复弹，除非后来又多攒 5 条。
            guard group.count >= dismissedAt + threshold else { continue }
            let target = similarCategory(for: theme, categoryNames: categoryNames, notes: notes)
            return CategorySuggestion(
                id: theme, theme: theme, noteCount: group.count,
                targetCategoryName: target.name, isNewCategory: target.isNew,
                noteIDs: group.map(\.id))
        }
        return nil
    }

    /// 相近分类：先看分类名里有没有主题词；再看主题词是不是某分类里笔记的常见标签；
    /// 都没有，就提议新建一个以主题词命名的分类。
    private static func similarCategory(for theme: String, categoryNames: Set<String>, notes: [Note]) -> (name: String, isNew: Bool) {
        let lower = theme.lowercased()
        for name in categoryNames where name != "未分类" {
            if name.lowercased().contains(lower) || lower.contains(name.lowercased()) {
                return (name, false)
            }
        }
        var counts: [String: Int] = [:]
        for note in notes {
            guard let name = note.category?.name, name != "未分类" else { continue }
            if note.tags.contains(theme) { counts[name, default: 0] += 1 }
        }
        if let best = counts.filter({ $0.value >= 3 }).max(by: { $0.value < $1.value }) {
            return (best.key, false)
        }
        return (theme, true)
    }

    /// 确认：建分类（没有才建，已有的按名字复用，不建重名），
    /// 只移动确认时仍在「未分类」、且没被手动分过类的笔记。
    static func confirm(_ suggestion: CategorySuggestion, notes: [Note], context: ModelContext) {
        let existing = (try? context.fetch(FetchDescriptor<Category>())) ?? []
        let target: Category
        if let found = existing.first(where: { $0.name == suggestion.targetCategoryName }) {
            target = found
        } else {
            target = Category(name: suggestion.targetCategoryName)
            context.insert(target)
        }
        for id in suggestion.noteIDs {
            guard let note = notes.first(where: { $0.id == id }),
                  (note.category?.name ?? "未分类") == "未分类",
                  !note.manuallyClassified else { continue }
            note.category = target
            note.updatedAt = Date()
        }
        do { try context.save() } catch { }
    }

    /// 关掉：记下这组主题关掉时的条数；攒够再 5 条之前不再弹。
    static func dismiss(_ suggestion: CategorySuggestion) {
        var d = dismissals()
        d[suggestion.theme] = suggestion.noteCount
        UserDefaults.standard.set(d, forKey: dismissalsKey)
    }

    private static func dismissals() -> [String: Int] {
        UserDefaults.standard.dictionary(forKey: dismissalsKey) as? [String: Int] ?? [:]
    }
}

/// 列表栏顶部、粘贴框下方一条可确认、可关掉的提示（不用模态框 / 弹窗 / sheet）。
// 分类提议（2026-11-23 Notion 式改版）：不再是玻璃横幅，只是一行小字 + 两个文字按钮。
struct SuggestionBannerView: View {
    let suggestion: CategorySuggestion
    let onConfirm: () -> Void
    let onDismiss: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(ThemeStore.self) private var theme

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles")
                .font(.caption)
                .foregroundStyle(theme.accentColor(for: colorScheme))
            Text(suggestionText)
                .font(Notion.Font.secondary)
                .foregroundStyle(Notion.Palette.secondary)
                .lineLimit(2)
            Spacer()
            Button("确认", action: onConfirm)
                .buttonStyle(.bordered)
                .controlSize(.small)
            Button("关掉", action: onDismiss)
                .buttonStyle(.plain)
                .font(Notion.Font.caption)
                .foregroundStyle(Notion.Palette.tertiary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .v2GlassCard(cornerRadius: 12)
    }

    private var suggestionText: String {
        if suggestion.isNewCategory {
            return "未分类里有 \(suggestion.noteCount) 条关于「\(suggestion.theme)」的内容，建议新建分类「\(suggestion.targetCategoryName)」。"
        }
        return "未分类里有 \(suggestion.noteCount) 条关于「\(suggestion.theme)」的内容，建议归入「\(suggestion.targetCategoryName)」。"
    }
}
