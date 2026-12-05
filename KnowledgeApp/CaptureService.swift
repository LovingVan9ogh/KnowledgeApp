import Foundation
import OSLog
import SwiftData
#if os(macOS)
import AppKit
#endif
#if canImport(UIKit)
import UIKit
#endif

/// Shared capture helper used by ImportView, CaptureController, and drag-drop.
/// Auto-save lives in CaptureSettings (App Group suite) so a future Share Extension can read it.
enum CaptureService {
    static let titleLimit = 80
    private static let pdfImportLogger = Logger(subsystem: "com.xingjie.knowledgeapp", category: "PDFImport")

    static var autoSaveOnPaste: Bool { CaptureSettings.autoSaveOnPaste }

    enum Kind: Equatable {
        case text
        case link
        case document
    }

    enum Outcome: Equatable {
        case saved(noteID: UUID, kind: Kind)
        case duplicate(noteID: UUID)
        case empty
        case failed(String)
    }

    /// 端侧 4 步收录流水线真实事件（绝不写死假进度）。
    enum PipelineEvent {
        case started(label: String, isLink: Bool, isDocument: Bool = false)
        case duplicateBlocked(noteID: UUID, label: String)
        case queued(noteID: UUID, title: String, domain: String, isLink: Bool)
        case fetchFinished(
            noteID: UUID,
            title: String,
            domain: String,
            status: ImportStatus,
            sourceKind: NoteSourceKind,
            bodyCount: Int,
            elapsedSeconds: TimeInterval,
            remark: String
        )
        case organizingStarted(noteID: UUID)
        case organized(
            noteID: UUID,
            title: String,
            categoryName: String,
            usedDomainHabit: Bool,
            tagCount: Int,
            summaryCount: Int,
            keyPointCount: Int,
            engineMessage: String,
            provenance: OrganizationProvenance,
            fallbackNotice: String?,
            status: ImportStatus,
            sourceKind: NoteSourceKind
        )
        case savedLocally(noteID: UUID, title: String, domain: String, status: ImportStatus, sourceKind: NoteSourceKind)
        case failed(String)
    }

