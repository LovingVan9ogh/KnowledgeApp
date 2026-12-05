#if os(iOS)
import SwiftUI
import SwiftData
import Observation
import UIKit
import UniformTypeIdentifiers

/// iOS 跨折叠/展开共享会话状态（2026-12-03 阶段 1）：
/// 挂在 `IOSRootView` 上，不随 `horizontalSizeClass` 在 `.compact` 与 `.regular` 间切换而销毁，
/// 保证当前打开的笔记、筛选条件、搜索词、侧栏选择与列表滚动锚点全程不丢失、不重置。
@MainActor
@Observable
final class IOSLibrarySessionState {
    var search: String = ""
    var categoryName: String? = nil
    var tag: String? = nil
    var source: String? = nil
    var favoritesOnly: Bool = false
    var showingTrash: Bool = false
    var showingAsk: Bool = false
    var showingGraph: Bool = false
    var sidebarSelection: String? = "all"

    /// 当前打开的笔记 ID（展开态 detail 与折叠态 NavigationStack 双向同步）。
    var selectedNoteID: UUID? = nil
    /// 折叠态 NavigationStack 路由栈，保存当前打开的笔记 ID。
    var compactNavigationPath: [UUID] = []
    /// 列表滚动位置锚点（优先记录当前打开或顶部可见的笔记 ID）。
    var listScrollAnchorNoteID: UUID? = nil
    /// 详情正文滚动位置（跨折叠/展开共享，不随尺寸分支销毁）：
    /// 记录当前阅读笔记的 ID 与归一化纵向进度（0...1），换屏宽后按新内容高度等比还原；
    /// 使用 @ObservationIgnored 避免正文滚动时触发外层视图重绘。
    @ObservationIgnored var detailScrollNoteID: UUID? = nil
    @ObservationIgnored var detailScrollProgress: Double = 0

    /// 折叠态底栏当前页签（0 = 库，1 = 收录，2 = 设置）。
    var compactTab: Int = 0
    /// 展开态分栏可见策略（由系统随屏幕宽度自适应双栏/三栏）。
    var columnVisibility: NavigationSplitViewVisibility = .automatic

    var noFilters: Bool {
        search.isEmpty && categoryName == nil && tag == nil && source == nil && !favoritesOnly
    }

    var sidebarTitle: String {
        if showingAsk { return "问知识库" }
        if showingGraph { return "神经知识星图" }
        if showingTrash { return "垃圾桶" }
        if favoritesOnly { return "收藏" }
        return categoryName ?? "库"
    }

    func selectSidebar(_ value: String?) {
        sidebarSelection = value
        showingAsk = value == "ask"
        showingGraph = value == "graph"
        showingTrash = value == "trash"
        favoritesOnly = value == "fav"
        if let value, value.hasPrefix("cat:") {
            categoryName = String(value.dropFirst(4))
        } else {
            categoryName = nil
        }
        if showingTrash {
            selectedNoteID = nil
            compactNavigationPath.removeAll()
            clearDetailScroll()
        }
    }

    func selectCategoryChip(category: String?, favorites: Bool, trash: Bool) {
        categoryName = category
        favoritesOnly = favorites
        showingTrash = trash
        showingAsk = false
        showingGraph = false
        if trash {
            sidebarSelection = "trash"
            selectedNoteID = nil
            compactNavigationPath.removeAll()
            clearDetailScroll()
        } else if favorites {
            sidebarSelection = "fav"
        } else if let category {
            sidebarSelection = "cat:\(category)"
        } else {
            sidebarSelection = "all"
        }
    }

    func openNote(_ id: UUID) {
        if selectedNoteID != id {
            clearDetailScroll(ifNotMatching: id)
        }
        selectedNoteID = id
        listScrollAnchorNoteID = id
        compactTab = 0
        showingAsk = false
        showingGraph = false
        if sidebarSelection == "ask" || sidebarSelection == "graph" || sidebarSelection == "trash" {
            sidebarSelection = "all"
            showingTrash = false
        }
        if compactNavigationPath.last != id {
            compactNavigationPath = [id]
        }
    }

    /// 记录指定笔记的详情正文滚动进度（仅在确实处于当前选中笔记时写入）。
    func saveDetailScroll(noteID: UUID, progress: Double) {
        guard selectedNoteID == noteID else { return }
        detailScrollNoteID = noteID
        detailScrollProgress = min(1, max(0, progress))
    }

    /// 取出指定笔记跨尺寸切换前保存的滚动进度；若是另一条笔记或处于顶部则返回 nil。
    func savedDetailScrollProgress(for noteID: UUID) -> Double? {
        guard detailScrollNoteID == noteID, detailScrollProgress > 0.001 else { return nil }
        return detailScrollProgress
    }

    /// 切换笔记或返回列表时清理旧详情滚动位置，保留“点开一张笔记必须从头看”。
    func clearDetailScroll(ifNotMatching keepNoteID: UUID? = nil) {
        if let keepNoteID, detailScrollNoteID == keepNoteID { return }
        detailScrollNoteID = nil
        detailScrollProgress = 0
    }

    /// 折叠态 NavigationStack 变化时同步展开态选中项与滚动锚点。
    func syncFromCompactPath() {
        if let topID = compactNavigationPath.last {
            if selectedNoteID != topID {
                selectedNoteID = topID
                clearDetailScroll(ifNotMatching: topID)
            }
            listScrollAnchorNoteID = topID
        } else if selectedNoteID != nil {
            selectedNoteID = nil
            clearDetailScroll()
        }
    }

