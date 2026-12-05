import Foundation
import Observation
import OSLog
import SwiftData
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

@MainActor
@Observable
final class CaptureController {
    private static let pdfFlowLogger = Logger(subsystem: "com.xingjie.knowledgeapp", category: "PDFImport")

    var selectedNoteID: UUID?
    var lastMessage: String?          // 只用于失败
    var notice: String?               // 保存成功的轻提示，不弹框
    var wantsImportSheet = false      // 「粘贴自动保存」关闭时，改为打开收录面板
    var pendingInput: String?         // 关闭自动保存时，把拖入或 ⌘⇧V 的内容带进收录面板
    var undoNoteID: UUID?             // 轻提示里的「撤销」
    var duplicateNoteID: UUID?        // 重复链接提示卡里的已有笔记
    var duplicateText: String?        // 重复链接提示卡里当时粘的那段原文
    var isRefetchingDuplicate = false
    var pendingPDFConfirmation: PendingPDFConfirmation?
    var isShowingPDFConfirmation = false
    var isImportingPDF = false
    var importingPDFLabel: String?
    let pipeline = CapturePipelineState()

    private var handledConfirmationIDs: Set<UUID> = []

    struct PendingPDFConfirmation: Identifiable, Equatable {
        let id = UUID()
        let inspection: PDFInspectionResult
        let stagedFileURL: URL
        let hasConfiguredAPI: Bool
        let deleteTempAfter: Bool
        let message: String
    }

    var autoSaveOnPaste: Bool { CaptureSettings.autoSaveOnPaste }

    private let container: ModelContainer

    init(container: ModelContainer) {
        self.container = container
    }

    private var context: ModelContext { container.mainContext }

    private var uncategorized: Category? {
        (try? context.fetch(FetchDescriptor<Category>()))?.first { $0.name == "未分类" }
    }

    /// 空笔记，默认未分类。不弹分类，也不问「为什么保存」。
    func newNote() {
        let note = Note(title: "未命名", sourceURL: "", category: uncategorized, status: .titleOnly)
        context.insert(note)
        do {
            try context.save()
            selectedNoteID = note.id
        } catch {
            lastMessage = "新建笔记失败：\(error.localizedDescription)"
        }
    }

    func handlePipelineEvent(_ event: CaptureService.PipelineEvent) {
        pipeline.apply(event)
        if case .organized(_, _, _, _, _, _, _, _, _, let fallbackNotice, _, _) = event,
           let fallbackNotice, !fallbackNotice.isEmpty {
            // API 失败回退 LOCAL 时仅给轻量不打扰横幅提示，绝不弹确认框、不失败整条收录。
            notice = fallbackNotice
        }
    }

