import SwiftUI
import SwiftData
import Observation
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

// MARK: - 端侧 4 步收录流水线真实状态模型

enum CapturePipelineStepStatus: Equatable {
    case idle
    case running
    case done
    case warning
    case blocked
}

struct CapturePipelineStep: Identifiable, Equatable {
    let id: Int
    let title: String
    var detail: String
    var meta: String
    var status: CapturePipelineStepStatus
}

struct CaptureQueueItem: Identifiable, Equatable {
    let id: UUID
    var title: String
    var domain: String
    var statusLabel: String
    var isInFlight: Bool
    var isDegraded: Bool
    var isFailed: Bool
    var remark: String
    var updatedAt: Date
}

@MainActor
@Observable
final class CapturePipelineState {
    var steps: [CapturePipelineStep] = CapturePipelineState.defaultSteps()
    var activeTargetLabel: String = ""
    var isRunning: Bool = false
    var isVisible: Bool = false
    var activeNoteID: UUID?
    var duplicateNoteID: UUID?
    var degradedNoteID: UUID?
    var degradedMessage: String?
    var recentQueue: [CaptureQueueItem] = []

    var inFlightCount: Int {
        recentQueue.filter(\.isInFlight).count
    }

    var failedCount: Int {
        recentQueue.filter { !$0.isInFlight && $0.isFailed }.count
    }

    var queueBadgeText: String {
        if inFlightCount > 0 { return "待抓取 \(inFlightCount) 条" }
        if failedCount > 0 { return "待补抓 \(failedCount) 条" }
        return "离线排队就绪"
    }

    var statusTagText: String {
        if isRunning { return "RUNNING" }
        if duplicateNoteID != nil { return "DUPLICATE" }
        if degradedNoteID != nil { return "PARTIAL" }
        if steps.allSatisfy({ $0.status == .done || $0.status == .warning }) { return "DONE" }
        return "READY"
    }

    static func defaultSteps() -> [CapturePipelineStep] {
        [
            CapturePipelineStep(id: 1, title: "端侧抓取与正文去噪清洗", detail: "等待粘贴链接或文字", meta: "READY", status: .idle),
            CapturePipelineStep(id: 2, title: "AI 提炼摘要与要点", detail: "视频走仅标题分支，不编造摘要", meta: "LOCAL", status: .idle),
            CapturePipelineStep(id: 3, title: "自动分类与 3–5 个标签", detail: "默认未分类 · 沿用域名习惯记忆", meta: "11 分类", status: .idle),
            CapturePipelineStep(id: 4, title: "写入本地库 · iCloud 静默同步", detail: "数据本地落盘优先", meta: "LOCAL", status: .idle)
        ]
    }

    func dismissInlineCard() {
        if !isRunning {
            isVisible = false
        }
    }

