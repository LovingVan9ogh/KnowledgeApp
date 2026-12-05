import SwiftUI
import SwiftData
import StoreKit
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

// MARK: - 屏 5：设置与引擎舱（含 Pro 钛金属卡 + StoreKit 2、AI 双引擎舱、额度条、系统分组与任务 D）

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.colorScheme) private var colorScheme
    @Environment(ThemeStore.self) private var theme
    @Query private var notes: [Note]
    @Query private var categories: [Category]
    @Query private var links: [NoteLink]

    @AppStorage(TrashService.retentionKey) private var retentionDays = TrashService.defaultRetentionDays
    @AppStorage("detail.widthMode") private var detailWidthMode = 0
    @AppStorage(CaptureSettings.autoSaveKey, store: CaptureSettings.store) private var autoSaveOnPaste = true
    @AppStorage("sync.icloudPreferred") private var icloudPreferred = true

    @State private var showingProSheet = false
    @State private var showingCategoryHabitSheet = false
    @State private var exportMessage = ""
    @State private var markdownExportReport: MarkdownFolderExportReport? = nil
    @State private var exportingMarkdownFolder = false
    #if !os(macOS)
    @State private var pickingMarkdownFolder = false
    #endif
    @State private var confirmEmptyTrash = false
    @State private var habitEpoch = 0

    private var activeNotes: [Note] {
        notes.filter { !$0.isTrashed }
    }

    private var trashedCount: Int {
        notes.filter(\.isTrashed).count
    }

    private var monthlyActiveCount: Int {
        let now = Date()
        let cal = Calendar.current
        return activeNotes.filter { cal.isDate($0.createdAt, equalTo: now, toGranularity: .month) }.count
    }

    private var domainOverrideCount: Int {
        _ = habitEpoch
        return (UserDefaults.standard.dictionary(forKey: "local.categoryOverrides") as? [String: String])?.count ?? 0
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ProMembershipCard {
                        showingProSheet = true
                    }

                    AIEngineCockpitSection()

                    FreeQuotaCard(
                        monthlyUsed: monthlyActiveCount,
                        monthlyLimit: 30,
                        totalActive: activeNotes.count
                    )

                    SettingsAppearanceCard()

                    LocalExcerptMaintenanceCard(notes: notes, context: context)

                    systemAndDataCard

                    captureAndReadingCard

                    trashCard

                    privacyPromiseCard

                    aboutCard
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
            }
            .background { AmbientBackgroundView() }
            .navigationTitle("设置")
            #if !os(macOS)
            .toolbar { ToolbarItem { Button("完成") { dismiss() } } }
            #endif
        }
        .sheet(isPresented: $showingProSheet) {
            ProStoreKitSheet()
        }
        .sheet(isPresented: $showingCategoryHabitSheet, onDismiss: { habitEpoch += 1 }) {
            CategoryHabitManagerSheet(notes: activeNotes)
        }
        .alert("清空垃圾桶？", isPresented: $confirmEmptyTrash) {
            Button("彻底删除", role: .destructive) {
                for note in notes where note.isTrashed { context.delete(note) }
                try? context.save()
            }
            Button("取消", role: .cancel) { }
        } message: {
            Text("共 \(trashedCount) 条，真的就没有了，找不回来了。")
        }
        #if !os(macOS)
        .fileImporter(
            isPresented: $pickingMarkdownFolder,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let folderURL = urls.first {
                    runAllMarkdownExport(to: folderURL)
                }
            case .failure(let error):
                exportMessage = "未选择文件夹：\(error.localizedDescription)"
            }
        }
        #endif
        .frame(minWidth: 320, minHeight: 360)
    }

    // MARK: - 系统与数据分组

    private var systemAndDataCard: some View {
        let accent = theme.accentColor(for: colorScheme)
        return VStack(alignment: .leading, spacing: 12) {
            SettingsSectionHeader(title: "系统与数据", trailing: "LOCAL FIRST")

            // 1. iCloud 多端同步
            VStack(alignment: .leading, spacing: 6) {
                Toggle(isOn: $icloudPreferred) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Image(systemName: "icloud.and.arrow.up")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(accent)
                            Text("iCloud 多端同步")
                                .font(Notion.Font.secondary.weight(.semibold))
                                .foregroundStyle(Notion.Palette.ink)
                        }
                        Text(StorageStatus.message)
                            .font(Notion.Font.caption)
                            .foregroundStyle(Notion.Palette.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                #if os(macOS)
                .toggleStyle(.switch)
                #endif
            }

            Divider().overlay(Notion.Palette.hairline)

            // 2. 分类与习惯记忆
            Button {
                showingCategoryHabitSheet = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "folder.badge.gearshape")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(accent)
                        .frame(width: 22)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("分类与习惯记忆")
                            .font(Notion.Font.secondary.weight(.semibold))
                            .foregroundStyle(Notion.Palette.ink)
                        Text("11 个固定分类 · 未分类已锁定 · \(domainOverrideCount) 条域名记忆")
                            .font(Notion.Font.caption)
                            .foregroundStyle(Notion.Palette.secondary)
                    }
                    Spacer()
                    Text("管理")
                        .font(Notion.Font.caption.weight(.medium))
                        .foregroundStyle(accent)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Notion.Palette.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Divider().overlay(Notion.Palette.hairline)

            // 3. 整库导出备份
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 6) {
                    Image(systemName: "square.and.arrow.up.on.square")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(accent)
                    Text("整库导出备份")
                        .font(Notion.Font.secondary.weight(.semibold))
                        .foregroundStyle(Notion.Palette.ink)
                    Spacer()
                    Text("\(activeNotes.count) 条在库")
                        .v2MonospacedMeta()
                        .foregroundStyle(Notion.Palette.tertiary)
                }

                Text("把全部在库笔记逐篇导出为独立 .md 文件（含 YAML frontmatter、库内原文原样写入、本地图片相对路径引用）；导出为纯只读操作，绝不修改数据库。")
                    .font(Notion.Font.caption)
                    .foregroundStyle(Notion.Palette.secondary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)

                FlowLayout(spacing: 8) {
                    Button {
                        pickFolderAndExportAllMarkdown()
                    } label: {
                        HStack(spacing: 5) {
                            if exportingMarkdownFolder {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "folder.badge.plus")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            Text(exportingMarkdownFolder ? "正在导出 Markdown…" : "一键导出全部为 Markdown")
                                .font(Notion.Font.caption.weight(.semibold))
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(exportingMarkdownFolder || activeNotes.isEmpty)

                    Button {
                        exportBundle()
                    } label: {
                        Label("导出 JSON + Markdown 合集", systemImage: "archivebox")
                            .font(Notion.Font.caption.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        exportJSONOnly()
                    } label: {
                        Text("仅导出 JSON")
                            .font(Notion.Font.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        exportMarkdownOnly()
                    } label: {
                        Text("单文件 Markdown")
                            .font(Notion.Font.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if let report = markdownExportReport {
                    markdownExportReportBox(report, accent: accent)
                }

                if !exportMessage.isEmpty {
                    Text(exportMessage)
                        .font(Notion.Font.caption)
                        .foregroundStyle(Notion.Palette.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .v2GlassCard(cornerRadius: 16)
    }

    private var captureAndReadingCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsSectionHeader(title: "收录与阅读", trailing: nil)

            Toggle(isOn: $autoSaveOnPaste) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("粘贴自动保存")
                        .font(Notion.Font.secondary.weight(.semibold))
                        .foregroundStyle(Notion.Palette.ink)
                    Text("粘贴后立即保存，链接会在后台走 4 步端侧整理。")
                        .font(Notion.Font.caption)
                        .foregroundStyle(Notion.Palette.secondary)
                }
            }
            #if os(macOS)
            .toggleStyle(.switch)
            #endif

            Divider().overlay(Notion.Palette.hairline)

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("详情页正文宽度")
                        .font(Notion.Font.secondary.weight(.semibold))
                        .foregroundStyle(Notion.Palette.ink)
                    Text("标准宽度收窄到 680pt；全幅占满详情页。")
                        .font(Notion.Font.caption)
                        .foregroundStyle(Notion.Palette.secondary)
                }
                Spacer(minLength: 8)
                Picker("正文宽度", selection: $detailWidthMode) {
                    Text("标准").tag(0)
                    Text("全幅").tag(1)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 132)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .v2GlassCard(cornerRadius: 16)
    }

    private var trashCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingsSectionHeader(title: "垃圾桶", trailing: "\(trashedCount) 条")

            HStack {
                Text("自动清空期限")
                    .font(Notion.Font.secondary)
                    .foregroundStyle(Notion.Palette.ink)
                Spacer()
                Picker("自动清空", selection: $retentionDays) {
                    Text("7 天").tag(7)
                    Text("30 天").tag(30)
                    Text("90 天").tag(90)
                    Text("180 天").tag(180)
                    Text("永不").tag(0)
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }

            HStack {
                Text("垃圾桶里的笔记到期后自动彻底删除，无法恢复。")
                    .font(Notion.Font.caption)
                    .foregroundStyle(Notion.Palette.secondary)
                Spacer(minLength: 8)
                Button("清空垃圾桶", role: .destructive) { confirmEmptyTrash = true }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(trashedCount == 0)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .v2GlassCard(cornerRadius: 16)
    }

    private var privacyPromiseCard: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(AppTheme.Semantic.localGreen)
                .frame(width: 34, height: 34)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(AppTheme.Semantic.localGreen.opacity(colorScheme == .dark ? 0.14 : 0.10))
                )
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("隐私承诺")
                        .font(Notion.Font.secondary.weight(.semibold))
                        .foregroundStyle(Notion.Palette.ink)
                    Spacer()
                    Text("100% 本地")
                        .v2MonospacedMeta()
                        .foregroundStyle(colorScheme == .dark ? AppTheme.Semantic.localGreen : Color(hex: 0x15803D))
                }
                Text("零账号登录 · 零追踪 SDK · 永久零广告 · 数据 100% 本地优先。未保存自定义 API Key 时，笔记文字绝不离开本机。")
                    .font(Notion.Font.caption)
                    .foregroundStyle(Notion.Palette.secondary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .v2GlassCard(cornerRadius: 16)
    }

    private var aboutCard: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("关于")
                    .font(Notion.Font.secondary.weight(.semibold))
                    .foregroundStyle(Notion.Palette.ink)
                Text("在库 \(activeNotes.count) 条笔记 · 垃圾桶 \(trashedCount) 条")
                    .v2MonospacedMeta()
                    .foregroundStyle(Notion.Palette.tertiary)
            }
            Spacer()
            Text("KnowledgeApp · M2")
                .v2MonospacedMeta()
                .foregroundStyle(Notion.Palette.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .v2GlassCard(cornerRadius: 14)
    }

    private func markdownExportReportBox(_ report: MarkdownFolderExportReport, accent: Color) -> some View {
        let hasFailure = report.failedCount > 0
        let statusColor = hasFailure
            ? AppTheme.Semantic.partialAmber
            : (colorScheme == .dark ? AppTheme.Semantic.localGreen : Color(hex: 0x15803D))

        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: hasFailure ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(statusColor)
                Text("导出完成：成功 \(report.succeededCount) 条 · 失败 \(report.failedCount) 条")
                    .v2MonospacedMeta()
                    .foregroundStyle(statusColor)
                if report.exportedAssetCount > 0 {
                    Text("· 附件 \(report.exportedAssetCount) 张")
                        .v2MonospacedMeta()
                        .foregroundStyle(Notion.Palette.secondary)
                }
                Spacer(minLength: 4)
                #if os(macOS)
                Button("在访达中显示") {
                    NSWorkspace.shared.activateFileViewerSelecting([report.directoryURL])
                }
                .buttonStyle(.plain)
                .font(Notion.Font.caption.weight(.medium))
                .foregroundStyle(accent)
                #endif
            }

            Text(report.directoryURL.path)
                .v2MonospacedMeta()
                .foregroundStyle(Notion.Palette.tertiary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

            if !report.failures.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("失败明细（共 \(report.failures.count) 条）：")
                        .font(Notion.Font.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.Semantic.partialAmber)
                    ForEach(report.failures) { item in
                        Text("· \(item.title)：\(item.reason)")
                            .font(Notion.Font.caption)
                            .foregroundStyle(Notion.Palette.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            if !report.unexportedAssets.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text("未导出本地图片附件（共 \(report.unexportedAssets.count) 项，已在 .md 内写明原因）：")
                        .font(Notion.Font.caption.weight(.semibold))
                        .foregroundStyle(Notion.Palette.secondary)
                    ForEach(Array(report.unexportedAssets.prefix(5))) { item in
                        Text("· \(item.noteTitle)：\(item.reason)")
                            .font(Notion.Font.caption)
                            .foregroundStyle(Notion.Palette.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if report.unexportedAssets.count > 5 {
                        Text("…其余 \(report.unexportedAssets.count - 5) 项详见对应 .md 文件末尾说明")
                            .font(Notion.Font.caption)
                            .foregroundStyle(Notion.Palette.tertiary)
                    }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(statusColor.opacity(colorScheme == .dark ? 0.11 : 0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(statusColor.opacity(0.28), lineWidth: 0.6)
        )
    }

    private func pickFolderAndExportAllMarkdown() {
        guard !exportingMarkdownFolder, !activeNotes.isEmpty else { return }
        #if os(macOS)
        let panel = NSOpenPanel()
        panel.title = "选择 Markdown 导出文件夹"
        panel.message = "将全部 \(activeNotes.count) 条在库笔记逐篇导出为 .md 文件（正文按库内原文原样写入，本地图片存入 assets/ 子目录）。"
        panel.prompt = "导出到此文件夹"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let folderURL = panel.url else { return }
        runAllMarkdownExport(to: folderURL)
        #else
        pickingMarkdownFolder = true
        #endif
    }

    private func runAllMarkdownExport(to folderURL: URL) {
        exportingMarkdownFolder = true
        exportMessage = ""
        let report = ExportService.exportAllMarkdown(notes: activeNotes, to: folderURL)
        markdownExportReport = report
        exportingMarkdownFolder = false
    }

    private func exportJSONOnly() {
        do {
            let url = try ExportService.libraryJSON(notes: notes, categories: categories, links: links)
            exportMessage = "已导出 JSON：\(url.path)"
        } catch {
            exportMessage = "导出失败：\(error.localizedDescription)"
        }
    }

    private func exportMarkdownOnly() {
        do {
            let url = try ExportService.libraryMarkdown(notes: notes)
            exportMessage = "已导出 Markdown：\(url.path)"
        } catch {
            exportMessage = "导出失败：\(error.localizedDescription)"
        }
    }

    private func exportBundle() {
        do {
            let jsonURL = try ExportService.libraryJSON(notes: notes, categories: categories, links: links)
            let mdURL = try ExportService.libraryMarkdown(notes: notes)
            exportMessage = "整库备份完成：\nJSON：\(jsonURL.path)\nMarkdown：\(mdURL.path)"
        } catch {
            exportMessage = "导出失败：\(error.localizedDescription)"
        }
    }
}

// MARK: - 通用设置卡片节标题

private struct SettingsSectionHeader: View {
    let title: String
    let trailing: String?
    var trailingColor: Color = Notion.Palette.tertiary

    var body: some View {
        HStack {
            Text(title)
                .font(Notion.Font.sectionLabel)
                .foregroundStyle(Notion.Palette.tertiary)
            Spacer()
            if let trailing {
                Text(trailing)
                    .v2MonospacedMeta()
                    .foregroundStyle(trailingColor)
            }
        }
    }
}

// MARK: - 钛金属质感 Pro 卡片 + StoreKit 2 权益展示页（不做真实扣费）

private struct ProMembershipCard: View {
    let onInspectBenefits: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(ThemeStore.self) private var theme

    var body: some View {
        let accent = theme.accentColor(for: colorScheme)
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)

        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .center, spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 11, weight: .bold))
                    Text("KnowledgeApp PRO")
                        .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                }
                .foregroundStyle(Color(hex: 0x7DD3FC))
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Capsule().fill(Color.white.opacity(0.10)))

                Spacer(minLength: 4)

                Text("¥9.9/月 · ¥199 终身买断")
                    .v2MonospacedMeta()
                    .foregroundStyle(Color.white.opacity(0.86))
            }

            Text("释放无限本地知识空间")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(Color.white)

            Text("无限收录 · PDF 文档导入与分段提炼 · 多端 iCloud 同步 · 自定义多模型 API · 知识星图与整库导出 · 永久零广告")
                .font(Notion.Font.caption)
                .foregroundStyle(Color.white.opacity(0.76))
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Text("StoreKit 2 原生接入 · 无第三方广告")
                    .v2MonospacedMeta()
                    .foregroundStyle(Color(hex: 0x34D399).opacity(0.92))
                Spacer()
                Button(action: onInspectBenefits) {
                    HStack(spacing: 4) {
                        Text("查看权益")
                            .font(.system(size: 12, weight: .semibold))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .bold))
                    }
                    .foregroundStyle(Color(hex: 0x081020))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.white.opacity(0.94)))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            shape.fill(
                LinearGradient(
                    colors: colorScheme == .dark
                        ? [Color(hex: 0x162442), Color(hex: 0x0C1324), Color(hex: 0x1C2E52)]
                        : [Color(hex: 0x1E3A5F), Color(hex: 0x152847), Color(hex: 0x264A78)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .overlay(
                shape.fill(
                    LinearGradient(
                        colors: [Color.white.opacity(0.14), Color.clear, accent.opacity(0.12)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            )
        }
        .overlay {
            shape.strokeBorder(
                LinearGradient(
                    colors: [Color.white.opacity(0.28), accent.opacity(0.32), Color.white.opacity(0.08)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: 1
            )
        }
        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.35 : 0.14), radius: 14, y: 6)
    }
}

private struct ProStoreKitSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(ThemeStore.self) private var theme

    private let proStore = ProEntitlementStore.shared

    private static let monthlyProductID = ProEntitlementStore.monthlyProductID
    private static let lifetimeProductID = ProEntitlementStore.lifetimeProductID

    @State private var products: [Product] = []
    @State private var activeEntitlementIDs: Set<String> = []
    @State private var loading = false
    @State private var statusMessage = "正在通过 StoreKit 2 查询商品配置…"

    private let benefits: [(icon: String, title: String, subtitle: String)] = [
        ("infinity", "无限收录额度", "突破免费版每月 30 条额度限制，长文与网页随手存"),
        ("doc.text", "PDF 文档导入与长文分段提炼", "支持拖入或导入 PDF，按目录与章节全篇分段提炼（退订后已导笔记永久保留）"),
        ("icloud.and.arrow.up", "多端 iCloud 同步", "Mac / iPhone / iPad 通过个人私有 iCloud 静默同步"),
        ("cpu", "自定义多模型 API（BYOK）", "自由接入 OpenAI / Claude / DeepSeek / Qwen / Kimi，密钥仅存钥匙串"),
        ("point.3.connected.trianglepath.dotted", "知识星图与整库批量导出", "空间神经关联视图 + 一键导出整库 JSON 与 Markdown"),
        ("hand.raised.slash", "永久零广告 · 零追踪", "无第三方广告 SDK，不请求 ATT 追踪，隐私标签不收集任何数据")
    ]

    var body: some View {
        let accent = theme.accentColor(for: colorScheme)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Label("KnowledgeApp PRO", systemImage: "sparkles")
                                .font(.system(size: 13, weight: .bold, design: .monospaced))
                                .foregroundStyle(accent)
                            Spacer()
                            if proStore.isPro {
                                Text(proStore.isStoreKitVerifiedPro ? "已激活 PRO" : "PRO 预览中")
                                    .v2MonospacedMeta()
                                    .foregroundStyle(AppTheme.Semantic.localGreen)
                            }
                        }
                        Text("一次买断或按月订阅，所有数据永远属于你")
                            .font(Notion.Font.h2)
                            .foregroundStyle(Notion.Palette.ink)
                    }

                    // 两个方案卡片（优先显示 StoreKit 2 真实 Product 价格，未配置商店环境时回退标准定价）
                    HStack(spacing: 10) {
                        planCard(
                            title: "月度订阅",
                            price: displayPrice(for: Self.monthlyProductID, fallback: "¥9.9 / 月"),
                            note: "灵活按月 · 随时可取消",
                            highlighted: false
                        )
                        planCard(
                            title: "终身买断",
                            price: displayPrice(for: Self.lifetimeProductID, fallback: "¥199"),
                            note: "一次购买 · 永久有效",
                            highlighted: true
                        )
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text("合规权益清单")
                            .font(Notion.Font.sectionLabel)
                            .foregroundStyle(Notion.Palette.tertiary)
                        ForEach(benefits, id: \.title) { item in
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: item.icon)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(accent)
                                    .frame(width: 22, height: 22)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title)
                                        .font(Notion.Font.secondary.weight(.semibold))
                                        .foregroundStyle(Notion.Palette.ink)
                                    Text(item.subtitle)
                                        .font(Notion.Font.caption)
                                        .foregroundStyle(Notion.Palette.secondary)
                                }
                            }
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .v2GlassCard(cornerRadius: 16)

                    // StoreKit 2 状态说明（明确不做真实扣费流程）
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            if loading {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "checkmark.seal")
                                    .font(.system(size: 12))
                                    .foregroundStyle(AppTheme.Semantic.localGreen)
                            }
                            Text("StoreKit 2 接入状态（展示模式 · 不触发扣费）")
                                .font(Notion.Font.caption.weight(.semibold))
                                .foregroundStyle(Notion.Palette.ink)
                        }
                        Text(statusMessage)
                            .font(Notion.Font.caption)
                            .foregroundStyle(Notion.Palette.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        Button {
                            Task { await refreshStoreKitStatus(syncAppStore: true) }
                        } label: {
                            Label("刷新 StoreKit 2 商品与已购权益状态", systemImage: "arrow.clockwise")
                                .font(Notion.Font.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(loading)

                        #if DEBUG
                        Divider().opacity(0.45)
                        Toggle(isOn: Binding(
                            get: { proStore.debugPreviewOverride },
                            set: { proStore.debugPreviewOverride = $0 }
                        )) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("开发调试：模拟 Pro 会员身份")
                                    .font(Notion.Font.caption.weight(.semibold))
                                    .foregroundStyle(Notion.Palette.ink)
                                Text("仅 Debug 本地构建可见，默认关闭（免费版）；用于验证免费 / 会员 / 退订切换，不触发扣费。")
                                    .font(.system(size: 11))
                                    .foregroundStyle(Notion.Palette.tertiary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        #endif
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .v2GlassCard(cornerRadius: 14)
                }
                .padding(18)
            }
            .background { AmbientBackgroundView() }
            .navigationTitle("KnowledgeApp PRO")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .frame(minWidth: 440, minHeight: 500)
        .task {
            await refreshStoreKitStatus(syncAppStore: false)
        }
    }

    private func displayPrice(for id: String, fallback: String) -> String {
        products.first(where: { $0.id == id })?.displayPrice ?? fallback
    }

    private func planCard(title: String, price: String, note: String, highlighted: Bool) -> some View {
        let accent = theme.accentColor(for: colorScheme)
        return VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(Notion.Font.caption.weight(.semibold))
                .foregroundStyle(highlighted ? accent : Notion.Palette.secondary)
            Text(price)
                .font(.system(size: 20, weight: .bold, design: .monospaced))
                .foregroundStyle(Notion.Palette.ink)
            Text(note)
                .font(Notion.Font.caption)
                .foregroundStyle(Notion.Palette.tertiary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .v2GlassCard(cornerRadius: 14, highlighted: highlighted)
    }

    @MainActor
    private func refreshStoreKitStatus(syncAppStore: Bool) async {
        loading = true
        defer { loading = false }
        if syncAppStore {
            try? await AppStore.sync()
        }
        do {
            let loaded = try await Product.products(for: [Self.monthlyProductID, Self.lifetimeProductID])
            products = loaded
            var owned: Set<String> = []
            for await verification in Transaction.currentEntitlements {
                if case .verified(let tx) = verification, tx.revocationDate == nil {
                    owned.insert(tx.productID)
                }
            }
            activeEntitlementIDs = owned
            proStore.applyVerifiedEntitlements(owned)
            if loaded.isEmpty {
                statusMessage = "StoreKit 2 接口已就绪；当前本地开发签名未绑定 App Store Connect 商品，展示标准定价（¥9.9/月、¥199 买断），不发起真实扣费。"
            } else {
                statusMessage = "已通过 StoreKit 2 读取 \(loaded.count) 项商品配置，当前已购权益 \(owned.count) 项（预览模式不触发扣费）。"
            }
        } catch {
            statusMessage = "StoreKit 2 查询已安全回退为标准定价展示（\(error.localizedDescription)）。"
        }
    }
}

// MARK: - AI 推理引擎舱（可视化双卡切换 + Keychain 安全存储）

private struct AIEngineCockpitSection: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(ThemeStore.self) private var theme

    @AppStorage("ai.cockpitTab") private var selectedTab = 0 // 0 = Apple 本机模型, 1 = 自带 API (BYOK)
    @AppStorage("ai.provider") private var providerID = AIProvider.openAI.rawValue
    @AppStorage("ai.baseURL") private var baseURL = AIProvider.openAI.baseURL
    @AppStorage("ai.model") private var model = AIProvider.openAI.model

    @State private var keyInput = ""
    @State private var hasKey = false
    @State private var aiMessage = ""
    @State private var testing = false
    @State private var lastTestResult: ConnectionTestResult? = nil
    @State private var editingManualTotal = false
    @State private var manualTotalInput = ""
    @FocusState private var focusedField: Field?

    private var usageTracker: APIUsageTracker { APIUsageTracker.shared }
    private var balanceStore: APIBalanceStore { APIBalanceStore.shared }

    private enum Field: Hashable {
        case baseURL, model, apiKey
    }

    private var provider: AIProvider {
        AIProvider(rawValue: providerID) ?? .openAI
    }

    private var onDeviceAvailable: Bool {
        OrganizationService.onDeviceAvailable
    }

    var body: some View {
        let accent = theme.accentColor(for: colorScheme)
        VStack(alignment: .leading, spacing: 12) {
            SettingsSectionHeader(
                title: "AI 推理引擎舱",
                trailing: "密钥仅存钥匙串",
                trailingColor: colorScheme == .dark ? AppTheme.Semantic.localGreen : Color(hex: 0x15803D)
            )

            // 可视化双卡切换：左 Apple 本机模型 / 右 自带 API (BYOK)
            HStack(spacing: 10) {
                engineCard(
                    isSelected: selectedTab == 0,
                    title: "Apple 本机模型",
                    subtitle: onDeviceAvailable
                        ? "默认免费 · 完全离线 · 数据不出设备"
                        : "当前设备/地区暂不支持，已自动回退本地规则或可切右侧 API",
                    trailing: {
                        HStack(spacing: 4) {
                            if onDeviceAvailable {
                                PulseDotView(color: AppTheme.Semantic.localGreen, size: 6)
                                Text("可用")
                                    .v2MonospacedMeta()
                                    .foregroundStyle(AppTheme.Semantic.localGreen)
                            } else {
                                Circle()
                                    .fill(AppTheme.Semantic.partialAmber)
                                    .frame(width: 6, height: 6)
                                Text("回退")
                                    .v2MonospacedMeta()
                                    .foregroundStyle(AppTheme.Semantic.partialAmber)
                            }
                        }
                    },
                    action: { selectedTab = 0 }
                )

                engineCard(
                    isSelected: selectedTab == 1,
                    title: "自带 API（BYOK）",
                    subtitle: "OpenAI / Claude / DeepSeek / Qwen / Kimi / 自定义",
                    trailing: {
                        HStack(spacing: 3) {
                            if hasKey {
                                Image(systemName: "checkmark.shield.fill")
                                    .font(.system(size: 10, weight: .semibold))
                            }
                            Text(hasKey ? "KEYCHAIN" : "BYOK")
                                .v2MonospacedMeta()
                        }
                        .foregroundStyle(hasKey ? AppTheme.Semantic.localGreen : Notion.Palette.tertiary)
                    },
                    action: { selectedTab = 1 }
                )
            }

            if selectedTab == 0 {
                onDeviceDetailPanel(accent: accent)
            } else {
                byokConfigPanel(accent: accent)
            }

            if selectedTab == 1 || !usageTracker.records.isEmpty {
                apiUsagePanel(accent: accent)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .v2GlassCard(cornerRadius: 16)
        .onAppear {
            refreshKeyStatus(for: provider)
            focusedField = nil
            DispatchQueue.main.async { focusedField = nil }
            triggerLiveBalanceRefreshIfEligible(for: provider)
        }
        .onChange(of: providerID) { _, newValue in
            let next = AIProvider(rawValue: newValue) ?? .openAI
            baseURL = next.baseURL
            model = next.model
            keyInput = ""
            aiMessage = ""
            lastTestResult = nil
            editingManualTotal = false
            manualTotalInput = ""
            refreshKeyStatus(for: next)
            triggerLiveBalanceRefreshIfEligible(for: next)
        }
        .onChange(of: baseURL) { _, _ in
            aiMessage = ""
            lastTestResult = nil
        }
        .onChange(of: model) { _, _ in
            aiMessage = ""
            lastTestResult = nil
        }
    }

    private func engineCard<Trailing: View>(
        isSelected: Bool,
        title: String,
        subtitle: String,
        @ViewBuilder trailing: () -> Trailing,
        action: @escaping () -> Void
    ) -> some View {
        let accent = theme.accentColor(for: colorScheme)
        return Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Notion.Palette.ink)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    trailing()
                }
                Text(subtitle)
                    .font(Notion.Font.caption)
                    .foregroundStyle(Notion.Palette.secondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(11)
            .frame(maxWidth: .infinity, minHeight: 74, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(
                        isSelected
                            ? accent.opacity(colorScheme == .dark ? 0.14 : 0.08)
                            : Notion.Palette.ink.opacity(colorScheme == .dark ? 0.05 : 0.03)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isSelected ? accent.opacity(colorScheme == .dark ? 0.65 : 0.55) : Notion.Palette.hairline,
                        lineWidth: isSelected ? 1.2 : 0.6
                    )
            )
        }
        .buttonStyle(.plain)
    }

    private func onDeviceDetailPanel(accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: onDeviceAvailable ? "cpu" : "checkmark.shield")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(onDeviceAvailable ? AppTheme.Semantic.localGreen : accent)
                Text(onDeviceAvailable ? "Apple 本机模型已就绪" : "当前以纯本地规则运行（零联网）")
                    .font(Notion.Font.secondary.weight(.semibold))
                    .foregroundStyle(Notion.Palette.ink)
            }
            Text(
                onDeviceAvailable
                    ? "收录后优先调用系统端侧语言模型提炼摘要、要点与关键词标签，全程离线运行，数据不出设备。"
                    : "老设备或系统未开启 Apple Intelligence 时，自动无缝降级为本地规则整理，无需联网服务；如需深度语义总结可切换右侧「自带 API」。"
            )
            .font(Notion.Font.caption)
            .foregroundStyle(Notion.Palette.secondary)
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)

            if !onDeviceAvailable {
                Button {
                    selectedTab = 1
                } label: {
                    HStack(spacing: 4) {
                        Text("去配置自带 API（可选）")
                            .font(Notion.Font.caption.weight(.medium))
                        Image(systemName: "arrow.right")
                            .font(.system(size: 10))
                    }
                    .foregroundStyle(accent)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Notion.Palette.ink.opacity(colorScheme == .dark ? 0.04 : 0.03))
        )
    }

    private func byokConfigPanel(accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("服务商")
                    .font(Notion.Font.secondary)
                    .foregroundStyle(Notion.Palette.secondary)
                Spacer()
                Picker("服务商", selection: $providerID) {
                    ForEach(AIProvider.allCases) { item in
                        Text(item.name).tag(item.id)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }

            VStack(alignment: .leading, spacing: 6) {
                fieldRow(label: "Base URL") {
                    TextField(
                        provider.baseURL.isEmpty ? "https://your-endpoint.example/v1" : provider.baseURL,
                        text: $baseURL
                    )
                        .textFieldStyle(.plain)
                        .font(Notion.Font.secondary)
                        .autocorrectionDisabled()
                        .focused($focusedField, equals: .baseURL)
                }
                fieldRow(label: "模型名") {
                    TextField(
                        provider.model.isEmpty ? "输入模型名称" : provider.model,
                        text: $model
                    )
                        .textFieldStyle(.plain)
                        .font(Notion.Font.secondary)
                        .autocorrectionDisabled()
                        .focused($focusedField, equals: .model)
                }
                fieldRow(label: "API Key") {
                    SecureField(hasKey ? "已安全保存在系统钥匙串（重新输入可覆盖）" : "输入 API Key（仅存钥匙串）", text: $keyInput)
                        .textFieldStyle(.plain)
                        .font(Notion.Font.secondary)
                        .autocorrectionDisabled()
                        .focused($focusedField, equals: .apiKey)
                        .onSubmit { saveKey() }
                }
            }

            HStack(spacing: 8) {
                Button("保存 API key") { saveKey() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(testing || keyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Button("测试连接") { testConnection() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(testing || !hasKey)

                if hasKey {
                    Button("清除 Key", role: .destructive) { deleteKey() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(testing)
                }

                if testing {
                    ProgressView().controlSize(.small)
                }
            }

            if let result = lastTestResult {
                let statusColor = result.success
                    ? (colorScheme == .dark ? AppTheme.Semantic.localGreen : Color(hex: 0x15803D))
                    : AppTheme.Semantic.partialAmber
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: result.success ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(statusColor)
                        .padding(.top, 1)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(result.success ? "连接成功" : "连接失败")
                                .font(Notion.Font.caption.weight(.semibold))
                                .foregroundStyle(statusColor)
                            Text(String(format: "耗时 %.2fs", result.elapsedSeconds))
                                .v2MonospacedMeta()
                                .foregroundStyle(Notion.Palette.tertiary)
                        }
                        Text(result.detail)
                            .font(Notion.Font.caption)
                            .foregroundStyle(Notion.Palette.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(statusColor.opacity(colorScheme == .dark ? 0.12 : 0.08))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(statusColor.opacity(0.28), lineWidth: 0.6)
                )
            } else if !aiMessage.isEmpty {
                Text(aiMessage)
                    .font(Notion.Font.caption)
                    .foregroundStyle(aiMessage.contains("成功") || aiMessage.contains("已保存") ? AppTheme.Semantic.localGreen : Notion.Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text("API Key 强制保存在系统 Keychain，不写入 UserDefaults 也不随 CloudKit 同步；不填 Key 或 API 失败时整理自动回退本地规则（LOCAL）。")
                .font(Notion.Font.caption)
                .foregroundStyle(Notion.Palette.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Notion.Palette.ink.opacity(colorScheme == .dark ? 0.04 : 0.03))
        )
        .disabled(testing)
    }

    private func apiUsagePanel(accent: Color) -> some View {
        let records = usageTracker.records
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "chart.bar.doc.horizontal")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(accent)
                Text("API Token 用量")
                    .font(Notion.Font.secondary.weight(.semibold))
                    .foregroundStyle(Notion.Palette.ink)
                Spacer(minLength: 6)
                if !records.isEmpty {
                    Text(
                        usageTracker.hasAnyTokenNumbers
                            ? "\(records.count) 次 · \(usageTracker.totalTokens) tok"
                            : "\(records.count) 次调用"
                    )
                    .v2MonospacedMeta()
                    .foregroundStyle(accent)

                    Button {
                        usageTracker.clear()
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Notion.Palette.tertiary)
                            .padding(4)
                    }
                    .buttonStyle(.plain)
                    .help("清空本地 Token 统计记录")
                    .accessibilityLabel("清空 Token 记录")
                }
            }

            if hasKey {
                balanceProgressSection(accent: accent)
                Divider().overlay(Notion.Palette.hairline)
            }

            if records.isEmpty {
                Text("尚无 API 调用记录；完成 API 整理、问答或最小对话连接探测后，将在此实时显示每次调用的 prompt / completion token 数。")
                    .font(Notion.Font.caption)
                    .foregroundStyle(Notion.Palette.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                if usageTracker.hasAnyTokenNumbers {
                    Text("累计 prompt \(usageTracker.totalPromptTokens) · completion \(usageTracker.totalCompletionTokens) · 共 \(usageTracker.totalTokens) tok")
                        .v2MonospacedMeta()
                        .foregroundStyle(Notion.Palette.secondary)
                }

                VStack(spacing: 6) {
                    ForEach(Array(records.prefix(5))) { item in
                        HStack(spacing: 6) {
                            Text(item.purpose)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(accent)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .fill(accent.opacity(colorScheme == .dark ? 0.14 : 0.10))
                                )
                            Text(item.model)
                                .v2MonospacedMeta()
                                .foregroundStyle(Notion.Palette.ink)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer(minLength: 4)
                            Text(usageTokenText(for: item))
                                .v2MonospacedMeta()
                                .foregroundStyle(Notion.Palette.secondary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                            Text(item.timestamp.formatted(.dateTime.hour().minute().second()))
                                .v2MonospacedMeta()
                                .foregroundStyle(Notion.Palette.tertiary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                }
            }

            Text("仅按服务商接口实际返回展示 token 数；未接入实时官方价目表，不估算或编造费用。")
                .font(Notion.Font.caption)
                .foregroundStyle(Notion.Palette.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Notion.Palette.ink.opacity(colorScheme == .dark ? 0.04 : 0.03))
        )
    }

    @ViewBuilder
    private func balanceProgressSection(accent: Color) -> some View {
        let activeProvider = provider
        VStack(alignment: .leading, spacing: 6) {
            if activeProvider.supportsLiveBalanceAPI {
                let snapshot = balanceStore.snapshot(for: activeProvider)
                let isLoading = balanceStore.isLoading(for: activeProvider)
                let failed = balanceStore.didLastRefreshFail(for: activeProvider)

                HStack(spacing: 6) {
                    Text("\(activeProvider.name) 余额")
                        .font(Notion.Font.caption.weight(.semibold))
                        .foregroundStyle(Notion.Palette.ink)
                    Spacer(minLength: 4)
                    Button {
                        beginEditingManualTotal(for: activeProvider)
                    } label: {
                        Text(balanceStore.manualTotalValue(for: activeProvider) == nil ? "设总量" : "改总量")
                            .font(Notion.Font.caption)
                            .foregroundStyle(accent)
                    }
                    .buttonStyle(.plain)

                    Button {
                        Task { @MainActor in
                            await balanceStore.refreshBalance(for: activeProvider, baseURL: baseURL)
                        }
                    } label: {
                        if isLoading {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(accent)
                                .padding(3)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(isLoading)
                    .help("手动刷新 \(activeProvider.name) 只读余额")
                    .accessibilityLabel("刷新余额")
                }

                if let snapshot {
                    let denom = max(snapshot.remainingAmount, balanceStore.denominatorAmount(for: activeProvider) ?? snapshot.remainingAmount)
                    let fraction = denom > 0 ? min(1, max(0, snapshot.remainingAmount / denom)) : 0
                    let percent = Int((fraction * 100).rounded())
                    let sym = snapshot.currencySymbol

                    HStack(spacing: 8) {
                        balanceBar(fraction: fraction, accent: accent)
                        Text("剩余 \(percent)%")
                            .v2MonospacedMeta()
                            .foregroundStyle(accent)
                            .fixedSize(horizontal: true, vertical: false)
                    }

                    HStack(spacing: 6) {
                        Text("剩余 \(sym)\(formatAmount(snapshot.remainingAmount)) / 总量 \(sym)\(formatAmount(denom))")
                            .v2MonospacedMeta()
                            .foregroundStyle(Notion.Palette.secondary)
                        Spacer(minLength: 4)
                        Text(
                            failed
                                ? "上次 \(snapshot.fetchedAt.formatted(.dateTime.hour().minute())) · 刷新失败已保留"
                                : "更新于 \(snapshot.fetchedAt.formatted(.dateTime.hour().minute()))"
                        )
                        .v2MonospacedMeta()
                        .foregroundStyle(Notion.Palette.tertiary)
                        .lineLimit(1)
                    }

                    if !snapshot.isAvailable || snapshot.remainingAmount <= 0 {
                        Text("余额不足（调用接口可能返回 402），请前往官网充值。")
                            .font(Notion.Font.caption)
                            .foregroundStyle(AppTheme.Semantic.partialAmber)
                    }
                } else if isLoading {
                    Text("正在查询 \(activeProvider.name) 余额…")
                        .font(Notion.Font.caption)
                        .foregroundStyle(Notion.Palette.tertiary)
                } else {
                    HStack(spacing: 6) {
                        Text(failed ? "暂未获取到余额，请" : "暂未查询到余额，可点击刷新或")
                            .font(Notion.Font.caption)
                            .foregroundStyle(Notion.Palette.tertiary)
                        consoleBalanceLink(for: activeProvider, accent: accent)
                    }
                }
            } else {
                let manualQuota = balanceStore.manualTokenTotal(for: activeProvider)
                let usedTokens = usageTracker.totalTokens(forProviderNamed: activeProvider.name)

                HStack(spacing: 6) {
                    Text("\(activeProvider.name) 套餐额度")
                        .font(Notion.Font.caption.weight(.semibold))
                        .foregroundStyle(Notion.Palette.ink)
                    Spacer(minLength: 4)
                    consoleBalanceLink(for: activeProvider, accent: accent)
                    Button {
                        beginEditingManualTotal(for: activeProvider)
                    } label: {
                        Text(manualQuota == nil ? "设套餐总量" : "改总量")
                            .font(Notion.Font.caption)
                            .foregroundStyle(accent)
                    }
                    .buttonStyle(.plain)
                }

                if let quota = manualQuota, quota > 0 {
                    let remaining = max(0, quota - usedTokens)
                    let fraction = min(1, max(0, Double(remaining) / Double(quota)))
                    let percent = Int((fraction * 100).rounded())

                    HStack(spacing: 8) {
                        balanceBar(fraction: fraction, accent: accent)
                        Text("剩余 \(percent)%")
                            .v2MonospacedMeta()
                            .foregroundStyle(accent)
                            .fixedSize(horizontal: true, vertical: false)
                    }

                    Text("剩余 \(formatTokenCount(remaining)) / 总量 \(formatTokenCount(quota)) tok（已用 \(formatTokenCount(usedTokens)) tok）")
                        .v2MonospacedMeta()
                        .foregroundStyle(Notion.Palette.secondary)
                } else {
                    Text("无公开余额接口，余额请去官网查看；也可手动填写一次套餐 token 总量，按本地用量扣减展示进度。")
                        .font(Notion.Font.caption)
                        .foregroundStyle(Notion.Palette.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if editingManualTotal {
                HStack(spacing: 6) {
                    TextField(
                        activeProvider.supportsLiveBalanceAPI ? "充值总额（如 50）" : "套餐 token 总量（如 1000000）",
                        text: $manualTotalInput
                    )
                    .textFieldStyle(.plain)
                    .font(Notion.Font.caption)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Notion.Palette.ink.opacity(colorScheme == .dark ? 0.08 : 0.05))
                    )
                    .onSubmit { commitManualTotal(for: activeProvider) }

                    Button("确定") { commitManualTotal(for: activeProvider) }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.mini)

                    if balanceStore.manualTotalValue(for: activeProvider) != nil {
                        Button("重置") {
                            balanceStore.setManualTotal(nil, for: activeProvider)
                            editingManualTotal = false
                            manualTotalInput = ""
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }

                    Button("取消") {
                        editingManualTotal = false
                        manualTotalInput = ""
                    }
                    .buttonStyle(.plain)
                    .font(Notion.Font.caption)
                    .foregroundStyle(Notion.Palette.tertiary)
                }
            }
        }
    }

    private func balanceBar(fraction: Double, accent: Color) -> some View {
        let clamped = min(1, max(0, fraction))
        return GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Notion.Palette.ink.opacity(colorScheme == .dark ? 0.12 : 0.09))
                Capsule()
                    .fill(accent)
                    .frame(width: clamped > 0 ? max(6, geo.size.width * clamped) : 0)
            }
        }
        .frame(height: 6)
    }

    @ViewBuilder
    private func consoleBalanceLink(for provider: AIProvider, accent: Color) -> some View {
        if let url = provider.billingConsoleURL {
            Link(destination: url) {
                HStack(spacing: 2) {
                    Text("去官网查看")
                        .font(Notion.Font.caption)
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 9, weight: .semibold))
                }
                .foregroundStyle(accent)
            }
            .buttonStyle(.plain)
        } else {
            Text("去官网查看")
                .font(Notion.Font.caption)
                .foregroundStyle(Notion.Palette.tertiary)
        }
    }

    private func beginEditingManualTotal(for provider: AIProvider) {
        if let existing = balanceStore.manualTotalValue(for: provider) {
            manualTotalInput = provider.supportsLiveBalanceAPI ? formatAmount(existing) : "\(Int(existing.rounded()))"
        } else {
            manualTotalInput = ""
        }
        editingManualTotal = true
    }

    private func commitManualTotal(for provider: AIProvider) {
        let cleaned = manualTotalInput
            .replacingOccurrences(of: ",", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let value = Double(cleaned), value > 0, value.isFinite {
            balanceStore.setManualTotal(value, for: provider)
        } else if cleaned.isEmpty {
            balanceStore.setManualTotal(nil, for: provider)
        }
        editingManualTotal = false
        manualTotalInput = ""
    }

    private func triggerLiveBalanceRefreshIfEligible(for target: AIProvider) {
        guard target.supportsLiveBalanceAPI else { return }
        guard let key = try? KeychainHelper.read(provider: target.id), !key.isEmpty else { return }
        let currentBaseURL = baseURL
        Task { @MainActor in
            await balanceStore.refreshBalance(for: target, baseURL: currentBaseURL)
        }
    }

    private func formatAmount(_ value: Double) -> String {
        String(format: "%.2f", max(0, value))
    }

    private func formatTokenCount(_ count: Int) -> String {
        let clamped = max(0, count)
        if clamped >= 1_000_000 {
            return String(format: "%.2fM", Double(clamped) / 1_000_000.0)
        }
        if clamped >= 10_000 {
            return String(format: "%.1fK", Double(clamped) / 1_000.0)
        }
        return "\(clamped)"
    }

    private func usageTokenText(for record: APIUsageRecord) -> String {
        if let p = record.promptTokens, let c = record.completionTokens {
            return "in \(p) · out \(c)"
        }
        if let total = record.effectiveTotalTokens {
            return "\(total) tok"
        }
        return "未返回 token"
    }

    private func fieldRow<Content: View>(label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .v2MonospacedMeta()
                .foregroundStyle(Notion.Palette.tertiary)
                .frame(width: 62, alignment: .leading)
            content()
                .foregroundStyle(Notion.Palette.ink)
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Notion.Palette.ink.opacity(colorScheme == .dark ? 0.07 : 0.05))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Notion.Palette.hairline, lineWidth: 0.5)
                )
        }
    }

    private func refreshKeyStatus(for target: AIProvider? = nil) {
        let activeProvider = target ?? provider
        do { hasKey = !(try KeychainHelper.read(provider: activeProvider.id) ?? "").isEmpty }
        catch { hasKey = false; aiMessage = "无法读取钥匙串，请在 Mac 上检查签名和权限。" }
    }

    private func saveKey() {
        let key = keyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        do {
            try KeychainHelper.save(key, provider: provider.id)
            keyInput = ""
            lastTestResult = nil
            aiMessage = "API key 已保存到系统钥匙串。"
            refreshKeyStatus(for: provider)
            triggerLiveBalanceRefreshIfEligible(for: provider)
        } catch {
            aiMessage = "钥匙串保存失败，API key 未保存。"
        }
    }

    private func deleteKey() {
        do {
            try KeychainHelper.delete(provider: provider.id)
            keyInput = ""
            lastTestResult = nil
            editingManualTotal = false
            manualTotalInput = ""
            balanceStore.clearCache(for: provider)
            aiMessage = "API key 已从钥匙串清除，后续整理将自动回退本地规则（LOCAL）。"
            refreshKeyStatus(for: provider)
        } catch {
            aiMessage = "钥匙串清除失败。"
        }
    }

    private func testConnection() {
        guard let client = APIClient.configured else {
            lastTestResult = nil
            aiMessage = "请先保存 API key。"
            return
        }
        testing = true
        aiMessage = ""
        lastTestResult = nil
        Task { @MainActor in
            let result = await client.testConnection()
            lastTestResult = result
            testing = false
        }
    }
}