    func captureClipboard() async {
        #if os(macOS)
        let pasteboard = NSPasteboard.general
        var text: String?
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL],
           let url = urls.map(CaptureService.httpURL).compactMap({ $0 }).first {
            text = url.absoluteString
        } else if let pasted = pasteboard.string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
                  !pasted.isEmpty {
            text = pasted
        }
        guard let text else {
            lastMessage = "剪贴板里没有可收录的链接或文本。"
            return
        }
        if autoSaveOnPaste {
            await apply(CaptureService.capture(text: text, context: context, onEvent: { [weak self] event in
                self?.handlePipelineEvent(event)
            }), text: text)
        } else {
            pendingInput = text
            wantsImportSheet = true
        }
        #endif
    }

    func capturePastedText(_ text: String) async {
        await apply(CaptureService.capture(text: text, context: context, onEvent: { [weak self] event in
            self?.handlePipelineEvent(event)
        }), text: text)
    }

    func captureURL(_ url: URL) async {
        await apply(CaptureService.capture(text: url.absoluteString, context: context, onEvent: { [weak self] event in
            self?.handlePipelineEvent(event)
        }), text: url.absoluteString)
    }

    func handleDrop(providers: [NSItemProvider]) -> Bool {
        Task { await drop(providers) }
        return true
    }

    func undoLast() {
        guard let id = undoNoteID else { return }
        if CaptureService.undo(noteID: id, context: context) {
            undoNoteID = nil
            notice = "已撤销"
        } else {
            lastMessage = "撤销失败，这条笔记可能已被修改或删除。"
        }
    }

    func apply(_ result: CaptureService.Outcome, text: String? = nil) async {
        switch result {
        case .saved(let id, let kind):
            clearDuplicate()
            undoNoteID = id
            switch kind {
            case .link:
                notice = "已保存，正在后台整理"
            case .document:
                notice = "已导入 PDF，正在后台分段提炼"
            case .text:
                notice = "已保存"
            }
        case .duplicate(let id):
            undoNoteID = nil
            notice = nil
            duplicateNoteID = id
            duplicateText = text
        case .empty:
            break
        case .failed(let message):
            lastMessage = message
        }
    }

    /// 统一 PDF 文档导入入口（供 Mac 拖入、文件选择器与 iOS 文件导入复用）：
    /// 1) 会员门槛校验（仅 Pro 会员可导入，退订后已导笔记不动、新导入拦截）；
    /// 2) 加密 PDF 立即拒绝（「加密文档暂不支持」）；
    /// 3) 超 20MB 或超 50 页先将文件安全暂存到容器临时目录，再弹窗确认，彻底避免弹窗期间权限失效或竞态丢失。
    func requestPDFImport(url: URL, deleteTempAfter: Bool = false) async {
        guard ProEntitlementStore.shared.isPro else {
            if deleteTempAfter { try? FileManager.default.removeItem(at: url) }
            lastMessage = "导入 PDF 文档为 Pro 会员功能。升级 Pro 会员后即可导入 PDF 文档，免费版保持原有功能不变。"
            return
        }

        let inspection = await Task.detached(priority: .userInitiated) {
            PDFDocumentImporter.inspect(url: url)
        }.value

        if inspection.isEncrypted {
            if deleteTempAfter { try? FileManager.default.removeItem(at: url) }
            lastMessage = PDFDocumentImporter.encryptedUnsupportedMessage
            return
        }

        if inspection.needsUserConfirmation {
            // 若旧确认仍在队列中且未被确认，先释放其临时文件
            if let stale = pendingPDFConfirmation, stale.deleteTempAfter, !handledConfirmationIDs.contains(stale.id) {
                try? FileManager.default.removeItem(at: stale.stagedFileURL)
            }
            let staged: (url: URL, shouldDelete: Bool)
            if deleteTempAfter {
                staged = (url, true)
            } else {
                staged = await Task.detached(priority: .userInitiated) {
                    Self.stageReadableTempCopy(from: url, fileName: inspection.fileName)
                }.value
            }

            let hasAPI = APIClient.configured != nil
            var parts: [String] = []
            if inspection.needsLargeFileConfirm {
                parts.append("这份 PDF 体积较大（\(inspection.formattedFileSize)，超过 20 MB 原文附件上限），继续导入将仅提取正文文字，不内嵌原文文件。")
            }
            if inspection.needsLongDocConfirm {
                if hasAPI {
                    parts.append("这份 PDF 共 \(inspection.pageCount) 页，较长，提炼需要几十秒、会调多次 API（单篇最多 \(inspection.estimatedAPICallCap) 次），是否继续？")
                } else {
                    parts.append("这份 PDF 共 \(inspection.pageCount) 页，较长，将按本地规则分段抽取全篇内容，需要几秒时间，是否继续？")
                }
            }
            let pending = PendingPDFConfirmation(
                inspection: inspection,
                stagedFileURL: staged.url,
                hasConfiguredAPI: hasAPI,
                deleteTempAfter: staged.shouldDelete,
                message: parts.joined(separator: "\n\n")
            )
            logPDFFlow("requestPDFImport.promptShown file=\(inspection.fileName) pages=\(inspection.pageCount) bytes=\(inspection.fileSizeBytes) staged=\(staged.shouldDelete)")
            pendingPDFConfirmation = pending
            isShowingPDFConfirmation = true
            return
        }

        await performPDFImport(
            url: url,
            preferredFileName: inspection.fileName,
            pageCountHint: inspection.pageCount,
            allowAPI: true,
            deleteTempAfter: deleteTempAfter
        )
    }

    /// 仅关闭确认弹窗状态，绝不在此处提前销毁 `pendingPDFConfirmation` 或临时文件，
    /// 避免 SwiftUI 在触发「继续导入」按钮动作前把待确认任务清空导致静默失败。
    func dismissPDFConfirmationSheet() {
        isShowingPDFConfirmation = false
    }

    func confirmPendingPDFImport(_ pending: PendingPDFConfirmation, allowAPI: Bool) async {
        guard handledConfirmationIDs.insert(pending.id).inserted else { return }
        isShowingPDFConfirmation = false
        if pendingPDFConfirmation?.id == pending.id {
            pendingPDFConfirmation = nil
        }
        logPDFFlow("confirmPendingPDFImport.accepted file=\(pending.inspection.fileName) pages=\(pending.inspection.pageCount) allowAPI=\(allowAPI)")
        await performPDFImport(
            url: pending.stagedFileURL,
            preferredFileName: pending.inspection.fileName,
            pageCountHint: pending.inspection.pageCount,
            allowAPI: allowAPI,
            deleteTempAfter: pending.deleteTempAfter
        )
    }

    /// 兼容旧调用签名（无参数时取当前待确认项）。
    func confirmPendingPDFImport(allowAPI: Bool) async {
        guard let pending = pendingPDFConfirmation else {
            logPDFFlow("confirmPendingPDFImport.noPendingWarning")
            return
        }
        await confirmPendingPDFImport(pending, allowAPI: allowAPI)
    }

    func cancelPendingPDFImport(_ pending: PendingPDFConfirmation? = nil) {
        let target = pending ?? pendingPDFConfirmation
        isShowingPDFConfirmation = false
        if let target {
            if !handledConfirmationIDs.contains(target.id), target.deleteTempAfter {
                try? FileManager.default.removeItem(at: target.stagedFileURL)
            }
            if pendingPDFConfirmation?.id == target.id {
                pendingPDFConfirmation = nil
            }
            logPDFFlow("cancelPendingPDFImport file=\(target.inspection.fileName)")
        } else {
            pendingPDFConfirmation = nil
        }
    }

    private func performPDFImport(
        url: URL,
        preferredFileName: String?,
        pageCountHint: Int,
        allowAPI: Bool,
        deleteTempAfter: Bool
    ) async {
        let displayName = (preferredFileName?.isEmpty == false ? preferredFileName! : url.lastPathComponent)
        let label = displayName.isEmpty ? "PDF 文档" : displayName
        let progressText = pageCountHint > 0
            ? "正在导入《\(label)》（共 \(pageCountHint) 页）…"
            : "正在导入《\(label)》…"

        isImportingPDF = true
        importingPDFLabel = progressText
        undoNoteID = nil
        notice = progressText
        handlePipelineEvent(.started(label: label, isLink: false, isDocument: true))
        logPDFFlow("performPDFImport.start file=\(label) pagesHint=\(pageCountHint) allowAPI=\(allowAPI)")

        defer {
            isImportingPDF = false
            importingPDFLabel = nil
            if deleteTempAfter {
                try? FileManager.default.removeItem(at: url)
            }
        }

        let isReadable = await Task.detached(priority: .userInitiated) { () -> Bool in
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            return FileManager.default.isReadableFile(atPath: url.path)
        }.value

        guard isReadable else {
            let err = "无法读取 PDF 文件《\(label)》，请重试或检查文件权限。"
            logPDFFlow("performPDFImport.unreadable file=\(label)")
            handlePipelineEvent(.failed(err))
            notice = nil
            lastMessage = err
            return
        }

        let outcome = await CaptureService.capturePDF(
            url: url,
            preferredFileName: label,
            context: context,
            allowAPI: allowAPI,
            onEvent: { [weak self] event in
                self?.handlePipelineEvent(event)
            }
        )
        await apply(outcome)
        switch outcome {
        case .saved(let noteID, _):
            selectedNoteID = noteID
            logPDFFlow("performPDFImport.saved file=\(label) noteID=\(noteID.uuidString)")
        case .failed(let message):
            notice = nil
            logPDFFlow("performPDFImport.failed file=\(label) reason=\(message)")
        case .duplicate, .empty:
            notice = nil
            logPDFFlow("performPDFImport.unexpectedEmpty file=\(label)")
        }
    }

    /// 在弹出超 50 页 / 超 20MB 确认窗前将 PDF 拷贝到沙盒临时目录，防止用户等待确认期间安全作用域权限失效。
    private nonisolated static func stageReadableTempCopy(from sourceURL: URL, fileName: String) -> (url: URL, shouldDelete: Bool) {
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer { if accessed { sourceURL.stopAccessingSecurityScopedResource() } }
        let safeName = fileName.replacingOccurrences(of: "/", with: "-")
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("ka-pdf-stage-\(UUID().uuidString)-\(safeName)")
        do {
            try FileManager.default.copyItem(at: sourceURL, to: dest)
            return (dest, true)
        } catch {
            return (sourceURL, false)
        }
    }

    private func logPDFFlow(_ detail: String) {
        let ts = ISO8601DateFormatter().string(from: Date())
        let line = "[PDFImportFlow] ts=\(ts) \(detail)"
        Self.pdfFlowLogger.notice("\(line, privacy: .public)")
        #if DEBUG
        print(line)
        #endif
    }

    func clearDuplicate() {
        duplicateNoteID = nil
        duplicateText = nil
        isRefetchingDuplicate = false
    }

    /// 重复链接 → 重新抓取更新（拖入 / ⌘⇧V 路径用，提示卡在 LibraryView 里）。
    func refetchDuplicate() async {
        guard let id = duplicateNoteID, !isRefetchingDuplicate else { return }
        isRefetchingDuplicate = true
        let ok = await CaptureService.refetchNote(id: id, context: context)
        isRefetchingDuplicate = false
        clearDuplicate()
        notice = ok ? "已重新抓取，内容已更新。" : "重新抓取失败，请稍后再试。"
        undoNoteID = nil
    }

    /// 重复链接 → 再存一条（拖入 / ⌘⇧V 路径用）。
    func saveDuplicateAsNew() async {
        guard let text = duplicateText else { return }
        let result = await CaptureService.capture(text: text, context: context, allowDuplicate: true, onEvent: { [weak self] event in
            self?.handlePipelineEvent(event)
        })
        await apply(result, text: text)
    }

    func exportSelectedNote() {
        guard let id = selectedNoteID,
              let note = (try? context.fetch(FetchDescriptor<Note>()))?.first(where: { $0.id == id }) else {
            lastMessage = "请先在列表里选一条笔记。"
            return
        }
        do {
            let source = try ExportService.markdown(note: note)
            try presentSave(from: source, suggestedName: sanitized(note.title) + ".md")
        } catch {
            lastMessage = "导出失败：\(error.localizedDescription)"
        }
    }

    func exportLibraryJSON() {
        do {
            let notes = try context.fetch(FetchDescriptor<Note>())
            let categories = try context.fetch(FetchDescriptor<Category>())
            let links = try context.fetch(FetchDescriptor<NoteLink>())
            let source = try ExportService.libraryJSON(notes: notes, categories: categories, links: links)
            try presentSave(from: source, suggestedName: "知识库.json")
        } catch {
            lastMessage = "导出失败：\(error.localizedDescription)"
        }
    }

    func exportLibraryMarkdown() {
        do {
            let notes = try context.fetch(FetchDescriptor<Note>())
            let source = try ExportService.libraryMarkdown(notes: notes)
            try presentSave(from: source, suggestedName: "知识库.md")
        } catch {
            lastMessage = "导出失败：\(error.localizedDescription)"
        }
    }

    private enum DroppedPayload {
        case pdfURL(url: URL, deleteTempAfter: Bool)
        case text(String)
    }

    private func drop(_ providers: [NSItemProvider]) async {
        guard let payload = await firstPayload(from: providers) else { return }
        switch payload {
        case .pdfURL(let url, let deleteTempAfter):
            await requestPDFImport(url: url, deleteTempAfter: deleteTempAfter)
        case .text(let text):
            if autoSaveOnPaste {
                await apply(CaptureService.capture(text: text, context: context, onEvent: { [weak self] event in
                    self?.handlePipelineEvent(event)
                }), text: text)
            } else {
                pendingInput = text
                wantsImportSheet = true
            }
        }
    }

    private func firstPayload(from providers: [NSItemProvider]) async -> DroppedPayload? {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
                || provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
               let url = await loadURL(from: provider) {
                if PDFDocumentImporter.isPDFURL(url) {
                    return .pdfURL(url: url, deleteTempAfter: false)
                }
                if let http = CaptureService.httpURL(url) {
                    return .text(http.absoluteString)
                }
                if url.isFileURL, let fileText = try? String(contentsOf: url, encoding: .utf8),
                   !fileText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return .text(fileText)
                }
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier),
               let tempURL = await loadPDFTempCopy(from: provider) {
                return .pdfURL(url: tempURL, deleteTempAfter: true)
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
               let text = await loadString(from: provider) {
                return .text(text)
            }
        }
        return nil
    }

    private func loadPDFTempCopy(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: UTType.pdf.identifier) { url, _ in
                guard let url else {
                    continuation.resume(returning: nil)
                    return
                }
                let fileName = url.lastPathComponent.isEmpty ? "dropped-\(UUID().uuidString).pdf" : url.lastPathComponent
                let dest = FileManager.default.temporaryDirectory
                    .appendingPathComponent("ka-pdf-\(UUID().uuidString)-\(fileName)")
                do {
                    try FileManager.default.copyItem(at: url, to: dest)
                    continuation.resume(returning: dest)
                } catch {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private func loadURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                continuation.resume(returning: url)
            }
        }
    }

    private func loadString(from provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: NSString.self) { value, _ in
                continuation.resume(returning: (value as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
    }

    private func presentSave(from source: URL, suggestedName: String) throws {
        #if os(macOS)
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = suggestedName
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let destination = panel.url else {
            try? FileManager.default.removeItem(at: source)
            return
        }
        let files = FileManager.default
        if files.fileExists(atPath: destination.path) {
            try files.removeItem(at: destination)
        }
        try files.moveItem(at: source, to: destination)
        #else
        _ = source
        _ = suggestedName
        #endif
    }

    private func sanitized(_ title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = trimmed.replacingOccurrences(of: "/", with: "-")
        return cleaned.isEmpty ? "笔记" : cleaned
    }
}

struct CaptureControllerKey: FocusedValueKey {
    typealias Value = CaptureController
}

extension FocusedValues {
    var captureController: CaptureController? {
        get { self[CaptureControllerKey.self] }
        set { self[CaptureControllerKey.self] = newValue }
    }
}

#if os(macOS)
struct CaptureCommands: Commands {
    @FocusedValue(\.captureController) private var capture

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("新建笔记") { capture?.newNote() }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(capture == nil)
            Button("从剪贴板收录") {
                Task { await capture?.captureClipboard() }
            }
            .keyboardShortcut("v", modifiers: [.command, .shift])
            .disabled(capture == nil)
        }
        CommandGroup(after: .saveItem) {
            Button("导出当前笔记…") { capture?.exportSelectedNote() }
                .disabled(capture?.selectedNoteID == nil)
            Button("导出整库 JSON…") { capture?.exportLibraryJSON() }
                .disabled(capture == nil)
            Button("导出整库 Markdown…") { capture?.exportLibraryMarkdown() }
                .disabled(capture == nil)
        }
    }
}
#endif