    func apply(_ event: CaptureService.PipelineEvent) {
        switch event {
        case .started(let label, let isLink, let isDocument):
            isVisible = true
            isRunning = true
            activeTargetLabel = label
            duplicateNoteID = nil
            degradedNoteID = nil
            degradedMessage = nil
            let step1Detail: String
            let step1Meta: String
            let step1Status: CapturePipelineStepStatus
            if isDocument {
                step1Detail = "正在逐页提取 PDF《\(label)》…"
                step1Meta = "PDF"
                step1Status = .running
            } else if isLink {
                step1Detail = "正在端侧抓取 \(label)…"
                step1Meta = "FETCHING"
                step1Status = .running
            } else {
                step1Detail = "纯文本笔记，无需抓取网页"
                step1Meta = "MANUAL"
                step1Status = .done
            }
            steps = [
                CapturePipelineStep(
                    id: 1,
                    title: "端侧抓取与正文去噪清洗",
                    detail: step1Detail,
                    meta: step1Meta,
                    status: step1Status
                ),
                CapturePipelineStep(
                    id: 2,
                    title: "AI 提炼摘要与要点",
                    detail: "等待正文进入提炼阶段",
                    meta: "WAITING",
                    status: .idle
                ),
                CapturePipelineStep(
                    id: 3,
                    title: "自动分类与 3–5 个标签",
                    detail: "结合用户历史域名习惯",
                    meta: "WAITING",
                    status: .idle
                ),
                CapturePipelineStep(
                    id: 4,
                    title: "写入本地库 · iCloud 静默同步",
                    detail: "准备写入本地 SwiftData",
                    meta: "WAITING",
                    status: .idle
                )
            ]

        case .duplicateBlocked(let noteID, let label):
            isVisible = true
            isRunning = false
            duplicateNoteID = noteID
            activeNoteID = noteID
            steps[0] = CapturePipelineStep(
                id: 1,
                title: "端侧抓取与正文去噪清洗",
                detail: "已存在「\(label)」，已阻断重复入库",
                meta: "已存在",
                status: .blocked
            )
            steps[1].meta = "SKIPPED"
            steps[2].meta = "SKIPPED"
            steps[3].meta = "已去重"

        case .queued(let noteID, let title, let domain, let isLink):
            activeNoteID = noteID
            upsertQueue(CaptureQueueItem(
                id: noteID,
                title: title,
                domain: domain,
                statusLabel: isLink ? "抓取中" : "整理中",
                isInFlight: true,
                isDegraded: false,
                isFailed: false,
                remark: "",
                updatedAt: Date()
            ))

        case .fetchFinished(let noteID, let title, let domain, let status, let sourceKind, let bodyCount, let elapsedSeconds, let remark):
            let elapsedText = String(format: "%.2fs", elapsedSeconds)
            if sourceKind == .document {
                if status != .fullText || bodyCount == 0 {
                    let detail = remark.isEmpty ? PDFDocumentImporter.unextractableRemark : remark
                    steps[0] = CapturePipelineStep(
                        id: 1,
                        title: "端侧抓取与正文去噪清洗",
                        detail: detail,
                        meta: "文档 · 仅原文",
                        status: .warning
                    )
                    steps[1] = CapturePipelineStep(
                        id: 2,
                        title: "AI 提炼摘要与要点",
                        detail: "未提取到文字，已跳过摘要提炼，绝不编造",
                        meta: "SKIPPED",
                        status: .warning
                    )
                    degradedNoteID = noteID
                    degradedMessage = detail
                } else {
                    let detail = remark.isEmpty
                        ? "已提取 PDF 正文 \(bodyCount) 字（将按目录/章节分段提炼）"
                        : "已提取 PDF 正文 \(bodyCount) 字（\(remark)）"
                    steps[0] = CapturePipelineStep(
                        id: 1,
                        title: "端侧抓取与正文去噪清洗",
                        detail: detail,
                        meta: elapsedText,
                        status: .done
                    )
                }
            } else if sourceKind == .video {
                steps[0] = CapturePipelineStep(
                    id: 1,
                    title: "端侧抓取与正文去噪清洗",
                    detail: "已识别视频来源，保留标题、简介与封面",
                    meta: elapsedText,
                    status: .done
                )
                steps[1] = CapturePipelineStep(
                    id: 2,
                    title: "AI 提炼摘要与要点",
                    detail: "视频链接走「仅标题与简介」分支，不做转录",
                    meta: "VIDEO",
                    status: .warning
                )
            } else if sourceKind == .loginWall || status == .titleOnly || status == .failed {
                let reason = remark.isEmpty ? "未抓到全文，仅存链接与标题，绝不编造" : "未抓到全文（\(remark)），仅存链接与标题，绝不编造"
                steps[0] = CapturePipelineStep(
                    id: 1,
                    title: "端侧抓取与正文去噪清洗",
                    detail: reason,
                    meta: sourceKind == .loginWall ? "登录墙" : status.rawValue,
                    status: .warning
                )
                steps[1] = CapturePipelineStep(
                    id: 2,
                    title: "AI 提炼摘要与要点",
                    detail: "无正文可提炼，已跳过，绝不编造摘要",
                    meta: "SKIPPED",
                    status: .warning
                )
                degradedNoteID = noteID
                degradedMessage = "未抓到全文，仅存链接与标题，绝不编造"
            } else {
                steps[0] = CapturePipelineStep(
                    id: 1,
                    title: "端侧抓取与正文去噪清洗",
                    detail: "已提取正文 \(bodyCount) 字（已去噪分段）",
                    meta: elapsedText,
                    status: .done
                )
            }

            upsertQueue(CaptureQueueItem(
                id: noteID,
                title: title,
                domain: domain,
                statusLabel: sourceKind == .video
                    ? "视频 · 仅标题"
                    : (sourceKind == .document && status != .fullText ? "文档 · 仅原文" : status.rawValue),
                isInFlight: true,
                isDegraded: status != .fullText || sourceKind == .loginWall,
                isFailed: status == .failed,
                remark: remark,
                updatedAt: Date()
            ))

        case .organizingStarted:
            if steps[1].status == .idle {
                let runningDetail: String
                let runningMeta: String
                if OrganizationService.onDeviceAvailable {
                    runningDetail = "正在调用 Apple 本机模型提炼…"
                    runningMeta = "ON-DEVICE"
                } else if let api = APIClient.configured {
                    let m = api.model.trimmingCharacters(in: .whitespacesAndNewlines)
                    runningDetail = m.isEmpty ? "正在调用自带 API 提炼…" : "正在通过 API·\(m) 提炼…"
                    runningMeta = m.isEmpty ? "API" : "API·\(m)"
                } else {
                    runningDetail = "正在使用本地规则提炼…"
                    runningMeta = "LOCAL"
                }
                steps[1] = CapturePipelineStep(
                    id: 2,
                    title: "AI 提炼摘要与要点",
                    detail: runningDetail,
                    meta: runningMeta,
                    status: .running
                )
            }
            steps[2] = CapturePipelineStep(
                id: 3,
                title: "自动分类与 3–5 个标签",
                detail: "正在抽取关键词标签并核对域名习惯…",
                meta: "RUNNING",
                status: .running
            )

        case .organized(_, _, let categoryName, let usedDomainHabit, let tagCount, let summaryCount, let keyPointCount, _, let provenance, let fallbackNotice, let status, let sourceKind):
            if sourceKind == .video {
                steps[1] = CapturePipelineStep(
                    id: 2,
                    title: "AI 提炼摘要与要点",
                    detail: "视频链接走「仅标题与简介」分支，不做转录",
                    meta: "VIDEO",
                    status: .warning
                )
            } else if status != .fullText && summaryCount == 0 {
                steps[1] = CapturePipelineStep(
                    id: 2,
                    title: "AI 提炼摘要与要点",
                    detail: fallbackNotice ?? "未抓到全文，已诚实跳过摘要提炼",
                    meta: fallbackNotice != nil ? "LOCAL" : "SKIPPED",
                    status: .warning
                )
            } else {
                let engineMeta: String
                switch provenance {
                case .onDevice:
                    engineMeta = "本机模型"
                case .api(let model):
                    engineMeta = model.isEmpty ? "API" : "API·\(model)"
                case .local, .unknown:
                    engineMeta = "LOCAL"
                }
                let baseDetail = summaryCount > 0
                    ? "已提炼摘要与 \(keyPointCount) 条要点"
                    : "已保留干净原文"
                let detail = fallbackNotice ?? baseDetail
                steps[1] = CapturePipelineStep(
                    id: 2,
                    title: "AI 提炼摘要与要点",
                    detail: detail,
                    meta: engineMeta,
                    status: fallbackNotice != nil ? .warning : .done
                )
            }

            let tagDesc = tagCount > 0 ? "\(tagCount) 个标签" : "暂未生成标签"
            steps[2] = CapturePipelineStep(
                id: 3,
                title: "自动分类与 3–5 个标签",
                detail: "\(categoryName) · \(tagDesc)",
                meta: usedDomainHabit ? "已沿用域名习惯" : "默认未分类",
                status: .done
            )
            steps[3] = CapturePipelineStep(
                id: 4,
                title: "写入本地库 · iCloud 静默同步",
                detail: "正在落盘本地 SwiftData…",
                meta: "SAVING",
                status: .running
            )

        case .savedLocally(let noteID, let title, let domain, let status, let sourceKind):
            isRunning = false
            activeNoteID = noteID
            let syncMeta: String
            #if CLOUDKIT_SYNC
            syncMeta = UserDefaults.standard.object(forKey: "sync.icloudPreferred") as? Bool == false
                ? "仅本地落盘"
                : "iCloud 同步"
            #else
            syncMeta = "已本地落盘"
            #endif
            steps[3] = CapturePipelineStep(
                id: 4,
                title: "写入本地库 · iCloud 静默同步",
                detail: "已写入本地知识库",
                meta: syncMeta,
                status: .done
            )
            upsertQueue(CaptureQueueItem(
                id: noteID,
                title: title,
                domain: domain,
                statusLabel: sourceKind == .video
                    ? "视频 · 仅标题"
                    : (sourceKind == .document ? (status == .fullText ? "文档" : "文档 · 仅原文") : status.rawValue),
                isInFlight: false,
                isDegraded: status != .fullText || sourceKind == .loginWall,
                isFailed: status == .failed,
                remark: "",
                updatedAt: Date()
            ))

        case .failed(let message):
            isRunning = false
            isVisible = true
            steps[0] = CapturePipelineStep(
                id: 1,
                title: "端侧抓取与正文去噪清洗",
                detail: message,
                meta: "ERROR",
                status: .warning
            )
        }
    }