    /// 展开态列表选中笔记变化时同步折叠态导航栈与滚动锚点。
    func syncFromRegularSelection() {
        if let id = selectedNoteID {
            listScrollAnchorNoteID = id
            compactTab = 0
            showingAsk = false
            showingGraph = false
            if sidebarSelection == "ask" || sidebarSelection == "graph" {
                sidebarSelection = "all"
            }
            if compactNavigationPath.last != id {
                compactNavigationPath = [id]
            }
            clearDetailScroll(ifNotMatching: id)
        } else {
            if !compactNavigationPath.isEmpty {
                compactNavigationPath.removeAll()
            }
            clearDetailScroll()
        }
    }
}

/// iPhone / iPhone Duo 折叠屏 / iPad 统一自适应外壳：
/// 按 `horizontalSizeClass` 切换布局（不写死任何机型尺寸）：
/// - `.compact`（折叠态 / 普通竖屏 iPhone）：保持现有单栏 TabView 布局；
/// - `.regular`（展开态 / 宽屏 iPad）：进入 NavigationSplitView（左侧 11 分类＋智能视图、中间列表、右侧限宽详情）。
struct IOSRootView: View {
    @Environment(CaptureController.self) private var capture
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var session = IOSLibrarySessionState()

    private var isRegular: Bool {
        horizontalSizeClass == .regular
    }