// MARK: - 免费额度可视化进度条（按真实本月条数计算，绝不写死）

private struct FreeQuotaCard: View {
    let monthlyUsed: Int
    let monthlyLimit: Int
    let totalActive: Int

    @Environment(\.colorScheme) private var colorScheme
    @Environment(ThemeStore.self) private var theme

    private var ratio: Double {
        guard monthlyLimit > 0 else { return 0 }
        return min(1.0, Double(monthlyUsed) / Double(monthlyLimit))
    }

    private var remaining: Int {
        max(0, monthlyLimit - monthlyUsed)
    }

    var body: some View {
        let accent = theme.accentColor(for: colorScheme)
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline) {
                Text("本月免费收录额度")
                    .font(Notion.Font.secondary.weight(.semibold))
                    .foregroundStyle(Notion.Palette.ink)
                Spacer()
                Text("\(monthlyUsed) / \(monthlyLimit)")
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(monthlyUsed >= monthlyLimit ? AppTheme.Semantic.partialAmber : accent)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Notion.Palette.ink.opacity(colorScheme == .dark ? 0.10 : 0.08))
                    Capsule()
                        .fill(
                            monthlyUsed >= monthlyLimit
                                ? LinearGradient(colors: [AppTheme.Semantic.partialAmber, Color.orange], startPoint: .leading, endPoint: .trailing)
                                : theme.neuralGradient(for: colorScheme)
                        )
                        .frame(width: max(ratio > 0 ? 8 : 0, geo.size.width * ratio))
                }
            }
            .frame(height: 7)

            HStack {
                Text(remaining > 0 ? "本月剩余 \(remaining) 条免费额度" : "本月已收录 \(monthlyUsed) 条（测试版暂不阻断）")
                    .font(Notion.Font.caption)
                    .foregroundStyle(Notion.Palette.secondary)
                Spacer()
                Text("当前库内 \(totalActive) 条")
                    .v2MonospacedMeta()
                    .foregroundStyle(Notion.Palette.tertiary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .v2GlassCard(cornerRadius: 16)
    }
}