    private func upsertQueue(_ item: CaptureQueueItem) {
        if let index = recentQueue.firstIndex(where: { $0.id == item.id }) {
            let previousRemark = recentQueue[index].remark
            var updated = item
            if updated.remark.isEmpty { updated.remark = previousRemark }
            recentQueue[index] = updated
        } else {
            recentQueue.insert(item, at: 0)
            if recentQueue.count > 12 {
                recentQueue = Array(recentQueue.prefix(12))
            }
        }
    }
}

// MARK: - 屏 3：极速收录工作台（CaptureView / ImportView）

enum CaptureInputMode: String, CaseIterable, Identifiable {
    case link
    case manual

    var id: String { rawValue }
    var label: String {
        switch self {
        case .link: return "粘贴链接"
        case .manual: return "新建纯笔记"
        }
    }
}

struct ImportView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(CaptureController.self) private var capture
    @Environment(ThemeStore.self) private var theme
    @AppStorage(CaptureSettings.autoSaveKey, store: CaptureSettings.store) private var autoSaveOnPaste = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Query(sort: \Note.createdAt, order: .reverse) private var recentNotes: [Note]

    @State private var mode: CaptureInputMode = .link
    @State private var input = ""
    @State private var manualTitle = ""
    @State private var manualBody = ""
    @State private var busy = false
    @State private var notice: String?
    @State private var undoNoteID: UUID?
    @State private var ignoringChange = false
    @State private var successTick = 0
    @State private var showingStudioSheet = false
    @State private var showingPDFImporter = false
    @FocusState private var linkInputFocused: Bool
    @FocusState private var manualBodyFocused: Bool

    private var isProMember: Bool { ProEntitlementStore.shared.isPro }

    // 重复链接：提示卡里那条已有的笔记 + 当时粘的那段原文。
    @State private var duplicateNoteID: UUID?
    @State private var duplicateText: String?
    @State private var isRefetchingDuplicate = false

    private var trimmedInput: String {
        input.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasManualDraft: Bool {
        !manualTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !manualBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 开关打开且输入为空时不出现工具栏「导入」；有内容或开关关闭时才出现。
    private var showsImportButton: Bool {
        if mode == .manual { return hasManualDraft }
        return !autoSaveOnPaste || !trimmedInput.isEmpty
    }

    private var importButton: some View {
        Button(mode == .manual ? "保存" : "导入") {
            Task { await submitCurrentMode() }
        }
        .appGlassProminentButtonStyle()
        .keyboardShortcut(.defaultAction)
        .disabled(busy || (mode == .manual ? !hasManualDraft : trimmedInput.isEmpty))
    }

    var body: some View {
        #if os(macOS)
        macInlineBody
        #else
        iosFullBody
        #endif
    }

    // MARK: - Mac 列表栏顶部紧凑收录区 + 可一键展开完整极速收录工作台

    #if os(macOS)
    private var macInlineBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            // 模式切换 + 离线队列状态 + Pro PDF 导入入口 + 展开极速收录面板入口
            HStack(spacing: 6) {
                modeSegmentedSwitch(compact: true)
                Spacer(minLength: 4)
                if isProMember {
                    Button {
                        pickPDFDocument()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "doc.badge.plus")
                                .font(.system(size: 10, weight: .semibold))
                            Text("PDF")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .foregroundStyle(theme.accentColor(for: colorScheme))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(
                            Capsule().fill(theme.accentColor(for: colorScheme).opacity(colorScheme == .dark ? 0.16 : 0.11))
                        )
                        .overlay(
                            Capsule().strokeBorder(theme.accentColor(for: colorScheme).opacity(0.32), lineWidth: 0.6)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(busy)
                    .help("导入 PDF 文档（Pro 会员，也可直接拖入窗口）")
                    .accessibilityLabel("导入 PDF 文档")
                }
                queueStatusPill
                Button {
                    showingStudioSheet = true
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Notion.Palette.secondary)
                        .frame(width: 24, height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Notion.Palette.ink.opacity(colorScheme == .dark ? 0.08 : 0.05))
                        )
                }
                .buttonStyle(.plain)
                .help("打开极速收录工作台（查看 4 步流水线与最近收录队列）")
                .accessibilityLabel("打开极速收录工作台")
            }

            if mode == .link {
                macLinkInputArea
            } else {
                manualNoteInputArea(minHeight: 74)
            }

            if let duplicateNoteID, let duplicateText {
                DuplicateLinkPrompt(
                    isRefetching: isRefetchingDuplicate,
                    onRefetch: { Task { await refetchDuplicate(id: duplicateNoteID) } },
                    onSaveNew: { Task { await saveDuplicateAsNew(text: duplicateText) } },
                    onView: {
                        capture.selectedNoteID = duplicateNoteID
                        clearDuplicate()
                    },
                    onDismiss: { clearDuplicate() }
                )
            }

            if capture.pipeline.isVisible {
                CapturePipelineCard(
                    pipeline: capture.pipeline,
                    compact: true,
                    onOpenNote: { id in
                        capture.selectedNoteID = id
                    },
                    onDismiss: {
                        capture.pipeline.dismissInlineCard()
                    }
                )
                .transition(reduceMotion ? .identity : .opacity.combined(with: .move(edge: .top)))
            }

            if let notice {
                SavedFootnote(
                    text: notice,
                    showUndo: undoNoteID != nil,
                    onUndo: { undoLast() }
                )
                .transition(reduceMotion ? .identity : .opacity)
                .task(id: notice) {
                    try? await Task.sleep(for: .seconds(3.5))
                    dismissImportNotice()
                }
            }

            if notice == nil && duplicateNoteID == nil && !capture.pipeline.isVisible && mode == .link {
                Text(autoSaveOnPaste ? "粘贴后自动保存并实时显示 4 步端侧整理流水线" : "粘贴后点「开始本机智能整理」保存")
                    .font(Notion.Font.caption)
                    .foregroundStyle(Notion.Palette.tertiary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: mode)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: capture.pipeline.isVisible)
        .animation(reduceMotion ? nil : .default, value: notice)
        .toolbar {
            if showsImportButton {
                ToolbarItem(placement: .confirmationAction) { importButton }
            }
        }
        .sheet(isPresented: $showingStudioSheet) {
            NavigationStack {
                fullCaptureStudioContent(onCloseSheet: { showingStudioSheet = false })
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { showingStudioSheet = false }
                        }
                    }
            }
            .frame(minWidth: 540, minHeight: 600)
        }
        .onAppear(perform: takePendingInput)
        .onChange(of: capture.pendingInput) { _, _ in takePendingInput() }
    }
    #endif

    // MARK: - iOS 完整屏 3 极速收录视图

    #if !os(macOS)
    private var iosFullBody: some View {
        NavigationStack {
            fullCaptureStudioContent(onCloseSheet: { dismiss() })
                .navigationTitle("极速收录")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("完成") { dismiss() }.disabled(busy)
                    }
                    if showsImportButton {
                        ToolbarItem(placement: .confirmationAction) { importButton }
                    }
                }
        }
        .presentationDetents([.large])
        .interactiveDismissDisabled(busy)
        .sensoryFeedback(.success, trigger: successTick)
        .fileImporter(isPresented: $showingPDFImporter, allowedContentTypes: [.pdf]) { result in
            if case .success(let url) = result {
                Task { await capture.requestPDFImport(url: url) }
            }
        }
        .onAppear(perform: takePendingInput)
    }
    #endif

    @MainActor
    private func pickPDFDocument() {
        guard isProMember else { return }
        #if os(macOS)
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.pdf]
        panel.prompt = "导入"
        panel.message = "选择要导入的 PDF 文档"
        if panel.runModal() == .OK, let url = panel.url {
            if showingStudioSheet { showingStudioSheet = false }
            Task { await capture.requestPDFImport(url: url) }
        }
        #else
        showingPDFImporter = true
        #endif
    }

    // MARK: - 完整屏 3 极速收录工作台（Mac 弹窗 + iOS 通用）

    private func fullCaptureStudioContent(onCloseSheet: @escaping () -> Void) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    modeSegmentedSwitch(compact: false)
                    Spacer(minLength: 8)
                    queueStatusPill
                }

                if mode == .link {
                    studioLinkInputArea
                } else {
                    manualNoteInputArea(minHeight: 130)
                }

                if let duplicateNoteID, let duplicateText {
                    DuplicateLinkPrompt(
                        isRefetching: isRefetchingDuplicate,
                        onRefetch: { Task { await refetchDuplicate(id: duplicateNoteID) } },
                        onSaveNew: { Task { await saveDuplicateAsNew(text: duplicateText) } },
                        onView: {
                            capture.selectedNoteID = duplicateNoteID
                            clearDuplicate()
                            onCloseSheet()
                        },
                        onDismiss: { clearDuplicate() }
                    )
                }

                if let notice {
                    SavedFootnote(
                        text: notice,
                        showUndo: undoNoteID != nil,
                        onUndo: { undoLast() }
                    )
                }

                CapturePipelineCard(
                    pipeline: capture.pipeline,
                    compact: false,
                    onOpenNote: { id in
                        capture.selectedNoteID = id
                        onCloseSheet()
                    },
                    onDismiss: nil
                )

                RecentCaptureQueueSection(
                    queueItems: capture.pipeline.recentQueue,
                    recentNotes: Array(recentNotes.filter { !$0.isTrashed }.prefix(5)),
                    onOpenNote: { id in
                        capture.selectedNoteID = id
                        onCloseSheet()
                    }
                )
            }
            .padding(18)
        }
        .background { AmbientBackgroundView() }
        .navigationTitle("极速收录")
    }

    // MARK: - 录入区子组件

    private func modeSegmentedSwitch(compact: Bool) -> some View {
        let accent = theme.accentColor(for: colorScheme)
        return HStack(spacing: 3) {
            ForEach(CaptureInputMode.allCases) { item in
                let selected = mode == item
                Button {
                    mode = item
                } label: {
                    Text(item.label)
                        .font(.system(size: compact ? 11 : 12, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? (colorScheme == .dark ? Color.white : accent) : Notion.Palette.secondary)
                        .padding(.horizontal, compact ? 9 : 12)
                        .padding(.vertical, compact ? 4 : 6)
                        .background {
                            if selected {
                                Capsule().fill(accent.opacity(colorScheme == .dark ? 0.24 : 0.14))
                            }
                        }
                        .overlay {
                            if selected {
                                Capsule().strokeBorder(accent.opacity(0.42), lineWidth: 0.75)
                            }
                        }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(
            Capsule().fill(Notion.Palette.ink.opacity(colorScheme == .dark ? 0.07 : 0.05))
        )
    }

    private var queueStatusPill: some View {
        let inFlight = capture.pipeline.inFlightCount > 0
        let hasFailed = capture.pipeline.failedCount > 0
        let tone: Color = inFlight
            ? theme.accentColor(for: colorScheme)
            : (hasFailed ? AppTheme.Semantic.partialAmber : AppTheme.Semantic.localGreen)

        return HStack(spacing: 5) {
            if inFlight {
                ProgressView()
                    .controlSize(.mini)
            } else {
                PulseDotView(color: tone, size: 5)
            }
            Text(capture.pipeline.queueBadgeText)
                .v2MonospacedMeta()
                .lineLimit(1)
        }
        .foregroundStyle(colorScheme == .dark ? tone : (inFlight || hasFailed ? tone : Color(hex: 0x15803D)))
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(Capsule().fill(tone.opacity(colorScheme == .dark ? 0.14 : 0.10)))
        .overlay(Capsule().strokeBorder(tone.opacity(0.30), lineWidth: 0.6))
    }

    private var macLinkInputArea: some View {
        let accent = theme.accentColor(for: colorScheme)
        let solidAccent = theme.accentSolidColor(for: colorScheme)
        return VStack(alignment: .leading, spacing: 8) {
            // 粘贴栏与加号按钮：按规范为三处强调色/玻璃高亮之一。
            HStack(alignment: .center, spacing: 8) {
                TextField("粘贴", text: $input, prompt: Text("粘贴链接或文字…"), axis: .vertical)
                    .labelsHidden()
                    .font(.body)
                    .lineLimit(1...4)
                    .textFieldStyle(.plain)
                    .foregroundStyle(Notion.Palette.ink)
                    .autocorrectionDisabled()
                    .focused($linkInputFocused)
                    .disabled(busy)
                    .onSubmit { Task { await saveCurrentInput() } }
                    .onChange(of: input) { old, new in
                        handleInputChange(from: old, to: new)
                    }
                Button { Task { await pasteFromClipboard() } } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(width: 34, height: 34)
                        .foregroundStyle(Color.white)
                        .appGlassCircle(tint: solidAccent.opacity(colorScheme == .dark ? 0.78 : 0.88))
                }
                .buttonStyle(.plain)
                .disabled(busy)
                .accessibilityLabel("从剪贴板粘贴")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .appGlassRoundedRect(cornerRadius: 14, tint: colorScheme == .dark ? accent.opacity(0.08) : nil)
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        linkInputFocused ? theme.neuralGradient(for: colorScheme) : LinearGradient(colors: [accent.opacity(colorScheme == .dark ? 0.36 : 0.28)], startPoint: .leading, endPoint: .trailing),
                        lineWidth: linkInputFocused ? 1.4 : 0.9
                    )
            )
            .shadow(color: linkInputFocused ? accent.opacity(colorScheme == .dark ? 0.25 : 0.14) : .clear, radius: 10, y: 2)

            if !trimmedInput.isEmpty || !autoSaveOnPaste {
                primaryGradientButton(
                    title: busy ? "正在端侧整理…" : "开始本机智能整理",
                    disabled: busy || trimmedInput.isEmpty
                ) {
                    Task { await saveCurrentInput() }
                }
            }
        }
    }

    private var studioLinkInputArea: some View {
        let accent = theme.accentColor(for: colorScheme)
        let solidAccent = theme.accentSolidColor(for: colorScheme)
        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 8) {
                ZStack(alignment: .topLeading) {
                    if input.isEmpty {
                        Text("粘贴任意 http/https 链接或一段文字，自动清洗正文并在本机整理摘要、要点与标签…")
                            .font(Notion.Font.body)
                            .foregroundStyle(Notion.Palette.tertiary)
                            .padding(.top, 6)
                            .padding(.leading, 4)
                            .allowsHitTesting(false)
                    }
                    TextEditor(text: $input)
                        .font(Notion.Font.body)
                        .foregroundStyle(Notion.Palette.ink)
                        .scrollContentBackground(.hidden)
                        .focused($linkInputFocused)
                        .frame(minHeight: 88, maxHeight: 140)
                        .disabled(busy)
                        .onChange(of: input) { old, new in
                            handleInputChange(from: old, to: new)
                        }
                }

                HStack(spacing: 8) {
                    Button {
                        Task { await pasteFromClipboard() }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "doc.on.clipboard")
                                .font(.system(size: 11, weight: .semibold))
                            Text("快捷粘贴")
                                .font(Notion.Font.caption.weight(.medium))
                        }
                        .foregroundStyle(accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(accent.opacity(colorScheme == .dark ? 0.14 : 0.10)))
                    }
                    .buttonStyle(.plain)
                    .disabled(busy)

                    if isProMember {
                        Button {
                            pickPDFDocument()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "doc.badge.plus")
                                    .font(.system(size: 11, weight: .semibold))
                                Text("导入 PDF")
                                    .font(Notion.Font.caption.weight(.medium))
                            }
                            .foregroundStyle(accent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(accent.opacity(colorScheme == .dark ? 0.14 : 0.10)))
                        }
                        .buttonStyle(.plain)
                        .disabled(busy)
                        .accessibilityLabel("导入 PDF 文档")
                    }

                    if !input.isEmpty {
                        Button("清空") {
                            ignoringChange = true
                            input = ""
                            ignoringChange = false
                        }
                        .buttonStyle(.plain)
                        .font(Notion.Font.caption)
                        .foregroundStyle(Notion.Palette.tertiary)
                    }

                    Spacer()

                    Text(autoSaveOnPaste ? "粘贴即自动收录" : "手动点击整理")
                        .v2MonospacedMeta()
                        .foregroundStyle(Notion.Palette.tertiary)
                }
            }
            .padding(12)
            .v2GlassCard(cornerRadius: 16, highlighted: linkInputFocused)
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(
                        linkInputFocused
                            ? theme.neuralGradient(for: colorScheme)
                            : LinearGradient(colors: [Notion.Palette.hairline], startPoint: .leading, endPoint: .trailing),
                        lineWidth: linkInputFocused ? 1.5 : 0.6
                    )
                    .allowsHitTesting(false)
            )
            .shadow(color: linkInputFocused ? solidAccent.opacity(colorScheme == .dark ? 0.24 : 0.12) : .clear, radius: 12, y: 3)

            primaryGradientButton(
                title: busy ? "正在端侧整理…" : "开始本机智能整理",
                disabled: busy || trimmedInput.isEmpty
            ) {
                Task { await saveCurrentInput() }
            }
        }
    }

    private func manualNoteInputArea(minHeight: CGFloat) -> some View {
        let accent = theme.accentColor(for: colorScheme)
        return VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 8) {
                TextField("标题（可选，留空自动取正文首行）", text: $manualTitle)
                    .font(Notion.Font.listTitle)
                    .textFieldStyle(.plain)
                    .foregroundStyle(Notion.Palette.ink)
                    .disabled(busy)

                Divider().overlay(Notion.Palette.hairline)

                ZStack(alignment: .topLeading) {
                    if manualBody.isEmpty {
                        Text("写下你的灵感、摘录或纯笔记内容，无需链接，直接保存到本地知识库…")
                            .font(Notion.Font.body)
                            .foregroundStyle(Notion.Palette.tertiary)
                            .padding(.top, 6)
                            .padding(.leading, 4)
                            .allowsHitTesting(false)
                    }
                    TextEditor(text: $manualBody)
                        .font(Notion.Font.body)
                        .foregroundStyle(Notion.Palette.ink)
                        .scrollContentBackground(.hidden)
                        .focused($manualBodyFocused)
                        .frame(minHeight: minHeight, maxHeight: 200)
                        .disabled(busy)
                }
            }
            .padding(12)
            .v2GlassCard(cornerRadius: 14, highlighted: manualBodyFocused)
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        manualBodyFocused
                            ? theme.neuralGradient(for: colorScheme)
                            : LinearGradient(colors: [Notion.Palette.hairline], startPoint: .leading, endPoint: .trailing),
                        lineWidth: manualBodyFocused ? 1.4 : 0.6
                    )
                    .allowsHitTesting(false)
            )
            .shadow(color: manualBodyFocused ? accent.opacity(colorScheme == .dark ? 0.22 : 0.12) : .clear, radius: 10, y: 2)

            primaryGradientButton(
                title: busy ? "正在保存…" : "开始本机智能整理",
                disabled: busy || !hasManualDraft
            ) {
                Task { await saveManualNote() }
            }
        }
    }

    private func primaryGradientButton(title: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        let solidAccent = theme.accentSolidColor(for: colorScheme)
        let accent = theme.accentColor(for: colorScheme)
        return Button(action: action) {
            HStack(spacing: 7) {
                if busy {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                } else {
                    Image(systemName: "sparkles")
                        .font(.system(size: 13, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
            }
            .foregroundStyle(Color.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(
                        disabled
                            ? LinearGradient(colors: [Notion.Palette.tertiary.opacity(0.45)], startPoint: .leading, endPoint: .trailing)
                            : LinearGradient(colors: [accent, solidAccent], startPoint: .topLeading, endPoint: .bottomTrailing)
                    )
            )
            .shadow(color: disabled ? .clear : solidAccent.opacity(colorScheme == .dark ? 0.30 : 0.18), radius: 8, y: 3)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    // MARK: - 收录动作（100% 复用 CaptureService + ImportService）

    private func takePendingInput() {
        if let pending = capture.pendingInput, !pending.isEmpty {
            capture.pendingInput = nil
            mode = .link
            ignoringChange = true
            input = pending
            ignoringChange = false
        }
    }

    private func handleInputChange(from old: String, to new: String) {
        guard mode == .link, autoSaveOnPaste, !busy, !ignoringChange else { return }
        guard CaptureService.isPaste(from: old, to: new) else { return }
        Task { await save(new) }
    }

    @MainActor
    private func submitCurrentMode() async {
        if mode == .manual {
            await saveManualNote()
        } else {
            await saveCurrentInput()
        }
    }

    @MainActor
    private func saveCurrentInput() async {
        await save(input)
    }

    @MainActor
    private func saveManualNote() async {
        guard hasManualDraft, !busy else { return }
        busy = true
        let result = CaptureService.captureManualNote(
            title: manualTitle,
            body: manualBody,
            context: context,
            onEvent: { event in capture.handlePipelineEvent(event) }
        )
        busy = false
        switch result {
        case .saved(let id, _):
            manualTitle = ""
            manualBody = ""
            clearDuplicate()
            capture.selectedNoteID = id
            showSaved("纯笔记已保存并整理", undo: id)
            announceSaved()
        case .failed(let message):
            notice = message
            undoNoteID = nil
        default:
            break
        }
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
            // 提示留着，但不堵路：输入已清掉，原文留给提示卡里的三个选择。
            ignoringChange = true
            input = ""
            ignoringChange = false
            notice = nil
            undoNoteID = nil
            duplicateNoteID = id
            duplicateText = value
        case .empty:
            break
        case .failed(let message):
            notice = message
            undoNoteID = nil
        }
    }

    /// ＋ / 快捷粘贴按钮：从剪贴板取内容。自动保存开着直接存，关着放进框里等确认。
    @MainActor
    private func pasteFromClipboard() async {
        guard let pasted = CaptureService.clipboardText()?
            .trimmingCharacters(in: .whitespacesAndNewlines), !pasted.isEmpty else {
            notice = "剪贴板里没有可收录的链接或文本。"
            undoNoteID = nil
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

    /// 重复链接 → 重新抓取更新：同一条笔记换新正文，分类、用户标签、创建时间不动。
    @MainActor
    private func refetchDuplicate(id: UUID) async {
        guard !isRefetchingDuplicate else { return }
        isRefetchingDuplicate = true
        let ok = await CaptureService.refetchNote(id: id, context: context)
        isRefetchingDuplicate = false
        clearDuplicate()
        notice = ok ? "已重新抓取，内容已更新。" : "重新抓取失败，请稍后再试。"
        undoNoteID = nil
    }

    /// 重复链接 → 再存一条：跳过查重，把同一条链接存成新笔记。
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
            notice = "还是重复了，请换一条链接再试。"
            undoNoteID = nil
        case .empty:
            break
        case .failed(let message):
            notice = message
            undoNoteID = nil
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
        notice = text
    }

    private func announceSaved() {
        successTick += 1
        #if os(iOS)
        AccessibilityNotification.Announcement("已保存").post()
        #endif
    }

    private func dismissImportNotice() {
        if reduceMotion {
            notice = nil
            undoNoteID = nil
        } else {
            withAnimation(.easeOut) {
                notice = nil
                undoNoteID = nil
            }
        }
    }

    private func undoLast() {
        guard let id = undoNoteID else { return }
        if CaptureService.undo(noteID: id, context: context) {
            undoNoteID = nil
            notice = "已撤销"
            capture.pipeline.recentQueue.removeAll { $0.id == id }
        } else {
            notice = "撤销失败，这条笔记可能已被修改或删除。"
            undoNoteID = nil
        }
    }
}

// MARK: - 端侧 4 步整理流水线可视化卡片

struct CapturePipelineCard: View {
    let pipeline: CapturePipelineState
    let compact: Bool
    let onOpenNote: (UUID) -> Void
    let onDismiss: (() -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(ThemeStore.self) private var theme
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    /// 宽屏（horizontalSizeClass == .regular 且非紧凑模式）下 4 步流水线横排展示。
    private var usesHorizontalSteps: Bool {
        #if os(iOS)
        return !compact && horizontalSizeClass == .regular
        #else
        return false
        #endif
    }

    var body: some View {
        let accent = theme.accentColor(for: colorScheme)
        VStack(alignment: .leading, spacing: compact ? 8 : 10) {
            HStack(spacing: 6) {
                Image(systemName: "cpu")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(accent)
                Text("端侧整理流水线")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Notion.Palette.ink)
                if !pipeline.activeTargetLabel.isEmpty {
                    Text("· \(pipeline.activeTargetLabel)")
                        .font(Notion.Font.caption)
                        .foregroundStyle(Notion.Palette.tertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Text(pipeline.statusTagText)
                    .v2MonospacedMeta()
                    .foregroundStyle(statusBadgeColor)
                if let onDismiss, !pipeline.isRunning {
                    Button(action: onDismiss) {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Notion.Palette.tertiary)
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("收起流水线")
                }
            }

            if usesHorizontalSteps {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(pipeline.steps) { step in
                        horizontalStepColumn(step)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: compact ? 6 : 8) {
                    ForEach(pipeline.steps) { step in
                        stepRow(step)
                    }
                }
            }

            if let dupID = pipeline.duplicateNoteID {
                HStack(spacing: 8) {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(accent)
                    Text("链接已存在于本地库，已跳过重复写入")
                        .font(Notion.Font.caption)
                        .foregroundStyle(Notion.Palette.secondary)
                    Spacer()
                    Button("查看已有 ›") { onOpenNote(dupID) }
                        .buttonStyle(.plain)
                        .font(Notion.Font.caption.weight(.semibold))
                        .foregroundStyle(accent)
                }
                .padding(.top, 2)
            } else if let degradedID = pipeline.degradedNoteID, let msg = pipeline.degradedMessage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(AppTheme.Semantic.partialAmber)
                    Text(msg)
                        .font(Notion.Font.caption)
                        .foregroundStyle(Notion.Palette.ink)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    Button("补全正文 ›") { onOpenNote(degradedID) }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(AppTheme.Semantic.partialAmber.opacity(colorScheme == .dark ? 0.14 : 0.10))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(AppTheme.Semantic.partialAmber.opacity(0.35), lineWidth: 0.75)
                )
            } else if let noteID = pipeline.activeNoteID, !pipeline.isRunning {
                HStack {
                    Spacer()
                    Button("打开这条笔记 ›") { onOpenNote(noteID) }
                        .buttonStyle(.plain)
                        .font(Notion.Font.caption.weight(.semibold))
                        .foregroundStyle(accent)
                }
            }
        }
        .padding(compact ? 11 : 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .v2GlassCard(cornerRadius: 14, highlighted: pipeline.isRunning)
    }

    private var statusBadgeColor: Color {
        switch pipeline.statusTagText {
        case "RUNNING": return theme.accentColor(for: colorScheme)
        case "PARTIAL": return AppTheme.Semantic.partialAmber
        case "DUPLICATE": return theme.accentColor(for: colorScheme)
        case "DONE": return AppTheme.Semantic.localGreen
        default: return Notion.Palette.tertiary
        }
    }

    private func horizontalStepColumn(_ step: CapturePipelineStep) -> some View {
        let accent = theme.accentColor(for: colorScheme)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                stepStatusIcon(step.status, accent: accent)
                    .frame(width: 15, height: 15, alignment: .center)
                Text("0\(step.id)")
                    .v2MonospacedMeta()
                    .foregroundStyle(step.status == .idle ? Notion.Palette.tertiary : accent)
                Spacer(minLength: 2)
                Text(step.meta)
                    .v2MonospacedMeta()
                    .foregroundStyle(metaColor(for: step.status))
                    .lineLimit(1)
            }
            Text(step.title)
                .font(.system(size: 12, weight: step.status == .idle ? .medium : .semibold))
                .foregroundStyle(step.status == .idle ? Notion.Palette.secondary : Notion.Palette.ink)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Text(step.detail)
                .font(.system(size: 11))
                .foregroundStyle(step.status == .warning ? AppTheme.Semantic.partialAmber : Notion.Palette.tertiary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, minHeight: 88, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Notion.Palette.ink.opacity(colorScheme == .dark ? 0.045 : 0.03))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    step.status == .running ? accent.opacity(0.45) : Notion.Palette.hairline,
                    lineWidth: step.status == .running ? 0.9 : 0.55
                )
        )
    }

    @ViewBuilder
    private func stepStatusIcon(_ status: CapturePipelineStepStatus, accent: Color) -> some View {
        switch status {
        case .idle:
            Image(systemName: "circle")
                .font(.system(size: 11))
                .foregroundStyle(Notion.Palette.tertiary)
        case .running:
            ProgressView()
                .controlSize(.mini)
        case .done:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(AppTheme.Semantic.localGreen)
        case .warning:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundStyle(AppTheme.Semantic.partialAmber)
        case .blocked:
            Image(systemName: "hand.raised.fill")
                .font(.system(size: 11))
                .foregroundStyle(accent)
        }
    }

    private func stepRow(_ step: CapturePipelineStep) -> some View {
        let accent = theme.accentColor(for: colorScheme)
        return HStack(alignment: .top, spacing: 8) {
            stepStatusIcon(step.status, accent: accent)
                .frame(width: 15, height: 15, alignment: .center)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(step.id). \(step.title)")
                        .font(.system(size: compact ? 11.5 : 12.5, weight: step.status == .idle ? .regular : .semibold))
                        .foregroundStyle(step.status == .idle ? Notion.Palette.secondary : Notion.Palette.ink)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(step.meta)
                        .v2MonospacedMeta()
                        .foregroundStyle(metaColor(for: step.status))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                if !compact || step.status != .idle {
                    Text(step.detail)
                        .font(.system(size: 11))
                        .foregroundStyle(step.status == .warning ? AppTheme.Semantic.partialAmber : Notion.Palette.secondary)
                        .lineLimit(2)
                }
            }
        }
    }

    private func metaColor(for status: CapturePipelineStepStatus) -> Color {
        switch status {
        case .done: return colorScheme == .dark ? AppTheme.Semantic.localGreen : Color(hex: 0x15803D)
        case .running, .blocked: return theme.accentColor(for: colorScheme)
        case .warning: return AppTheme.Semantic.partialAmber
        case .idle: return Notion.Palette.tertiary
        }
    }
}

// MARK: - 最近收录队列

private struct RecentCaptureQueueSection: View {
    let queueItems: [CaptureQueueItem]
    let recentNotes: [Note]
    let onOpenNote: (UUID) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(ThemeStore.self) private var theme

    private var mergedRows: [CaptureQueueItem] {
        var rows = queueItems
        let existingIDs = Set(rows.map(\.id))
        for note in recentNotes where !existingIDs.contains(note.id) {
            let domain = note.sourceName.isEmpty
                ? (LocalOrganizer.domain(note.sourceURL) ?? (note.sourceURL.isEmpty ? "纯笔记" : "网页"))
                : note.sourceName
            let isDegraded = note.importStatus != ImportStatus.fullText.rawValue || note.noteSourceKind == .loginWall
            let statusLabel: String
            if note.noteSourceKind == .video {
                statusLabel = "视频 · 仅标题"
            } else if note.noteSourceKind == .document {
                statusLabel = note.importStatus == ImportStatus.fullText.rawValue ? "文档" : "文档 · 仅原文"
            } else {
                statusLabel = note.importStatus
            }
            rows.append(CaptureQueueItem(
                id: note.id,
                title: note.title,
                domain: domain,
                statusLabel: statusLabel,
                isInFlight: false,
                isDegraded: isDegraded,
                isFailed: note.importStatus == ImportStatus.failed.rawValue,
                remark: note.snapshotRemark,
                updatedAt: note.updatedAt
            ))
        }
        return Array(rows.prefix(6))
    }

    var body: some View {
        let accent = theme.accentColor(for: colorScheme)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("最近收录队列")
                    .font(Notion.Font.sectionLabel)
                    .foregroundStyle(Notion.Palette.tertiary)
                Spacer()
                Text("抓不到绝不编造")
                    .font(Notion.Font.caption)
                    .foregroundStyle(Notion.Palette.tertiary)
            }

            if mergedRows.isEmpty {
                Text("暂无最近收录记录，粘贴链接或新建纯笔记后将实时出现在这里。")
                    .font(Notion.Font.secondary)
                    .foregroundStyle(Notion.Palette.secondary)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .v2GlassCard(cornerRadius: 12)
            } else {
                VStack(spacing: 8) {
                    ForEach(mergedRows) { item in
                        Button {
                            onOpenNote(item.id)
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(spacing: 8) {
                                    Text(item.title)
                                        .font(Notion.Font.secondary.weight(.semibold))
                                        .foregroundStyle(Notion.Palette.ink)
                                        .lineLimit(1)
                                    Spacer(minLength: 4)
                                    if item.isInFlight {
                                        HStack(spacing: 4) {
                                            ProgressView().controlSize(.mini)
                                            Text(item.statusLabel)
                                        }
                                        .v2MonospacedMeta()
                                        .foregroundStyle(accent)
                                    } else {
                                        Text(item.statusLabel)
                                            .font(.system(size: 10, weight: .medium))
                                            .foregroundStyle(item.isDegraded ? AppTheme.Semantic.partialAmber : AppTheme.Semantic.localGreen)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(
                                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                                    .fill((item.isDegraded ? AppTheme.Semantic.partialAmber : AppTheme.Semantic.localGreen).opacity(colorScheme == .dark ? 0.14 : 0.10))
                                            )
                                    }
                                }
                                HStack(spacing: 6) {
                                    Text(item.domain)
                                        .v2MonospacedMeta()
                                        .foregroundStyle(Notion.Palette.tertiary)
                                        .lineLimit(1)
                                    if !item.remark.isEmpty {
                                        Text("· \(item.remark)")
                                            .font(Notion.Font.caption)
                                            .foregroundStyle(Notion.Palette.tertiary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 4)
                                    Text(item.isDegraded ? "补全正文 ›" : "查看 ›")
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(accent)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .v2GlassCard(cornerRadius: 12)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}