    var body: some View {
        ZStack {
            // 始终保留 CompactPhoneRootView 的 TabView / UITabBar 壳层不被销毁：
            // iOS 27 UIKit 的 _UITabButton 持有 `unowned tabBar: UITabBar`（位于 badgeView 字段之前），
            // 若在 .compact <-> .regular 切换时直接卸载 TabView，辅助功能（AXCoreUtilities）通过反射读取
            // 旧 _UITabButton 的 badgeView 时会命中已释放的 unowned tabBar 导致 SIGABRT。
            // 展开态时仅卸载 Tab 内部重视图并隐藏/屏蔽点击与辅助功能，折叠回 .compact 时重新挂载以正常触发滚动恢复。
            CompactPhoneRootView(session: session, isActive: !isRegular)
                .environment(\.horizontalSizeClass, .compact)
                .opacity(isRegular ? 0 : 1)
                .allowsHitTesting(!isRegular)
                .accessibilityHidden(isRegular)

            if isRegular {
                RegularSplitRootView(session: session)
            }
        }
        .environment(session)
        .onChange(of: capture.selectedNoteID) { _, id in
            if let id, id != session.selectedNoteID {
                session.openNote(id)
            }
        }
        .onChange(of: session.selectedNoteID) { _, id in
            if capture.selectedNoteID != id {
                capture.selectedNoteID = id
            }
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
}

// MARK: - 折叠态 / 窄屏（horizontalSizeClass == .compact）：保持现有 iPhone 单栏布局

private struct CompactPhoneRootView: View {
    @Bindable var session: IOSLibrarySessionState
    let isActive: Bool

    var body: some View {
        TabView(selection: $session.compactTab) {
            Group {
                if isActive {
                    PhoneLibraryView(session: session)
                } else {
                    Color.clear
                }
            }
            .tabItem { Label("库", systemImage: "square.stack") }
            .tag(0)

            Group {
                if isActive {
                    PhoneCapturePage(onOpenSettings: { session.compactTab = 2 })
                } else {
                    Color.clear
                }
            }
            .tabItem { Label("收录", systemImage: "plus") }
            .tag(1)

            Group {
                if isActive {
                    SettingsView()
                } else {
                    Color.clear
                }
            }
            .tabItem { Label("设置", systemImage: "gearshape") }
            .tag(2)
        }
    }
}

private struct PhoneLibraryView: View {
    @Bindable var session: IOSLibrarySessionState
    @Query private var notes: [Note]
    @Environment(\.modelContext) private var context
    @State private var confirmEmptyTrash = false
    @State private var suggestionEpoch = 0
    // 2026-11-17：取消搜索后列表偶发不刷新（与 Mac 同款），搜索词从非空变回空时强制重建列表。
    @State private var listEpoch = 0
    @State private var visibleRowIDs: Set<UUID> = []
    @State private var isRestoringScroll = false

    private var isProMember: Bool { ProEntitlementStore.shared.isPro }

    private var activeNotes: [Note] { notes.filter { !$0.isTrashed } }

    private var trashNotes: [Note] { IOSLibraryFilter.trashed(notes, search: session.search) }

    private var filteredNotes: [Note] {
        IOSLibraryFilter.filtered(
            notes,
            search: session.search,
            categoryName: session.categoryName,
            tag: session.tag,
            source: session.source,
            favoritesOnly: session.favoritesOnly
        )
    }

    /// 分类提议（一次一条）：suggestionEpoch 只用来在确认 / 关掉后强制重算一次。
    private var categorySuggestion: CategorySuggestion? {
        let _ = suggestionEpoch
        return SuggestionService.suggestion(notes: activeNotes)
    }

    var body: some View {
        NavigationStack(path: $session.compactNavigationPath) {
            VStack(spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        categoryChip("全部", selected: session.categoryName == nil && !session.showingTrash && !session.favoritesOnly) {
                            session.selectCategoryChip(category: nil, favorites: false, trash: false)
                        }
                        if session.favoritesOnly && !session.showingTrash {
                            categoryChip("收藏", selected: true) {
                                session.selectCategoryChip(category: nil, favorites: false, trash: false)
                            }
                        }
                        ForEach(Category.usedNames(notes: notes), id: \.self) { name in
                            categoryChip(name, selected: session.categoryName == name && !session.showingTrash) {
                                session.selectCategoryChip(category: name, favorites: false, trash: false)
                            }
                        }
                        categoryChip("垃圾桶", selected: session.showingTrash) {
                            session.selectCategoryChip(category: nil, favorites: false, trash: true)
                        }
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                }
                if !session.showingTrash, session.noFilters, let suggestion = categorySuggestion {
                    SuggestionBannerView(suggestion: suggestion) {
                        SuggestionService.confirm(suggestion, notes: activeNotes, context: context)
                        suggestionEpoch += 1
                    } onDismiss: {
                        SuggestionService.dismiss(suggestion)
                        suggestionEpoch += 1
                    }
                }
                if session.showingTrash {
                    TrashNotesList(notes: trashNotes)
                        .overlay {
                            if trashNotes.isEmpty {
                                ContentUnavailableView("垃圾桶是空的", systemImage: "trash")
                            }
                        }
                } else {
                    ScrollViewReader { proxy in
                        List {
                            if session.noFilters {
                                TimelineView(.periodic(from: .now, by: 60)) { timeline in
                                    let items = IOSLibraryFilter.dailyItems(notes: notes.filter { !$0.isTrashed }, now: timeline.date)
                                    if !items.isEmpty {
                                        Section("那天的笔记") {
                                            ForEach(items, id: \.note.id) { item in
                                                NavigationLink(value: item.note.id) {
                                                    VStack(alignment: .leading) {
                                                        Text(item.label).font(.caption).foregroundStyle(.secondary)
                                                        Text(item.note.title)
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                            Section("笔记") {
                                ForEach(filteredNotes) { note in
                                    NavigationLink(value: note.id) {
                                        IOSNoteRow(note: note, search: session.search)
                                    }
                                    .id(note.id)
                                    .onAppear {
                                        visibleRowIDs.insert(note.id)
                                        updateScrollAnchorIfReady()
                                    }
                                    .onDisappear {
                                        visibleRowIDs.remove(note.id)
                                        updateScrollAnchorIfReady()
                                    }
                                }
                                .onDelete { offsets in
                                    for item in offsets.map({ filteredNotes[$0] }) {
                                        TrashService.trash(item)
                                    }
                                    try? context.save()
                                }
                            }
                        }
                        .id(listEpoch)
                        .listStyle(.insetGrouped)
                        .overlay {
                            if filteredNotes.isEmpty {
                                ContentUnavailableView(
                                    session.search.isEmpty ? "暂无笔记" : "没有匹配的笔记",
                                    systemImage: session.search.isEmpty ? "square.stack" : "magnifyingglass"
                                )
                            }
                        }
                        .onAppear {
                            restoreScrollPosition(using: proxy)
                        }
                    }
                }
            }
            .navigationTitle("库")
            .searchable(text: $session.search, prompt: "搜索标题、正文、标签")
            .onChange(of: session.search) { old, new in
                if !old.isEmpty && new.isEmpty { listEpoch += 1 }
            }
            .onChange(of: session.compactNavigationPath) { _, _ in
                session.syncFromCompactPath()
            }
            .navigationDestination(for: UUID.self) { noteID in
                if let note = notes.first(where: { $0.id == noteID }) {
                    NoteDetailView(note: note)
                } else {
                    ContentUnavailableView("笔记不存在", systemImage: "doc.text")
                }
            }
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    NavigationLink {
                        SelfGrowthWorkspaceView()
                    } label: {
                        Label("自生长", systemImage: "leaf.arrow.triangle.circlepath")
                    }
                    if isProMember {
                        NavigationLink {
                            FactCheckView(onOpenSettings: { session.compactTab = 2 })
                        } label: {
                            Label("核实", systemImage: "checkmark.shield")
                        }
                    }
                    NavigationLink("问答") { QuestionView() }
                    if session.showingTrash {
                        Button("清空", role: .destructive) { confirmEmptyTrash = true }
                            .disabled(trashNotes.isEmpty)
                    }
                }
            }
            .alert("清空垃圾桶？", isPresented: $confirmEmptyTrash) {
                Button("彻底删除", role: .destructive) {
                    for note in trashNotes { context.delete(note) }
                    try? context.save()
                }
                Button("取消", role: .cancel) { }
            } message: {
                Text("共 \(trashNotes.count) 条，真的就没有了，找不回来了。")
            }
        }
    }

    private func updateScrollAnchorIfReady() {
        guard !isRestoringScroll, !visibleRowIDs.isEmpty else { return }
        if let topVisible = filteredNotes.first(where: { visibleRowIDs.contains($0.id) }) {
            session.listScrollAnchorNoteID = topVisible.id
        }
    }

    private func restoreScrollPosition(using proxy: ScrollViewProxy) {
        guard let anchor = session.listScrollAnchorNoteID,
              filteredNotes.contains(where: { $0.id == anchor }) else { return }
        isRestoringScroll = true
        Task { @MainActor in
            await Task.yield()
            proxy.scrollTo(anchor, anchor: anchor == session.selectedNoteID ? .center : .top)
            try? await Task.sleep(for: .milliseconds(120))
            isRestoringScroll = false
        }
    }

    private func categoryChip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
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

private struct PhoneCapturePage: View {
    var onOpenSettings: () -> Void
    private var isProMember: Bool { ProEntitlementStore.shared.isPro }

    var body: some View {
        NavigationStack {
            CaptureComposer(showsDismiss: false)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .navigationTitle("收录")
                .toolbar {
                    if isProMember {
                        ToolbarItem(placement: .topBarLeading) {
                            NavigationLink {
                                FactCheckView(onOpenSettings: onOpenSettings)
                            } label: {
                                Label("核实真假", systemImage: "checkmark.shield")
                            }
                        }
                    }
                }
        }
    }
}

// MARK: - 展开态 / 宽屏（horizontalSizeClass == .regular）：左侧 11 分类＋智能视图 / 中间列表 / 右侧限宽详情

private struct RegularSplitRootView: View {
    @Bindable var session: IOSLibrarySessionState
    @Query private var notes: [Note]
    @Environment(\.modelContext) private var context
    @Environment(CaptureController.self) private var capture
    @State private var capturing = false
    @State private var showingSelfGrowth = false
    @State private var showingFactCheck = false
    @State private var showingSettings = false
    @State private var suggestionEpoch = 0
    // 2026-11-17：取消搜索后列表偶发不刷新（与 Mac 同款），搜索词从非空变回空时强制重建列表。
    @State private var listEpoch = 0
    @State private var clearCategory: String?
    @State private var confirmEmptyTrash = false
    @State private var visibleRowIDs: Set<UUID> = []
    @State private var isRestoringScroll = false

    private var isProMember: Bool { ProEntitlementStore.shared.isPro }

    private var activeNotes: [Note] { notes.filter { !$0.isTrashed } }

    private var trashNotes: [Note] { IOSLibraryFilter.trashed(notes, search: session.search) }

    private var filteredNotes: [Note] {
        IOSLibraryFilter.filtered(
            notes,
            search: session.search,
            categoryName: session.categoryName,
            tag: session.tag,
            source: session.source,
            favoritesOnly: session.favoritesOnly
        )
    }

    /// 分类提议（一次一条）：suggestionEpoch 只用来在确认 / 关掉后强制重算一次。
    private var categorySuggestion: CategorySuggestion? {
        let _ = suggestionEpoch
        return SuggestionService.suggestion(notes: activeNotes)
    }

    /// 某分类下在库笔记的条数（不含垃圾桶）：侧栏、右键菜单、确认框三处共用，
    /// 抽成函数免得同一条 filter 闭包在侧栏表达式里写三遍、把类型检查拖超时。
    private func categoryCount(_ name: String) -> Int {
        activeNotes.filter { ($0.category?.name ?? "未分类") == name }.count
    }

    /// 左侧边栏：复用 Mac 版「智能视图 + 11 个分类」结构与深色科技风语义背景。
    private var regularSidebarView: some View {
        List(selection: Binding(
            get: { session.sidebarSelection },
            set: { session.selectSidebar($0) }
        )) {
            Section(header: Text("智能视图").font(Notion.Font.sectionLabel).foregroundStyle(Notion.Palette.tertiary)) {
                SidebarCategoryRow(name: "全部笔记", icon: "books.vertical", count: activeNotes.count).tag("all")
                SidebarCategoryRow(name: "收藏", icon: "star", count: activeNotes.filter { $0.favorite }.count).tag("fav")
                SidebarCategoryRow(name: "问知识库", icon: "sparkles", count: activeNotes.count, badgeText: "问答").tag("ask")
                SidebarCategoryRow(name: "神经知识星图", icon: "point.3.connected.trianglepath.dotted", count: activeNotes.count, badgeText: "星图").tag("graph")
                SidebarCategoryRow(name: "垃圾桶", icon: "trash", count: trashNotes.count).tag("trash")
            }
            Section(header: Text("11 个分类").font(Notion.Font.sectionLabel).foregroundStyle(Notion.Palette.tertiary)) {
                ForEach(Category.usedNames(notes: notes), id: \.self) { name in
                    SidebarCategoryRow(
                        name: name,
                        icon: CategoryVisual.icon(for: name),
                        count: categoryCount(name),
                        locked: name == "未分类"
                    )
                    .tag("cat:" + name)
                    .contextMenu {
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
        .navigationTitle("库")
        .safeAreaInset(edge: .bottom) {
            Button {
                showingSettings = true
            } label: {
                Label("设置", systemImage: "gearshape")
                    .font(Notion.Font.sidebarName)
                    .foregroundStyle(Notion.Palette.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
            }
            .buttonStyle(.plain)
            .padding(.bottom, 8)
            .background(Notion.Palette.sidebarBackground)
        }
        .alert("将「\(clearCategory ?? "")」的笔记移到垃圾桶？", isPresented: Binding(
            get: { clearCategory != nil },
            set: { if !$0 { clearCategory = nil } }
        )) {
            Button("移到垃圾桶", role: .destructive) {
                if let name = clearCategory {
                    for note in activeNotes where (note.category?.name ?? "未分类") == name {
                        TrashService.trash(note)
                    }
                    try? context.save()
                }
                clearCategory = nil
            }
            Button("取消", role: .cancel) { clearCategory = nil }
        } message: {
            Text("共 \(categoryCount(clearCategory ?? "")) 条笔记会进入垃圾桶，\(TrashService.retentionText)，期间可以在垃圾桶里恢复。分类本身会保留。")
        }
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $session.columnVisibility) {
            regularSidebarView
                .navigationSplitViewColumnWidth(min: 200, ideal: 228, max: 268)
        } content: {
            Group {
                if session.showingTrash {
                    VStack(spacing: 0) {
                        HStack {
                            Text("垃圾桶里的笔记\(TrashService.retentionText)。")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        TrashNotesList(notes: trashNotes)
                            .overlay {
                                if trashNotes.isEmpty {
                                    ContentUnavailableView("垃圾桶是空的", systemImage: "trash")
                                }
                            }
                    }
                    .navigationTitle("垃圾桶")
                    .searchable(text: $session.search, prompt: "搜索标题、正文、标签")
                    .toolbar {
                        ToolbarItem {
                            Button("清空垃圾桶", role: .destructive) { confirmEmptyTrash = true }
                                .disabled(trashNotes.isEmpty)
                        }
                    }
                    .alert("清空垃圾桶？", isPresented: $confirmEmptyTrash) {
                        Button("彻底删除", role: .destructive) {
                            for note in trashNotes { context.delete(note) }
                            try? context.save()
                        }
                        Button("取消", role: .cancel) { }
                    } message: {
                        Text("共 \(trashNotes.count) 条，真的就没有了，找不回来了。")
                    }
                } else {
                    VStack(spacing: 0) {
                        if session.noFilters, let suggestion = categorySuggestion {
                            SuggestionBannerView(suggestion: suggestion) {
                                SuggestionService.confirm(suggestion, notes: activeNotes, context: context)
                                suggestionEpoch += 1
                            } onDismiss: {
                                SuggestionService.dismiss(suggestion)
                                suggestionEpoch += 1
                            }
                        }
                        ScrollViewReader { proxy in
                            List(selection: $session.selectedNoteID) {
                                Section("笔记") {
                                    ForEach(filteredNotes) { note in
                                        IOSNoteRow(note: note, search: session.search)
                                            .tag(Optional(note.id))
                                            .id(note.id)
                                            .onAppear {
                                                visibleRowIDs.insert(note.id)
                                                updateScrollAnchorIfReady()
                                            }
                                            .onDisappear {
                                                visibleRowIDs.remove(note.id)
                                                updateScrollAnchorIfReady()
                                            }
                                    }
                                    .onDelete { offsets in
                                        for item in offsets.map({ filteredNotes[$0] }) {
                                            TrashService.trash(item)
                                            if session.selectedNoteID == item.id {
                                                session.selectedNoteID = nil
                                            }
                                        }
                                        try? context.save()
                                    }
                                }
                            }
                            .id(listEpoch)
                            .overlay {
                                if filteredNotes.isEmpty {
                                    ContentUnavailableView(
                                        session.search.isEmpty ? "暂无笔记" : "没有匹配的笔记",
                                        systemImage: session.search.isEmpty ? "square.stack" : "magnifyingglass"
                                    )
                                }
                            }
                            .onAppear {
                                restoreScrollPosition(using: proxy)
                            }
                        }
                    }
                    .navigationTitle(session.sidebarTitle)
                    .searchable(text: $session.search, prompt: "搜索标题、正文、标签")
                    .onChange(of: session.search) { old, new in
                        if !old.isEmpty && new.isEmpty { listEpoch += 1 }
                    }
                    .toolbar {
                        ToolbarItemGroup(placement: .topBarTrailing) {
                            Button {
                                session.showingGraph.toggle()
                                if session.showingGraph {
                                    session.showingAsk = false
                                    session.sidebarSelection = "graph"
                                } else if session.sidebarSelection == "graph" {
                                    session.sidebarSelection = "all"
                                }
                            } label: {
                                Label("星图", systemImage: "point.3.connected.trianglepath.dotted")
                            }
                            .appGlassButtonStyle()

                            Button {
                                session.showingAsk.toggle()
                                if session.showingAsk {
                                    session.showingGraph = false
                                    session.sidebarSelection = "ask"
                                } else if session.sidebarSelection == "ask" {
                                    session.sidebarSelection = "all"
                                }
                            } label: {
                                Label("问答", systemImage: "sparkles")
                            }
                            .appGlassButtonStyle()

                            Button("自生长", systemImage: "leaf.arrow.triangle.circlepath") { showingSelfGrowth = true }
                                .appGlassButtonStyle()

                            if isProMember {
                                Button("核实", systemImage: "checkmark.shield") { showingFactCheck = true }
                                    .appGlassButtonStyle()
                            }

                            Button("收录", systemImage: "plus") { capturing = true }
                                .appGlassButtonStyle()
                        }
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 280, ideal: 336, max: 420)
            .sheet(isPresented: $capturing) {
                NavigationStack {
                    CaptureComposer(showsDismiss: true)
                        .navigationTitle("收录")
                }
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $showingSelfGrowth) {
                NavigationStack {
                    SelfGrowthWorkspaceView(onSelectNote: { id in
                        showingSelfGrowth = false
                        session.openNote(id)
                    })
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { showingSelfGrowth = false }
                        }
                    }
                }
                .presentationDetents([.large])
            }
            .sheet(isPresented: $showingFactCheck) {
                NavigationStack {
                    FactCheckView(onOpenSettings: {
                        showingFactCheck = false
                        showingSettings = true
                    })
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { showingFactCheck = false }
                        }
                    }
                }
                .presentationDetents([.large])
            }
            .sheet(isPresented: $showingSettings) {
                NavigationStack {
                    SettingsView()
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("完成") { showingSettings = false }
                            }
                        }
                }
                .presentationDetents([.large])
            }
        } detail: {
            if session.showingGraph {
                NavigationStack {
                    KnowledgeGraphView(
                        notes: activeNotes,
                        onSelectNote: { id in
                            session.openNote(id)
                        },
                        onFilterCategory: { name in
                            session.selectSidebar("cat:" + name)
                        },
                        onFilterSource: { domain in
                            session.source = domain
                            session.showingGraph = false
                            session.showingAsk = false
                            session.sidebarSelection = "all"
                        }
                    )
                }
            } else if session.showingAsk {
                NavigationStack {
                    AskLibraryView(onSelectNote: { id in
                        session.openNote(id)
                    })
                }
            } else if let id = session.selectedNoteID, let note = notes.first(where: { $0.id == id && !$0.isTrashed }) {
                NavigationStack { NoteDetailView(note: note) }
            } else {
                ContentUnavailableView(
                    "未选择笔记",
                    systemImage: "doc.text",
                    description: Text("从列表中选一条笔记查看详情。")
                )
            }
        }
        .onChange(of: session.selectedNoteID) { _, _ in
            session.syncFromRegularSelection()
        }
        .onChange(of: capture.wantsImportSheet) { _, want in
            if want {
                capturing = true
                capture.wantsImportSheet = false
            }
        }
        .onChange(of: isProMember) { _, pro in
            if !pro && showingFactCheck {
                showingFactCheck = false
            }
        }
    }

    private func updateScrollAnchorIfReady() {
        guard !isRestoringScroll, !visibleRowIDs.isEmpty else { return }
        if let topVisible = filteredNotes.first(where: { visibleRowIDs.contains($0.id) }) {
            session.listScrollAnchorNoteID = topVisible.id
        }
    }

    private func restoreScrollPosition(using proxy: ScrollViewProxy) {
        let anchor = session.selectedNoteID ?? session.listScrollAnchorNoteID
        guard let anchor, filteredNotes.contains(where: { $0.id == anchor }) else { return }
        isRestoringScroll = true
        Task { @MainActor in
            await Task.yield()
            proxy.scrollTo(anchor, anchor: anchor == session.selectedNoteID ? .center : .top)
            try? await Task.sleep(for: .milliseconds(120))
            isRestoringScroll = false
        }
    }
}

// MARK: - 共用收录输入区（iPhone 页面上部 / iPad 紧凑 sheet）

private struct CaptureComposer: View {
    var showsDismiss: Bool

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(CaptureController.self) private var capture
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(CaptureSettings.autoSaveKey, store: CaptureSettings.store) private var autoSaveOnPaste = true
    @FocusState private var fieldFocused: Bool
    @State private var input = ""
    @State private var busy = false
    @State private var savedNotice: String?
    @State private var errorMessage: String?
    @State private var undoNoteID: UUID?
    @State private var ignoringChange = false
    @State private var successTick = 0
    @State private var duplicateNoteID: UUID?
    @State private var duplicateText: String?
    @State private var isRefetchingDuplicate = false
    @State private var showingPDFImporter = false

    private var isProMember: Bool { ProEntitlementStore.shared.isPro }

    private var trimmedInput: String {
        input.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var showsImportButton: Bool {
        if autoSaveOnPaste { return !trimmedInput.isEmpty }
        return true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                TextField("粘贴", text: $input, axis: .vertical)
                    .lineLimit(3...8)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($fieldFocused)
                    .disabled(busy)
                    .onChange(of: input) { old, new in
                        handleInputChange(from: old, to: new)
                    }
                    .onSubmit {
                        Task { await saveCurrentInput() }
                    }
                Button { Task { await pasteFromClipboard() } } label: {
                    Image(systemName: "plus")
                        .font(.headline)
                        .frame(width: 28, height: 28)
                        .foregroundStyle(Color.white)
                        .appGlassCircle(tint: Notion.Palette.inkSolid.opacity(0.35))
                }
                .buttonStyle(.plain)
                .disabled(busy)
                .accessibilityLabel("从剪贴板粘贴")
                .padding(.top, 8)
            }
            .padding(16)
            .appGlassRoundedRect(cornerRadius: 12)

            if isProMember {
                Button {
                    showingPDFImporter = true
                } label: {
                    Label("导入 PDF 文档", systemImage: "doc.badge.plus")
                        .font(Notion.Font.secondary.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(busy)
            }

            if let duplicateNoteID, let duplicateText {
                DuplicateLinkPrompt(
                    isRefetching: isRefetchingDuplicate,
                    onRefetch: { Task { await refetchDuplicate(id: duplicateNoteID) } },
                    onSaveNew: { Task { await saveDuplicateAsNew(text: duplicateText) } },
                    onView: nil,
                    onDismiss: { clearDuplicate() }
                )
            }

            if capture.isImportingPDF, let label = capture.importingPDFLabel {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(label)
                        .font(Notion.Font.secondary)
                        .foregroundStyle(Notion.Palette.ink)
                }
            } else if let errorMessage {
                Text(errorMessage)
                    .font(Notion.Font.secondary)
                    .foregroundStyle(Notion.Palette.secondary)
            } else if let savedNotice {
                SavedFootnote(
                    text: savedNotice,
                    showUndo: undoNoteID != nil,
                    onUndo: { undoLast() }
                )
                .transition(reduceMotion ? .identity : .opacity)
                .task(id: savedNotice) {
                    try? await Task.sleep(for: .seconds(3.5))
                    dismissNotice()
                }
            } else if let controllerNotice = capture.notice {
                SavedFootnote(
                    text: controllerNotice,
                    showUndo: capture.undoNoteID != nil,
                    onUndo: { capture.undoLast() }
                )
            } else {
                Text(autoSaveOnPaste ? "粘贴后会直接保存，可撤销。" : "粘贴后点导入，或按 Return。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if capture.pipeline.isVisible || horizontalSizeClass == .regular {
                CapturePipelineCard(
                    pipeline: capture.pipeline,
                    compact: horizontalSizeClass != .regular,
                    onOpenNote: { id in
                        capture.selectedNoteID = id
                        if showsDismiss { dismiss() }
                    },
                    onDismiss: capture.pipeline.isVisible ? { capture.pipeline.dismissInlineCard() } : nil
                )
                .padding(.top, 4)
            }
        }
        .padding(16)
        .animation(reduceMotion ? nil : .default, value: savedNotice)
        .animation(reduceMotion ? nil : .default, value: errorMessage)
        .animation(reduceMotion ? nil : .default, value: showsImportButton)
        .sensoryFeedback(.success, trigger: successTick)
        .fileImporter(isPresented: $showingPDFImporter, allowedContentTypes: [.pdf]) { result in
            if case .success(let url) = result {
                Task { await capture.requestPDFImport(url: url) }
            }
        }
        .toolbar {
            if showsDismiss {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                        .disabled(busy)
                }
            }
            if showsImportButton {
                ToolbarItem(placement: .confirmationAction) {
                    Button("导入") { Task { await saveCurrentInput() } }
                        .buttonStyle(.borderedProminent)
                        .disabled(busy || trimmedInput.isEmpty)
                }
            }
            if busy {
                ToolbarItem(placement: .confirmationAction) {
                    ProgressView()
                }
            }
        }
        .onAppear {
            fieldFocused = true
            if let pending = capture.pendingInput, !pending.isEmpty {
                capture.pendingInput = nil
                ignoringChange = true
                input = pending
                ignoringChange = false
            }
        }
    }

    private func handleInputChange(from old: String, to new: String) {
        errorMessage = nil
        guard autoSaveOnPaste, !busy, !ignoringChange else { return }
        guard CaptureService.isPaste(from: old, to: new) else { return }
        Task { await save(new) }
    }

    @MainActor
    private func saveCurrentInput() async {
        await save(input)
    }

    @MainActor
    private func save(_ text: String) async {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !busy else { return }
        busy = true
        let result = await CaptureService.capture(
            text: value,
            context: context,
            onEvent: { event in capture.handlePipelineEvent(event) }
        )
        busy = false
        switch result {
        case .saved(let id, let kind):
            clearDuplicate()
            showSaved(kind == .link ? "已保存，正在后台整理" : "已保存", undo: id)
            announceSaved()
        case .duplicate(let id):
            ignoringChange = true
            input = ""
            ignoringChange = false
            savedNotice = nil
            undoNoteID = nil
            errorMessage = nil
            duplicateNoteID = id
            duplicateText = value
        case .empty:
            break
        case .failed(let message):
            savedNotice = nil
            undoNoteID = nil
            errorMessage = message
        }
    }

    @MainActor
    private func pasteFromClipboard() async {
        guard let pasted = CaptureService.clipboardText()?
            .trimmingCharacters(in: .whitespacesAndNewlines), !pasted.isEmpty else {
            savedNotice = nil
            undoNoteID = nil
            errorMessage = "剪贴板里没有可收录的链接或文本。"
            return
        }
        if autoSaveOnPaste {
            await save(pasted)
        } else {
            ignoringChange = true
            input = pasted
            ignoringChange = false
        }
    }

    @MainActor
    private func refetchDuplicate(id: UUID) async {
        guard !isRefetchingDuplicate else { return }
        isRefetchingDuplicate = true
        let ok = await CaptureService.refetchNote(id: id, context: context)
        isRefetchingDuplicate = false
        clearDuplicate()
        savedNotice = ok ? "已重新抓取，内容已更新。" : nil
        undoNoteID = nil
        errorMessage = ok ? nil : "重新抓取失败，请稍后再试。"
    }

    @MainActor
    private func saveDuplicateAsNew(text: String) async {
        guard !busy else { return }
        busy = true
        let result = await CaptureService.capture(
            text: text,
            context: context,
            allowDuplicate: true,
            onEvent: { event in capture.handlePipelineEvent(event) }
        )
        busy = false
        clearDuplicate()
        switch result {
        case .saved(let id, let kind):
            showSaved(kind == .link ? "已再存一条，正在后台整理" : "已再存一条", undo: id)
            announceSaved()
        case .duplicate:
            savedNotice = nil
            undoNoteID = nil
            errorMessage = "还是重复了，请换一条链接再试。"
        case .empty:
            break
        case .failed(let message):
            savedNotice = nil
            undoNoteID = nil
            errorMessage = message
        }
    }

    private func clearDuplicate() {
        duplicateNoteID = nil
        duplicateText = nil
        isRefetchingDuplicate = false
    }

    @MainActor
    private func showSaved(_ text: String, undo id: UUID?) {
        ignoringChange = true
        input = ""
        ignoringChange = false
        undoNoteID = id
        errorMessage = nil
        savedNotice = text
    }

    private func announceSaved() {
        successTick += 1
        AccessibilityNotification.Announcement("已保存").post()
    }

    private func dismissNotice() {
        if reduceMotion {
            savedNotice = nil
            undoNoteID = nil
        } else {
            withAnimation(.easeOut) {
                savedNotice = nil
                undoNoteID = nil
            }
        }
    }

    private func undoLast() {
        guard let id = undoNoteID else { return }
        if CaptureService.undo(noteID: id, context: context) {
            undoNoteID = nil
            savedNotice = "已撤销"
        } else {
            savedNotice = nil
            undoNoteID = nil
            errorMessage = "撤销失败，这条笔记可能已被修改或删除。"
        }
    }
}

// MARK: - 列表行与筛选（只在本文件使用，不改 Views.swift）

private struct IOSNoteRow: View {
    let note: Note
    var search: String = ""
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var isRegular: Bool {
        horizontalSizeClass == .regular
    }

    private var previewText: String {
        if !search.isEmpty {
            return LibraryTools.snippet(note.body, query: search)
        }
        if isRegular {
            let preview = NoteTextQuality.cardPreview(for: note)
            if !preview.isEmpty { return preview }
        }
        return LibraryTools.snippet(note.body, query: search)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: isRegular ? 7 : 4) {
            HStack(spacing: 6) {
                if note.pinned {
                    Image(systemName: "pin.fill").font(.caption).foregroundStyle(.secondary)
                        .accessibilityLabel("已置顶")
                }
                Text(LibraryTools.highlighted(note.title, query: search))
                    .font(isRegular ? Notion.Font.listTitle : .headline)
                    .lineLimit(2)
                Spacer(minLength: 4)
                if note.favorite {
                    Image(systemName: "star.fill").font(.caption).foregroundStyle(.secondary)
                        .accessibilityLabel("已收藏")
                }
            }
            let snippet = previewText
            if !snippet.isEmpty {
                Text(LibraryTools.highlighted(snippet, query: search))
                    .font(isRegular ? Notion.Font.secondary : .subheadline)
                    .foregroundStyle(.secondary)
                    .lineSpacing(isRegular ? 3 : 0)
                    .lineLimit(isRegular ? 3 : 2)
            }
            HStack(spacing: 6) {
                Text(note.category?.name ?? "未分类")
                if !note.tags.isEmpty {
                    Text("·")
                    Text(LibraryTools.highlighted(note.tags.joined(separator: "、"), query: search)).lineLimit(1)
                }
                if isRegular {
                    Spacer(minLength: 4)
                    Text(note.createdAt.formatted(.dateTime.month().day()))
                        .v2MonospacedMeta()
                }
            }
            .font(.caption).foregroundStyle(.tertiary)
        }
        .padding(.vertical, isRegular ? 8 : 4)
    }
}

private enum IOSLibraryFilter {
    struct DailyItem {
        let label: String
        let note: Note
    }

    static func filtered(
        _ notes: [Note],
        search: String,
        categoryName: String?,
        tag: String?,
        source: String?,
        favoritesOnly: Bool
    ) -> [Note] {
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

    /// 垃圾桶列表：只看已进垃圾桶的笔记，按进垃圾桶的时间倒序。
    static func trashed(_ notes: [Note], search: String) -> [Note] {
        notes.filter { note in
            note.isTrashed &&
            (search.isEmpty || note.title.localizedCaseInsensitiveContains(search) ||
             note.body.localizedCaseInsensitiveContains(search) ||
             note.tags.contains { $0.localizedCaseInsensitiveContains(search) })
        }.sorted {
            let a = $0.trashedAt ?? $0.updatedAt, b = $1.trashedAt ?? $1.updatedAt
            if a != b { return a > b }
            return $0.id.uuidString < $1.id.uuidString
        }
    }

    static func dailyItems(notes: [Note], now: Date) -> [DailyItem] {
        var items: [DailyItem] = []
        if let note = LibraryTools.dailyPick(notes: notes, days: 4...10, target: 7, now: now) {
            items.append(DailyItem(label: "约一周前", note: note))
        }
        if let note = LibraryTools.dailyPick(notes: notes, days: 25...35, target: 30, now: now) {
            items.append(DailyItem(label: "约一个月前", note: note))
        }
        if let note = LibraryTools.dailyPick(notes: notes, days: 350...380, target: 365, now: now) {
            items.append(DailyItem(label: "约一年前", note: note))
        }
        return items
    }
}
#endif