    static func displayTitle(for text: String) -> String {
        let line = text.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline)
            .first.map(String.init) ?? text
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count <= titleLimit { return trimmed }
        return String(trimmed.prefix(titleLimit))
    }

    static func clipboardText() -> String? {
        #if os(macOS)
        return NSPasteboard.general.string(forType: .string)
        #elseif canImport(UIKit)
        return UIPasteboard.general.string
        #else
        return nil
        #endif
    }

    /// True when the text change looks like a paste, not typed input.
    static func isPaste(from old: String, to new: String) -> Bool {
        let pasted = clipboardText()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !pasted.isEmpty else { return false }
        let substantial = pasted.count > 1 || httpURL(from: pasted) != nil
        guard substantial else { return false }
        if new.trimmingCharacters(in: .whitespacesAndNewlines) == pasted { return true }
        if let inserted = insertion(from: old, to: new), inserted == pasted { return true }
        return false
    }

    static func httpURL(from text: String) -> URL? {
        httpURL(URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    static func httpURL(_ url: URL?) -> URL? {
        guard let url, let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    /// Insert the note immediately, then organize (and fetch a link's page) in the background.
    /// allowDuplicate: 同一条链接再粘一次时，跳过查重、直接再存一条新笔记。
    @MainActor
    static func capture(
        text: String,
        context: ModelContext,
        allowDuplicate: Bool = false,
        onEvent: (@MainActor (PipelineEvent) -> Void)? = nil
    ) async -> Outcome {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return .empty }
        if let url = httpURL(from: value) {
            return await captureLink(url, context: context, allowDuplicate: allowDuplicate, onEvent: onEvent)
        }
        return capturePlainText(value, context: context, onEvent: onEvent)
    }

    /// 手动「新建纯笔记」模式：支持独立标题与正文，默认进「未分类」，不强制来源链接。
    @MainActor
    static func captureManualNote(
        title rawTitle: String,
        body rawBody: String,
        context: ModelContext,
        onEvent: (@MainActor (PipelineEvent) -> Void)? = nil
    ) -> Outcome {
        let trimmedBody = rawBody.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedTitle = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty || !trimmedBody.isEmpty else { return .empty }

        let finalTitle = trimmedTitle.isEmpty ? displayTitle(for: trimmedBody) : trimmedTitle
        onEvent?(.started(label: finalTitle, isLink: false))

        let note = Note(
            title: finalTitle,
            sourceURL: "",
            category: uncategorized(in: context),
            status: .fullText
        )
        note.body = trimmedBody
        context.insert(note)
        do { try context.save() } catch {
            let err = "保存失败：\(error.localizedDescription)"
            onEvent?(.failed(err))
            return .failed(err)
        }
        let noteID = note.id
        onEvent?(.queued(noteID: noteID, title: finalTitle, domain: "纯笔记", isLink: false))
        Task { @MainActor in
            await organize(note, context: context, isLink: false, onEvent: onEvent)
        }
        return .saved(noteID: noteID, kind: .text)
    }

    /// 文档分支（2026-12-02 文档 MVP）：PDF 提取 → 存笔记与原文附件（遵循 20MB 上限）→ 走文档分段提炼。
    @MainActor
    static func capturePDF(
        url: URL,
        preferredFileName: String? = nil,
        context: ModelContext,
        allowAPI: Bool = true,
        awaitOrganize: Bool = false,
        onEvent: (@MainActor (PipelineEvent) -> Void)? = nil
    ) async -> Outcome {
        let rawLabel = (preferredFileName?.isEmpty == false ? preferredFileName! : url.lastPathComponent)
        let label = rawLabel.isEmpty ? "PDF 文档" : rawLabel
        onEvent?(.started(label: label, isLink: false, isDocument: true))
        let extractStart = Date()
        let extraction = await Task.detached(priority: .userInitiated) {
            PDFDocumentImporter.extract(url: url, preferredFileName: preferredFileName)
        }.value
        let elapsed = Date().timeIntervalSince(extractStart)

        if extraction.isEncrypted {
            onEvent?(.failed(PDFDocumentImporter.encryptedUnsupportedMessage))
            return .failed(PDFDocumentImporter.encryptedUnsupportedMessage)
        }

        let safeTitle = PDFDocumentImporter.sanitizeExtractedText(extraction.title)
        let safeBody = PDFDocumentImporter.sanitizeExtractedText(extraction.body)
        let safeRemark = PDFDocumentImporter.sanitizeExtractedText(extraction.remark)

        let status: ImportStatus = extraction.extractedEmpty ? .titleOnly : .fullText
        let note = Note(
            title: safeTitle,
            sourceURL: "",
            category: uncategorized(in: context),
            status: status
        )
        note.body = safeBody
        note.sourceKind = NoteSourceKind.document.rawValue
        note.sourceName = extraction.pageCount > 0 ? "PDF 文档 · \(extraction.pageCount) 页" : "PDF 文档"
        note.bodyTruncated = extraction.bodyTruncated
        note.snapshotRemark = safeRemark
        context.insert(note)

        let pdfAsset = ImportedAsset(
            sourceURL: "pdf://\(extraction.fileName)",
            kind: .document,
            byteCount: extraction.fileSizeBytes,
            data: extraction.rawPDFData
        )
        NoteAssetStore.attach([pdfAsset], to: note, in: context)

        do {
            try context.save()
        } catch {
            let err = "保存失败：\(error.localizedDescription)"
            onEvent?(.failed(err))
            return .failed(err)
        }

        let noteID = note.id
        logPDFBodyAudit(stage: "capturePDF.postSave", note: note, context: context)
        let sourceLabel = note.sourceName
        onEvent?(.queued(noteID: noteID, title: note.title, domain: sourceLabel, isLink: false))
        onEvent?(.fetchFinished(
            noteID: noteID,
            title: note.title,
            domain: sourceLabel,
            status: status,
            sourceKind: .document,
            bodyCount: note.body.count,
            elapsedSeconds: elapsed,
            remark: note.snapshotRemark
        ))

        if awaitOrganize {
            await organizeDocument(note, extraction: extraction, context: context, allowAPI: allowAPI, onEvent: onEvent)
        } else {
            Task { @MainActor in
                await organizeDocument(note, extraction: extraction, context: context, allowAPI: allowAPI, onEvent: onEvent)
            }
        }
        return .saved(noteID: noteID, kind: .document)
    }

    @MainActor
    private static func organizeDocument(
        _ note: Note,
        extraction: PDFExtractionResult,
        context: ModelContext,
        allowAPI: Bool,
        onEvent: (@MainActor (PipelineEvent) -> Void)? = nil
    ) async {
        guard noteStillExists(note.id, context: context) else { return }
        onEvent?(.organizingStarted(noteID: note.id))
        let categories = (try? context.fetch(FetchDescriptor<Category>())) ?? []
        let outcome = await OrganizationService.organizeDocument(
            note,
            extraction: extraction,
            categories: categories,
            allowAPI: allowAPI
        )
        guard noteStillExists(note.id, context: context) else { return }
        let categoryName = note.category?.name ?? "未分类"
        let status = ImportStatus(rawValue: note.importStatus) ?? .titleOnly
        onEvent?(.organized(
            noteID: note.id,
            title: note.title,
            categoryName: categoryName,
            usedDomainHabit: false,
            tagCount: note.tags.count,
            summaryCount: note.summary.isEmpty ? 0 : 1,
            keyPointCount: note.keyPoints.count,
            engineMessage: outcome.message,
            provenance: outcome.provenance,
            fallbackNotice: outcome.fallbackNotice,
            status: status,
            sourceKind: .document
        ))
        note.updatedAt = Date()
        try? context.save()
        logPDFBodyAudit(stage: "organizeDocument.postSave", note: note, context: context)
        let sourceLabel = note.sourceName.isEmpty ? "PDF 文档" : note.sourceName
        onEvent?(.savedLocally(
            noteID: note.id,
            title: note.title,
            domain: sourceLabel,
            status: status,
            sourceKind: .document
        ))
    }

    @MainActor
    static func undo(noteID: UUID, context: ModelContext) -> Bool {
        guard let note = (try? context.fetch(FetchDescriptor<Note>()))?.first(where: { $0.id == noteID }) else {
            return false
        }
        context.delete(note)
        do {
            try context.save()
            return true
        } catch {
            return false
        }
    }

    @MainActor
    private static func capturePlainText(
        _ value: String,
        context: ModelContext,
        onEvent: (@MainActor (PipelineEvent) -> Void)? = nil
    ) -> Outcome {
        let title = displayTitle(for: value)
        onEvent?(.started(label: title, isLink: false))
        let note = Note(
            title: title,
            sourceURL: "",
            category: uncategorized(in: context),
            status: .fullText
        )
        note.body = value
        context.insert(note)
        do { try context.save() } catch {
            let err = "保存失败：\(error.localizedDescription)"
            onEvent?(.failed(err))
            return .failed(err)
        }
        let noteID = note.id
        onEvent?(.queued(noteID: noteID, title: title, domain: "纯笔记", isLink: false))
        Task { @MainActor in
            await organize(note, context: context, isLink: false, onEvent: onEvent)
        }
        return .saved(noteID: noteID, kind: .text)
    }

    /// 同一条链接有多条笔记时，取最早建的那条（「查看已有」要看的是原笔记，
    /// 不是后来「再存一条」存出来的副本；不排序的 fetch 先后顺序不定）。
    @MainActor
    private static func earliestNote(forKey key: String, context: ModelContext) -> Note? {
        let matches = (try? context.fetch(FetchDescriptor<Note>()))?.filter {
            ImportService.canonicalURL($0.sourceURL) == key
        } ?? []
        return matches.sorted {
            if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
            return $0.id.uuidString < $1.id.uuidString
        }.first
    }

    @MainActor
    private static func captureLink(
        _ url: URL,
        context: ModelContext,
        allowDuplicate: Bool = false,
        onEvent: (@MainActor (PipelineEvent) -> Void)? = nil
    ) async -> Outcome {
        let domainLabel = LocalOrganizer.domain(url.absoluteString) ?? (url.host ?? url.absoluteString)
        onEvent?(.started(label: domainLabel, isLink: true))

        let key = ImportService.canonicalURL(url.absoluteString)
        if !allowDuplicate, let existing = earliestNote(forKey: key, context: context) {
            onEvent?(.duplicateBlocked(noteID: existing.id, label: existing.title.isEmpty ? domainLabel : existing.title))
            return .duplicate(noteID: existing.id)
        }
        let note = Note(
            title: ImportService.missingTitle,
            sourceURL: url.absoluteString,
            category: uncategorized(in: context),
            status: .titleOnly
        )
        note.sourceName = url.host ?? ""
        context.insert(note)
        do { try context.save() } catch {
            let err = "保存失败：\(error.localizedDescription)"
            onEvent?(.failed(err))
            return .failed(err)
        }
        let noteID = note.id
        onEvent?(.queued(noteID: noteID, title: domainLabel, domain: domainLabel, isLink: true))
        Task { @MainActor in
            guard noteStillExists(noteID, context: context) else { return }
            let fetchStart = Date()
            let result = await ImportService.fetchPage(from: url)
            let elapsed = Date().timeIntervalSince(fetchStart)
            guard noteStillExists(noteID, context: context) else { return }
            NoteAssetStore.apply(result, to: note, in: context)
            try? context.save()
            onEvent?(.fetchFinished(
                noteID: noteID,
                title: note.title,
                domain: domainLabel,
                status: result.status,
                sourceKind: result.sourceKind,
                bodyCount: note.body.count,
                elapsedSeconds: elapsed,
                remark: note.snapshotRemark
            ))
            await organize(note, context: context, isLink: true, onEvent: onEvent)
        }
        return .saved(noteID: noteID, kind: .link)
    }

    /// 重新抓取一条已有笔记的来源页（正文存坏了、或页面更新了）。
    /// 只更新标题/正文/状态/摘要与自动标签，不动分类、用户标签、创建时间与“为什么保存”。
    /// 抓不到干净正文时正文留空，不把原始 JSON 之类的垃圾存进来。
    /// 注意：organize() 会按域名记忆重算分类、没记忆就回「未分类」，
    /// 所以这里先记下原分类、整理完再还回去，重新抓取才真的不动分类。
    @MainActor
    static func refetch(_ note: Note, context: ModelContext) async -> Bool {
        guard let url = URL(string: note.sourceURL), httpURL(url) != nil else { return false }
        let originalCategory = note.category
        let result = await ImportService.fetchPage(from: url)
        guard noteStillExists(note.id, context: context) else { return false }
        note.title = result.title
        note.body = result.body
        note.importStatus = result.status.rawValue
        note.bodyTruncated = result.bodyTruncated
        note.snapshotRemark = result.snapshotRemark
        try? context.save()
        await organize(note, context: context)
        guard noteStillExists(note.id, context: context) else { return false }
        note.category = originalCategory
        try? context.save()
        return true
    }

    /// 按 id 重新抓取一条已有笔记（重复链接提示里的「重新抓取更新」用）。
    /// 只更新标题/正文/状态/摘要与自动标签，不动分类、用户标签、创建时间与“为什么保存”。
    @MainActor
    static func refetchNote(id: UUID, context: ModelContext) async -> Bool {
        guard let note = (try? context.fetch(FetchDescriptor<Note>()))?.first(where: { $0.id == id }) else { return false }
        return await refetch(note, context: context)
    }

    @MainActor
    private static func organize(
        _ note: Note,
        context: ModelContext,
        isLink: Bool = true,
        onEvent: (@MainActor (PipelineEvent) -> Void)? = nil
    ) async {
        guard noteStillExists(note.id, context: context) else { return }
        onEvent?(.organizingStarted(noteID: note.id))
        let categories = (try? context.fetch(FetchDescriptor<Category>())) ?? []
        let outcome = await OrganizationService.organize(note, categories: categories)
        guard noteStillExists(note.id, context: context) else { return }
        let categoryName = note.category?.name ?? "未分类"
        let usedDomainHabit = isLink
            && LocalOrganizer.categoryOverride(sourceURL: note.sourceURL) != nil
            && categoryName != "未分类"
        let status = ImportStatus(rawValue: note.importStatus) ?? .titleOnly
        onEvent?(.organized(
            noteID: note.id,
            title: note.title,
            categoryName: categoryName,
            usedDomainHabit: usedDomainHabit,
            tagCount: note.tags.count,
            summaryCount: note.summary.isEmpty ? 0 : 1,
            keyPointCount: note.keyPoints.count,
            engineMessage: outcome.message,
            provenance: outcome.provenance,
            fallbackNotice: outcome.fallbackNotice,
            status: status,
            sourceKind: note.noteSourceKind
        ))
        note.updatedAt = Date()
        try? context.save()
        let domainLabel = isLink ? (LocalOrganizer.domain(note.sourceURL) ?? note.sourceName) : "纯笔记"
        onEvent?(.savedLocally(
            noteID: note.id,
            title: note.title,
            domain: domainLabel,
            status: status,
            sourceKind: note.noteSourceKind
        ))
    }

    @MainActor
    private static func uncategorized(in context: ModelContext) -> Category? {
        (try? context.fetch(FetchDescriptor<Category>()))?.first { $0.name == "未分类" }
    }

    @MainActor
    private static func noteStillExists(_ id: UUID, context: ModelContext) -> Bool {
        (try? context.fetch(FetchDescriptor<Note>()))?.contains(where: { $0.id == id }) == true
    }

    /// 永久保留的 PDF 正文长度核对日志（2026-12-02 缺陷一定位要求）：
    /// 记录时间点、调用位置、内存 body.count、UTF-8 字节数、U+0000(NUL) 字符数，
    /// 并用独立 ModelContext 从底层 SQLite 回读 persistedBodyCount，防止 NUL 字节导致 SQLite 静默截断。
    /// 仅记录长度与计数，绝不打印正文内容或任何密钥。
    @MainActor
    static func logPDFBodyAudit(stage: String, note: Note, context: ModelContext) {
        let timestamp = ISO8601DateFormatter().string(from: Date())
        let memCount = note.body.count
        let memUTF8 = note.body.utf8.count
        let nulCount = note.body.unicodeScalars.reduce(into: 0) { if $1.value == 0 { $0 += 1 } }
        let noteID = note.id

        let freshContext = ModelContext(context.container)
        let persistedNote = (try? freshContext.fetch(FetchDescriptor<Note>()))?.first(where: { $0.id == noteID })
        let persistedCount = persistedNote?.body.count ?? -1
        let persistedUTF8 = persistedNote?.body.utf8.count ?? -1

        let line = "[PDFBodyAudit] ts=\(timestamp) stage=\(stage) noteID=\(noteID.uuidString) inMemoryChars=\(memCount) inMemoryUTF8=\(memUTF8) nulScalars=\(nulCount) persistedChars=\(persistedCount) persistedUTF8=\(persistedUTF8)"
        pdfImportLogger.notice("\(line, privacy: .public)")
        #if DEBUG
        print(line)
        #endif
    }

    private static func insertion(from old: String, to new: String) -> String? {
        guard new.count >= old.count else { return nil }
        var prefix = 0
        let oldChars = Array(old)
        let newChars = Array(new)
        while prefix < oldChars.count, prefix < newChars.count, oldChars[prefix] == newChars[prefix] {
            prefix += 1
        }
        var suffix = 0
        while suffix < oldChars.count - prefix,
              suffix < newChars.count - prefix,
              oldChars[oldChars.count - 1 - suffix] == newChars[newChars.count - 1 - suffix] {
            suffix += 1
        }
        return String(newChars[prefix..<(newChars.count - suffix)])
    }
}