// MARK: - 外观设置卡片（保留深色 / 浅色 / 跟随系统与双深色配色）

private struct SettingsAppearanceCard: View {
    @Environment(ThemeStore.self) private var theme

    var body: some View {
        @Bindable var theme = theme
        VStack(alignment: .leading, spacing: 10) {
            SettingsSectionHeader(title: "外观与配色", trailing: theme.appearanceMode.label)

            HStack {
                Text("外观模式")
                    .font(Notion.Font.secondary)
                    .foregroundStyle(Notion.Palette.ink)
                Spacer()
                Picker("外观模式", selection: $theme.appearanceMode) {
                    ForEach(AppearanceMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 204)
            }

            if theme.appearanceMode != .light {
                HStack {
                    Text("深色配色")
                        .font(Notion.Font.secondary)
                        .foregroundStyle(Notion.Palette.ink)
                    Spacer()
                    Picker("深色配色", selection: $theme.darkAccentStyle) {
                        ForEach(DarkAccentStyle.allCases) { style in
                            Text(style.label).tag(style)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 176)
                }
            }

            Text("默认深色星曜冷蓝；浅色保留纯净文档风；跟随系统自动匹配设备外观。")
                .font(Notion.Font.caption)
                .foregroundStyle(Notion.Palette.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .v2GlassCard(cornerRadius: 16)
    }
}

// MARK: - 任务 D：一键重新整理本地摘录（严格手动触发、不动正文/分类/标签/收藏/置顶/时间）

private struct LocalExcerptMaintenanceCard: View {
    let notes: [Note]
    let context: ModelContext

    @Environment(\.colorScheme) private var colorScheme
    @Environment(ThemeStore.self) private var theme
    @State private var isRunning = false
    @State private var reportText: String?

    var body: some View {
        let accent = theme.accentColor(for: colorScheme)
        VStack(alignment: .leading, spacing: 10) {
            SettingsSectionHeader(title: "本地摘录维护", trailing: "手动触发")

            Text("仅按现有本地规则重算已有笔记的摘要与要点，不重新抓取网页；绝不改动正文、分类、标签、创建时间、收藏与置顶状态。")
                .font(Notion.Font.caption)
                .foregroundStyle(Notion.Palette.secondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                Button {
                    runLocalExcerptRefresh()
                } label: {
                    HStack(spacing: 6) {
                        if isRunning {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "text.quote")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        Text(isRunning ? "正在整理本地摘录…" : "重新整理本地摘录")
                            .font(Notion.Font.secondary.weight(.semibold))
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .disabled(isRunning)

                Spacer()

                Text("共 \(notes.filter { !$0.isTrashed }.count) 条在库")
                    .v2MonospacedMeta()
                    .foregroundStyle(Notion.Palette.tertiary)
            }

            if let reportText {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(AppTheme.Semantic.localGreen)
                        .padding(.top, 1)
                    Text(reportText)
                        .font(Notion.Font.caption)
                        .foregroundStyle(accent)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(accent.opacity(colorScheme == .dark ? 0.10 : 0.07))
                )
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .v2GlassCard(cornerRadius: 16)
    }

    @MainActor
    private func runLocalExcerptRefresh() {
        guard !isRunning else { return }
        isRunning = true
        var processed = 0
        var skipped = 0

        for note in notes where !note.isTrashed {
            let trimmedBody = note.body.trimmingCharacters(in: .whitespacesAndNewlines)
            // 无正文或已有真 AI 提炼摘要的笔记跳过保护。
            if trimmedBody.isEmpty || NoteTextQuality.distillation(for: note).tier == .aiSynthesized {
                skipped += 1
                continue
            }
            let extracted = LocalOrganizer.extractLocalSummaryAndPoints(
                title: note.title,
                body: note.body,
                sourceURL: note.sourceURL
            )
            // 严守任务 D 红线：只更新 summary / keyPoints（与本地来源标记），绝不碰正文、分类、标签、创建时间、收藏与置顶。
            note.summary = extracted.summary
            note.keyPoints = extracted.keyPoints
            note.organizationSource = OrganizationProvenance.local.rawValue
            processed += 1
        }

        do {
            try context.save()
            reportText = "整理完成：处理了 \(processed) 条，跳过 \(skipped) 条（仅更新本地摘录，未重抓网页，未改动正文、分类、标签与收藏/置顶）。"
        } catch {
            reportText = "处理了 \(processed) 条、跳过 \(skipped) 条，但保存失败：\(error.localizedDescription)"
        }
        isRunning = false
    }
}

// MARK: - 分类与域名习惯记忆管理页

private struct CategoryHabitManagerSheet: View {
    let notes: [Note]
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(ThemeStore.self) private var theme

    private static let overrideKey = "local.categoryOverrides"
    @State private var overrides: [(host: String, category: String)] = []
    @State private var confirmResetAll = false

    private func count(for categoryName: String) -> Int {
        notes.filter { ($0.category?.name ?? "未分类") == categoryName }.count
    }

    var body: some View {
        let accent = theme.accentColor(for: colorScheme)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 10) {
                        SettingsSectionHeader(title: "11 个固定标准分类", trailing: "未分类已锁定")
                        VStack(spacing: 6) {
                            ForEach(Category.standardNames, id: \.self) { name in
                                HStack(spacing: 8) {
                                    Image(systemName: CategoryVisual.icon(for: name))
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(accent)
                                        .frame(width: 20)
                                    Text(name)
                                        .font(Notion.Font.secondary)
                                        .foregroundStyle(Notion.Palette.ink)
                                    if name == "未分类" {
                                        HStack(spacing: 3) {
                                            Image(systemName: "lock.fill")
                                                .font(.system(size: 9))
                                            Text("锁定保护")
                                                .font(.system(size: 10, weight: .medium))
                                        }
                                        .foregroundStyle(Notion.Palette.tertiary)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(Notion.Palette.ink.opacity(0.07)))
                                    }
                                    Spacer()
                                    Text("\(count(for: name))")
                                        .v2MonospacedMeta()
                                        .foregroundStyle(Notion.Palette.secondary)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .fill(Notion.Palette.ink.opacity(colorScheme == .dark ? 0.04 : 0.03))
                                )
                            }
                        }
                    }
                    .padding(14)
                    .v2GlassCard(cornerRadius: 16)

                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("域名分类习惯记忆")
                                .font(Notion.Font.sectionLabel)
                                .foregroundStyle(Notion.Palette.tertiary)
                            Spacer()
                            if !overrides.isEmpty {
                                Button("重置全部", role: .destructive) { confirmResetAll = true }
                                    .buttonStyle(.plain)
                                    .font(Notion.Font.caption.weight(.medium))
                                    .foregroundStyle(Color.red)
                            }
                        }
                        Text("新笔记默认进入「未分类」；仅当你曾把某网站笔记手动改过分类时，后续同域名才会沿用你的偏好。")
                            .font(Notion.Font.caption)
                            .foregroundStyle(Notion.Palette.secondary)

                        if overrides.isEmpty {
                            Text("暂无已记住的域名偏好规则。")
                                .font(Notion.Font.secondary)
                                .foregroundStyle(Notion.Palette.tertiary)
                                .padding(.vertical, 6)
                        } else {
                            VStack(spacing: 6) {
                                ForEach(overrides, id: \.host) { item in
                                    HStack(spacing: 8) {
                                        Text(item.host)
                                            .v2MonospacedMeta()
                                            .foregroundStyle(Notion.Palette.ink)
                                            .lineLimit(1)
                                        Image(systemName: "arrow.right")
                                            .font(.system(size: 10))
                                            .foregroundStyle(Notion.Palette.tertiary)
                                        Text(item.category)
                                            .font(Notion.Font.caption.weight(.medium))
                                            .foregroundStyle(accent)
                                        Spacer()
                                        Button {
                                            removeOverride(host: item.host)
                                        } label: {
                                            Image(systemName: "xmark.circle.fill")
                                                .font(.system(size: 13))
                                                .foregroundStyle(Notion.Palette.tertiary)
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel("删除 \(item.host) 规则")
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .background(
                                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                                            .fill(Notion.Palette.ink.opacity(colorScheme == .dark ? 0.05 : 0.03))
                                    )
                                }
                            }
                        }
                    }
                    .padding(14)
                    .v2GlassCard(cornerRadius: 16)
                }
                .padding(18)
            }
            .background { AmbientBackgroundView() }
            .navigationTitle("分类与习惯记忆")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .alert("重置全部域名分类习惯？", isPresented: $confirmResetAll) {
                Button("重置全部", role: .destructive) {
                    UserDefaults.standard.removeObject(forKey: Self.overrideKey)
                    loadOverrides()
                }
                Button("取消", role: .cancel) { }
            } message: {
                Text("不会修改已有笔记的分类；之后新收录的链接将一律先进入「未分类」。")
            }
        }
        .frame(minWidth: 420, minHeight: 500)
        .onAppear { loadOverrides() }
    }

    private func loadOverrides() {
        let dict = UserDefaults.standard.dictionary(forKey: Self.overrideKey) as? [String: String] ?? [:]
        overrides = dict.keys.sorted().compactMap { key in
            dict[key].map { (key, $0) }
        }
    }

    private func removeOverride(host: String) {
        var dict = UserDefaults.standard.dictionary(forKey: Self.overrideKey) as? [String: String] ?? [:]
        dict.removeValue(forKey: host)
        UserDefaults.standard.set(dict, forKey: Self.overrideKey)
        loadOverrides()
    }
}
