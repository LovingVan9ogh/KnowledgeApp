import SwiftUI
import SwiftData
import Foundation

/// 神经知识星图（来源 ◇ → 笔记 ○ ↔ 笔记 ○ → 分类 ●）：
/// - 阶段 3 升级：已确认的 `NoteLink` 画实线高亮边；提议未确认的相关链接画虚线灰边，确认后立即变实线；
/// - 性能红线：全部连线与节点由单一 SwiftUI `Canvas` 渲染，受控聚类上限，保证 144+ 笔记 60fps 流畅交互。
struct KnowledgeGraphView: View {
    let notes: [Note]
    var onSelectNote: (UUID) -> Void
    var onFilterCategory: ((String) -> Void)? = nil
    var onFilterSource: ((String) -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    @Environment(ThemeStore.self) private var theme
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    @Query private var allLinks: [NoteLink]

    private var isRegularIOS: Bool {
        #if os(iOS)
        return horizontalSizeClass == .regular
        #else
        return false
        #endif
    }

    @State private var focusedCategory: String? = nil
    @State private var selectedNodeID: String? = nil
    @State private var showingUnlinkedMentions = false
    @State private var canvasSize: CGSize = .zero
    @State private var panOffset: CGSize = .zero
    @State private var dragStartOffset: CGSize = .zero
    @State private var isDragging = false
    @State private var zoomScale: CGFloat = 1.0
    @State private var pinchBaseScale: CGFloat = 1.0
    @State private var isPinching = false

    private enum NodeKind: Equatable {
        case source(domain: String, count: Int)
        case note(id: UUID, domain: String, category: String)
        case category(name: String, count: Int)
    }

    private enum EdgeKind: Equatable {
        case confirmedNoteLink
        case suggestedNoteLink
        case noteToCategory
        case sourceToNote
    }

    private struct GraphNode: Identifiable {
        let id: String
        let label: String
        let detail: String
        let kind: NodeKind
        let normalizedPoint: CGPoint
        let radius: CGFloat
    }

    private struct GraphEdge: Identifiable {
        let id: String
        let fromID: String
        let toID: String
        let kind: EdgeKind
        let curveSign: CGFloat
    }

    private struct GraphSnapshot {
        let nodes: [GraphNode]
        let edges: [GraphEdge]
        let activeCategoryNames: [String]
        let uniqueSourceCount: Int
        let confirmedLinkCount: Int
        let suggestedLinkCount: Int
    }

    private var snapshot: GraphSnapshot {
        buildGraph()
    }

    private var selectedNode: GraphNode? {
        guard let selectedNodeID else { return nil }
        return snapshot.nodes.first { $0.id == selectedNodeID }
    }

    var body: some View {
        let data = snapshot
        VStack(alignment: .leading, spacing: isRegularIOS ? 14 : 12) {
            headerBar(data: data)
            categoryFocusBar(categories: data.activeCategoryNames)
            graphCanvasContainer(data: data)
            inspectorFooter(data: data)
        }
        .padding(isRegularIOS ? 20 : 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background { AmbientBackgroundView() }
        #if os(iOS)
        .navigationTitle("神经知识星图")
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .sheet(isPresented: $showingUnlinkedMentions) {
            UnlinkedMentionsSheet(focusNoteID: nil, onJumpToNote: onSelectNote)
        }
    }

    // MARK: - Subviews

    private func headerBar(data: GraphSnapshot) -> some View {
        HStack(alignment: .center, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: "point.3.connected.trianglepath.dotted")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(theme.accentColor(for: colorScheme))
                Text("神经知识星图")
                    .font(.title3.bold())
                    .foregroundStyle(Notion.Palette.ink)
            }
            Text("\(notes.count) 笔记 · \(data.confirmedLinkCount) 确认链接 · \(data.suggestedLinkCount) 提议 · \(data.uniqueSourceCount) 来源")
                .v2MonospacedMeta()
                .foregroundStyle(Notion.Palette.tertiary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 6)

            Button {
                showingUnlinkedMentions = true
            } label: {
                Label("未链接提及", systemImage: "text.magnifyingglass")
                    .font(Notion.Font.caption)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("扫描全库未链接提及并一键补齐关系")

            if panOffset != .zero || abs(zoomScale - 1.0) > 0.01 || focusedCategory != nil {
                Button {
                    withAnimation(.easeOut(duration: 0.2)) {
                        panOffset = .zero
                        zoomScale = 1.0
                        focusedCategory = nil
                        selectedNodeID = nil
                    }
                } label: {
                    Label("重置视图", systemImage: "arrow.counterclockwise")
                        .font(Notion.Font.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    private func categoryFocusBar(categories: [String]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                focusChip("全景聚类", selected: focusedCategory == nil) {
                    focusedCategory = nil
                    selectedNodeID = nil
                }
                ForEach(categories, id: \.self) { name in
                    let count = notes.filter { ($0.category?.name ?? "未分类") == name }.count
                    focusChip("\(name) \(count)", selected: focusedCategory == name) {
                        focusedCategory = name
                        selectedNodeID = "cat:\(name)"
                    }
                }
            }
        }
    }

    private func focusChip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        let accent = theme.accentColor(for: colorScheme)
        return Button(action: action) {
            Text(title)
                .font(Notion.Font.caption)
                .monospacedDigit()
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .foregroundStyle(selected ? (colorScheme == .dark ? Color.white : accent) : Notion.Palette.secondary)
                .background(
                    Capsule().fill(selected ? accent.opacity(colorScheme == .dark ? 0.22 : 0.14) : Notion.Palette.cardBackground.opacity(0.6))
                )
                .overlay(
                    Capsule().strokeBorder(selected ? accent.opacity(0.65) : Notion.Palette.hairline, lineWidth: 0.75)
                )
        }
        .buttonStyle(.plain)
    }

    private func graphCanvasContainer(data: GraphSnapshot) -> some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack {
                if data.nodes.isEmpty {
                    ContentUnavailableView(
                        "暂无可连接的知识节点",
                        systemImage: "point.3.connected.trianglepath.dotted",
                        description: Text("收录笔记后将自动构建「来源 → 笔记 → 分类」关联星图。")
                    )
                } else {
                    Canvas { context, canvasRectSize in
                        drawGraph(in: &context, size: canvasRectSize, data: data)
                    }
                    .contentShape(Rectangle())
                    .gesture(
                        SpatialTapGesture()
                            .onEnded { value in
                                handleTap(at: value.location, in: size, data: data)
                            }
                    )
                    .gesture(
                        DragGesture(minimumDistance: 4)
                            .onChanged { value in
                                if !isDragging {
                                    dragStartOffset = panOffset
                                    isDragging = true
                                }
                                panOffset = CGSize(
                                    width: dragStartOffset.width + value.translation.width,
                                    height: dragStartOffset.height + value.translation.height
                                )
                            }
                            .onEnded { _ in
                                isDragging = false
                            }
                    )
                    .gesture(
                        MagnifyGesture()
                            .onChanged { value in
                                if !isPinching {
                                    pinchBaseScale = zoomScale
                                    isPinching = true
                                }
                                zoomScale = min(2.2, max(0.65, pinchBaseScale * value.magnification))
                            }
                            .onEnded { _ in
                                isPinching = false
                            }
                    )
                }
            }
            .onAppear { canvasSize = size }
            .onChange(of: size) { _, newSize in canvasSize = newSize }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .frame(minHeight: isRegularIOS ? 440 : 300)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .v2NeuralPod(cornerRadius: 18)
    }

    private func inspectorFooter(data: GraphSnapshot) -> some View {
        HStack(spacing: 12) {
            if let node = selectedNode {
                nodeBadge(for: node.kind)
                VStack(alignment: .leading, spacing: 2) {
                    Text(node.label)
                        .font(Notion.Font.listTitle)
                        .foregroundStyle(Notion.Palette.ink)
                        .lineLimit(1)
                    Text(node.detail)
                        .font(Notion.Font.caption)
                        .foregroundStyle(Notion.Palette.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                nodeActionButtons(for: node.kind)
            } else {
                FlowLayout(spacing: 12) {
                    legendLine(color: AppTheme.Semantic.localGreen, dashed: false, label: "已确认链接")
                    legendLine(color: Color(hex: 0x94A3B8), dashed: true, label: "提议链接")
                    legendDot(color: Notion.Palette.secondary, label: "来源")
                    legendDot(color: Color(hex: theme.darkAccentStyle.secondaryHex), label: "笔记")
                    legendDot(color: theme.accentColor(for: colorScheme), label: "分类")
                }
                Spacer(minLength: 6)
                Text("点击节点探索 · 捏合缩放")
                    .font(Notion.Font.caption)
                    .foregroundStyle(Notion.Palette.tertiary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .v2GlassCard(cornerRadius: 14, highlighted: selectedNode != nil)
    }

    private func legendLine(color: Color, dashed: Bool, label: String) -> some View {
        HStack(spacing: 5) {
            Canvas { ctx, sz in
                var p = Path()
                p.move(to: CGPoint(x: 0, y: sz.height / 2))
                p.addLine(to: CGPoint(x: sz.width, y: sz.height / 2))
                ctx.stroke(
                    p,
                    with: .color(color),
                    style: StrokeStyle(lineWidth: dashed ? 1.4 : 2.0, dash: dashed ? [3, 2.5] : [])
                )
            }
            .frame(width: 18, height: 8)
            Text(label)
                .font(Notion.Font.caption)
                .foregroundStyle(Notion.Palette.secondary)
                .lineLimit(1)
        }
    }

    private func legendDot(color: Color, label: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label).font(Notion.Font.caption).foregroundStyle(Notion.Palette.secondary).lineLimit(1)
        }
    }

    private func nodeBadge(for kind: NodeKind) -> some View {
        let info: (icon: String, color: Color) = {
            switch kind {
            case .source: return ("globe", Notion.Palette.secondary)
            case .note: return ("doc.text.fill", Color(hex: theme.darkAccentStyle.secondaryHex))
            case .category: return ("cpu", theme.accentColor(for: colorScheme))
            }
        }()
        return Image(systemName: info.icon)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(info.color)
            .frame(width: 28, height: 28)
            .background(info.color.opacity(0.16), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    @ViewBuilder
    private func nodeActionButtons(for kind: NodeKind) -> some View {
        switch kind {
        case .note(let id, _, _):
            Button("打开笔记") {
                onSelectNote(id)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        case .category(let name, _):
            HStack(spacing: 6) {
                if focusedCategory != name {
                    Button("聚焦展开") {
                        focusedCategory = name
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                if let onFilterCategory {
                    Button("查看列表") {
                        onFilterCategory(name)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
        case .source(let domain, _):
            if let onFilterSource {
                Button("按来源筛选") {
                    onFilterSource(domain)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
    }

    // MARK: - Canvas Drawing & Hit Testing

    private func screenPoint(for normalized: CGPoint, in size: CGSize) -> CGPoint {
        let padX: CGFloat = 68
        let padY: CGFloat = 46
        let usableW = max(120, size.width - padX * 2)
        let usableH = max(120, size.height - padY * 2)
        let baseX = padX + normalized.x * usableW
        let baseY = padY + normalized.y * usableH
        let cx = size.width / 2
        let cy = size.height / 2
        return CGPoint(
            x: (baseX - cx) * zoomScale + cx + panOffset.width,
            y: (baseY - cy) * zoomScale + cy + panOffset.height
        )
    }

    private func handleTap(at location: CGPoint, in size: CGSize, data: GraphSnapshot) {
        var best: (node: GraphNode, dist: CGFloat)?
        for node in data.nodes {
            let p = screenPoint(for: node.normalizedPoint, in: size)
            let d = hypot(location.x - p.x, location.y - p.y)
            let hitRadius = max(24, node.radius * zoomScale + 12)
            if d <= hitRadius, best == nil || d < best!.dist {
                best = (node, d)
            }
        }
        selectedNodeID = best?.node.id
    }

    private func drawGraph(in context: inout GraphicsContext, size: CGSize, data: GraphSnapshot) {
        let accent = theme.accentColor(for: colorScheme)
        let secondaryAccent = Color(hex: theme.darkAccentStyle.secondaryHex)
        let confirmedColor = colorScheme == .dark ? AppTheme.Semantic.localGreen : Color(hex: 0x15803D)
        let isDark = colorScheme == .dark
        let nodeByID = Dictionary(uniqueKeysWithValues: data.nodes.map { ($0.id, $0) })

        // 1. Subtle coordinate grid in dark mode
        if isDark {
            let step: CGFloat = 34
            var gridPath = Path()
            var x: CGFloat = step
            while x < size.width {
                var y: CGFloat = step
                while y < size.height {
                    gridPath.addEllipse(in: CGRect(x: x - 0.8, y: y - 0.8, width: 1.6, height: 1.6))
                    y += step
                }
                x += step
            }
            context.fill(gridPath, with: .color(.white.opacity(0.045)))
        }

        // 2. Curved Edges: 先画背景结构边，再画虚线提议边，最后画最清晰的实线已确认链接边
        let drawOrder: [EdgeKind] = [.sourceToNote, .noteToCategory, .suggestedNoteLink, .confirmedNoteLink]
        for pass in drawOrder {
            for edge in data.edges where edge.kind == pass {
                guard let fromNode = nodeByID[edge.fromID], let toNode = nodeByID[edge.toID] else { continue }
                let p1 = screenPoint(for: fromNode.normalizedPoint, in: size)
                let p2 = screenPoint(for: toNode.normalizedPoint, in: size)
                let midX = (p1.x + p2.x) * 0.5
                let midY = (p1.y + p2.y) * 0.5

                let control: CGPoint
                switch edge.kind {
                case .confirmedNoteLink, .suggestedNoteLink:
                    // 笔记节点位于中列纵向排布，给水平弓形偏移使双向实线/虚线清晰可见不重叠
                    let distY = abs(p2.y - p1.y)
                    let arc = min(84, max(28, distY * 0.28)) * edge.curveSign
                    control = CGPoint(x: midX + arc, y: midY)
                case .noteToCategory:
                    control = CGPoint(x: midX, y: midY - 10)
                case .sourceToNote:
                    control = CGPoint(x: midX, y: midY + 10)
                }

                var path = Path()
                path.move(to: p1)
                path.addQuadCurve(to: p2, control: control)

                let highlighted = selectedNodeID == edge.fromID || selectedNodeID == edge.toID
                let strokeColor: Color
                let style: StrokeStyle

                switch edge.kind {
                case .confirmedNoteLink:
                    // 已确认链接：醒目实线
                    strokeColor = confirmedColor.opacity(highlighted ? 1.0 : (isDark ? 0.88 : 0.84))
                    style = StrokeStyle(lineWidth: highlighted ? 2.8 : 2.1, lineCap: .round, dash: [])
                case .suggestedNoteLink:
                    // 提议未确认链接：虚线灰边
                    let gray = isDark ? Color(hex: 0x94A3B8) : Color(hex: 0x64748B)
                    strokeColor = highlighted ? accent.opacity(0.75) : gray.opacity(isDark ? 0.48 : 0.52)
                    style = StrokeStyle(lineWidth: highlighted ? 1.7 : 1.2, lineCap: .round, dash: [5, 4])
                case .noteToCategory:
                    strokeColor = highlighted
                        ? accent.opacity(isDark ? 0.72 : 0.65)
                        : accent.opacity(isDark ? 0.18 : 0.16)
                    style = StrokeStyle(lineWidth: highlighted ? 1.5 : 0.85)
                case .sourceToNote:
                    strokeColor = highlighted
                        ? accent.opacity(isDark ? 0.60 : 0.55)
                        : (isDark ? Color.white : Color.black).opacity(0.11)
                    style = StrokeStyle(lineWidth: highlighted ? 1.4 : 0.8, dash: [3, 4])
                }

                context.stroke(path, with: .color(strokeColor), style: style)
            }
        }

        // 3. Nodes + Labels
        for node in data.nodes {
            let p = screenPoint(for: node.normalizedPoint, in: size)
            let r = node.radius * min(1.3, max(0.85, zoomScale))
            let isSelected = selectedNodeID == node.id

            let baseColor: Color = {
                switch node.kind {
                case .category(let name, _):
                    return name == "未分类" ? AppTheme.Semantic.partialAmber : accent
                case .note:
                    return secondaryAccent
                case .source:
                    return isDark ? Color(hex: 0x94A3B8) : Color(hex: 0x64748B)
                }
            }()

            // Soft outer halo for categories / selected nodes
            if isSelected || (isDark && isCategory(node.kind)) {
                let haloR = r + (isSelected ? 10 : 7)
                let haloRect = CGRect(x: p.x - haloR, y: p.y - haloR, width: haloR * 2, height: haloR * 2)
                context.fill(Path(ellipseIn: haloRect), with: .color(baseColor.opacity(isSelected ? 0.28 : 0.14)))
            }

            let circleRect = CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)
            let circlePath = Path(ellipseIn: circleRect)
            context.fill(circlePath, with: .color(baseColor.opacity(isDark ? 0.26 : 0.16)))
            context.stroke(circlePath, with: .color(baseColor.opacity(isSelected ? 1.0 : 0.82)), lineWidth: isSelected ? 2.0 : 1.3)

            // Center core dot for category nodes
            if isCategory(node.kind) {
                let coreR = max(3.5, r * 0.34)
                let coreRect = CGRect(x: p.x - coreR, y: p.y - coreR, width: coreR * 2, height: coreR * 2)
                context.fill(Path(ellipseIn: coreRect), with: .color(baseColor))
            }

            // Label text below node
            let labelColor: Color = isSelected
                ? (isDark ? .white : Color(hex: AppTheme.NotionLightHex.ink))
                : (isDark ? Color(hex: 0xDCE5F5).opacity(0.9) : Color(hex: 0x37352F).opacity(0.88))
            let fontSize: CGFloat = isCategory(node.kind) ? 11.5 : 10.0
            let weight: Font.Weight = (isCategory(node.kind) || isSelected) ? .semibold : .regular
            let resolved = context.resolve(
                Text(truncatedLabel(node.label, max: isCategory(node.kind) ? 10 : 13))
                    .font(.system(size: fontSize, weight: weight))
                    .foregroundStyle(labelColor)
            )
            context.draw(resolved, at: CGPoint(x: p.x, y: p.y + r + 11), anchor: .center)
        }
    }

    private func isCategory(_ kind: NodeKind) -> Bool {
        if case .category = kind { return true }
        return false
    }

    private func truncatedLabel(_ text: String, max: Int) -> String {
        text.count > max ? String(text.prefix(max)) + "…" : text
    }

    // MARK: - Graph Builder (Bounded for 144+ notes smoothness, prioritizing confirmed NoteLinks)

    private func buildGraph() -> GraphSnapshot {
        var catCounts: [String: Int] = [:]
        var sourceSet = Set<String>()
        let notesByID = Dictionary(uniqueKeysWithValues: notes.map { ($0.id, $0) })

        for note in notes {
            let cat = note.category?.name ?? "未分类"
            catCounts[cat, default: 0] += 1
            let domain = cleanedDomain(for: note)
            if !domain.isEmpty { sourceSet.insert(domain) }
        }

        let validLinks = LinkDiscoveryService.activeLinks(from: allLinks).filter { link in
            guard let a = link.first?.id, let b = link.second?.id else { return false }
            return notesByID[a] != nil && notesByID[b] != nil
        }

        var confirmedDegree: [UUID: Int] = [:]
        for link in validLinks {
            if let a = link.first?.id { confirmedDegree[a, default: 0] += 1 }
            if let b = link.second?.id { confirmedDegree[b, default: 0] += 1 }
        }

        let activeCategories = Category.usedNames(notes: notes).filter { (catCounts[$0] ?? 0) > 0 }
        let visibleCategories: [String]
        if let focused = focusedCategory, (catCounts[focused] ?? 0) > 0 {
            visibleCategories = [focused]
        } else {
            visibleCategories = Array(
                activeCategories
                    .sorted { (catCounts[$0] ?? 0) > (catCounts[$1] ?? 0) }
                    .prefix(11)
            )
        }

        let visibleCategorySet = Set(visibleCategories)
        let candidateNotes = notes
            .filter { visibleCategorySet.contains($0.category?.name ?? "未分类") }
            .sorted { a, b in
                let da = confirmedDegree[a.id] ?? 0
                let db = confirmedDegree[b.id] ?? 0
                if (da > 0) != (db > 0) { return da > 0 }
                if da != db { return da > db }
                if a.pinned != b.pinned { return a.pinned }
                if a.favorite != b.favorite { return a.favorite }
                return a.createdAt > b.createdAt
            }

        let maxNotes = focusedCategory == nil ? 14 : 18
        var pickedNotes: [Note] = []
        var pickedIDs = Set<UUID>()

        // 1. 优先纳入已建立确认链接的笔记对，确保确认链接后两端立即可在星图上看到实线
        for note in candidateNotes where (confirmedDegree[note.id] ?? 0) > 0 && pickedNotes.count < maxNotes {
            if pickedIDs.insert(note.id).inserted {
                pickedNotes.append(note)
            }
        }

        // 2. 再按分类均衡补齐其余展示节点
        if focusedCategory == nil {
            var perCatCount: [String: Int] = [:]
            for note in pickedNotes {
                perCatCount[note.category?.name ?? "未分类", default: 0] += 1
            }
            for note in candidateNotes where pickedNotes.count < maxNotes {
                let c = note.category?.name ?? "未分类"
                if (perCatCount[c] ?? 0) < 3, pickedIDs.insert(note.id).inserted {
                    pickedNotes.append(note)
                    perCatCount[c, default: 0] += 1
                }
            }
            for note in candidateNotes where pickedNotes.count < maxNotes {
                if pickedIDs.insert(note.id).inserted {
                    pickedNotes.append(note)
                }
            }
        } else {
            for note in candidateNotes where pickedNotes.count < maxNotes {
                if pickedIDs.insert(note.id).inserted {
                    pickedNotes.append(note)
                }
            }
        }

        var sourceCounts: [String: Int] = [:]
        for note in pickedNotes {
            let d = cleanedDomain(for: note)
            if !d.isEmpty { sourceCounts[d, default: 0] += 1 }
        }
        let visibleSources = Array(
            sourceCounts.keys
                .sorted {
                    let a = sourceCounts[$0] ?? 0, b = sourceCounts[$1] ?? 0
                    if a != b { return a > b }
                    return $0 < $1
                }
                .prefix(8)
        )

        // 可见节点之间的已确认链接与提议链接
        var seenConfirmedPairs = Set<String>()
        var visibleConfirmedPairs: [(UUID, UUID)] = []
        for link in validLinks {
            guard let a = link.first?.id, let b = link.second?.id,
                  pickedIDs.contains(a), pickedIDs.contains(b) else { continue }
            let key = LinkDiscoveryService.unorderedPairKey(a, b)
            if seenConfirmedPairs.insert(key).inserted {
                visibleConfirmedPairs.append((a, b))
            }
        }

        let visibleSuggestedPairs = LinkDiscoveryService.suggestedPairs(
            among: pickedNotes,
            existingLinks: validLinks,
            maxPerNote: 2
        )

        var suggestedDegree: [UUID: Int] = [:]
        for pair in visibleSuggestedPairs {
            suggestedDegree[pair.firstID, default: 0] += 1
            suggestedDegree[pair.secondID, default: 0] += 1
        }

        var graphNodes: [GraphNode] = []
        var graphEdges: [GraphEdge] = []

        // Left column: Sources (x ≈ 0.14)
        for (idx, domain) in visibleSources.enumerated() {
            let y = distributedY(index: idx, total: visibleSources.count, minY: 0.12, maxY: 0.88)
            let xOffset: CGFloat = (idx % 2 == 0) ? 0.10 : 0.17
            let count = notes.filter { cleanedDomain(for: $0) == domain }.count
            graphNodes.append(GraphNode(
                id: "src:\(domain)",
                label: domain,
                detail: "来源域名 · 库中共 \(count) 条笔记",
                kind: .source(domain: domain, count: count),
                normalizedPoint: CGPoint(x: xOffset, y: y),
                radius: min(13, max(7.5, 6.5 + CGFloat(count) * 0.35))
            ))
        }

        // Center column: Notes (x ≈ 0.48)
        for (idx, note) in pickedNotes.enumerated() {
            let y = distributedY(index: idx, total: pickedNotes.count, minY: 0.08, maxY: 0.92)
            let waveX: CGFloat = 0.48 + sin(CGFloat(idx) * 1.1) * 0.06
            let domain = cleanedDomain(for: note)
            let cat = note.category?.name ?? "未分类"
            let id = "note:\(note.id.uuidString)"
            let cDeg = confirmedDegree[note.id] ?? 0
            let sDeg = suggestedDegree[note.id] ?? 0
            let linkSummary = (cDeg > 0 || sDeg > 0) ? " · 已确认 \(cDeg) / 提议 \(sDeg)" : ""
            graphNodes.append(GraphNode(
                id: id,
                label: note.title.isEmpty ? "未命名笔记" : note.title,
                detail: "\(domain.isEmpty ? "本地笔记" : domain) · \(cat)\(linkSummary)",
                kind: .note(id: note.id, domain: domain, category: cat),
                normalizedPoint: CGPoint(x: waveX, y: y),
                radius: (cDeg > 0 || note.pinned) ? 11.5 : 9.0
            ))
            if visibleCategorySet.contains(cat) {
                graphEdges.append(GraphEdge(id: "\(id)->cat:\(cat)", fromID: id, toID: "cat:\(cat)", kind: .noteToCategory, curveSign: 1))
            }
            if !domain.isEmpty && visibleSources.contains(domain) {
                graphEdges.append(GraphEdge(id: "src:\(domain)->\(id)", fromID: "src:\(domain)", toID: id, kind: .sourceToNote, curveSign: 1))
            }
        }

        // Note-to-Note Confirmed Edges (实线)
        for (idx, pair) in visibleConfirmedPairs.enumerated() {
            let fromID = "note:\(pair.0.uuidString)"
            let toID = "note:\(pair.1.uuidString)"
            graphEdges.append(GraphEdge(
                id: "confirmed:\(LinkDiscoveryService.unorderedPairKey(pair.0, pair.1))",
                fromID: fromID,
                toID: toID,
                kind: .confirmedNoteLink,
                curveSign: idx % 2 == 0 ? -1 : 1
            ))
        }

        // Note-to-Note Suggested Edges (虚线灰边)
        for (idx, pair) in visibleSuggestedPairs.enumerated() {
            let fromID = "note:\(pair.firstID.uuidString)"
            let toID = "note:\(pair.secondID.uuidString)"
            graphEdges.append(GraphEdge(
                id: "suggested:\(pair.id)",
                fromID: fromID,
                toID: toID,
                kind: .suggestedNoteLink,
                curveSign: idx % 2 == 0 ? 1 : -1
            ))
        }

        // Right column: Categories (x ≈ 0.84)
        for (idx, catName) in visibleCategories.enumerated() {
            let y = distributedY(index: idx, total: visibleCategories.count, minY: 0.14, maxY: 0.86)
            let xOffset: CGFloat = visibleCategories.count == 1 ? 0.82 : ((idx % 2 == 0) ? 0.86 : 0.79)
            let count = catCounts[catName] ?? 0
            let radius = min(24, max(13, 12 + sqrt(CGFloat(count)) * 1.35))
            graphNodes.append(GraphNode(
                id: "cat:\(catName)",
                label: catName,
                detail: "分类 · 共 \(count) 条笔记\(catName == "未分类" ? "（锁定分类）" : "")",
                kind: .category(name: catName, count: count),
                normalizedPoint: CGPoint(x: xOffset, y: y),
                radius: radius
            ))
        }

        return GraphSnapshot(
            nodes: graphNodes,
            edges: graphEdges,
            activeCategoryNames: activeCategories,
            uniqueSourceCount: sourceSet.count,
            confirmedLinkCount: visibleConfirmedPairs.count,
            suggestedLinkCount: visibleSuggestedPairs.count
        )
    }

    private func distributedY(index: Int, total: Int, minY: CGFloat, maxY: CGFloat) -> CGFloat {
        guard total > 1 else { return 0.5 }
        return minY + (maxY - minY) * CGFloat(index) / CGFloat(total - 1)
    }

    private func cleanedDomain(for note: Note) -> String {
        if !note.sourceName.isEmpty {
            return note.sourceName.hasPrefix("www.") ? String(note.sourceName.dropFirst(4)) : note.sourceName
        }
        return LocalOrganizer.domain(note.sourceURL) ?? ""
    }
}
