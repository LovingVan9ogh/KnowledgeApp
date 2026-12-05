import Foundation

/// 逐篇 Markdown 导出的单条失败明细。
struct MarkdownExportFailure: Identifiable, Equatable, Sendable {
    let id: UUID
    let title: String
    let reason: String
}

/// 未能导出本地图片附件的诚实说明。
struct MarkdownAssetNotice: Identifiable, Equatable, Sendable {
    let id: UUID
    let noteTitle: String
    let reason: String

    init(id: UUID = UUID(), noteTitle: String, reason: String) {
        self.id = id
        self.noteTitle = noteTitle
        self.reason = reason
    }
}

/// 一键导出全部在库笔记为 Markdown 文件夹的结果报告。
struct MarkdownFolderExportReport: Equatable, Sendable {
    let directoryURL: URL
    let totalAttempted: Int
    let succeededCount: Int
    let exportedAssetCount: Int
    let failures: [MarkdownExportFailure]
    let unexportedAssets: [MarkdownAssetNotice]

    var failedCount: Int { failures.count }
}

// Explicit value snapshots keep persistence implementation details out of backups.
enum ExportService {
    private struct Library: Encodable {
        let notes: [NoteSnapshot]
        let categories: [String]
        let links: [LinkSnapshot]
    }
    private struct LinkSnapshot: Encodable {
        let first: UUID?
        let second: UUID?
    }
    private struct NoteSnapshot: Encodable {
        let id: UUID
        let title: String
        let body: String
        let sourceURL: String
        let sourceName: String
        let author: String
        let category: String?
        let tags: [String]
        let reason: String
        let favorite: Bool
        let pinned: Bool
        let createdAt: Date
        let updatedAt: Date
        let summary: String
        let keyPoints: [String]
        let importStatus: String

        init(_ note: Note) {
            id = note.id; title = note.title; body = note.body
            sourceURL = note.sourceURL; sourceName = note.sourceName; author = note.author
            category = note.category?.name; tags = note.tags; reason = note.reason
            favorite = note.favorite; pinned = note.pinned
            createdAt = note.createdAt; updatedAt = note.updatedAt
            summary = note.summary; keyPoints = note.keyPoints; importStatus = note.importStatus
        }
    }

    static func libraryJSON(notes: [Note], categories: [Category], links: [NoteLink]) throws -> URL {
        let backup = Library(notes: notes.map(NoteSnapshot.init), categories: categories.map(\.name),
                             links: links.map { LinkSnapshot(first: $0.first?.id, second: $0.second?.id) })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try write(encoder.encode(backup), extension: "json")
    }

    static func markdown(note: Note) throws -> URL {
        return try write(Data(markdownText(note: note).utf8), extension: "md")
    }

    static func libraryMarkdown(notes: [Note]) throws -> URL {
        let text = notes.sorted { $0.createdAt < $1.createdAt }
            .map { markdownText(note: $0) }.joined(separator: "\n\n---\n\n")
        return try write(Data(text.utf8), extension: "md")
    }

    // MARK: - 阶段 2：一键导出全部在库笔记为独立 .md 文件（只读操作，绝不修改任何笔记）

    /// 将全部在库笔记（排除垃圾桶）逐篇导出为 `<净化标题>.md` 到用户指定文件夹：
    /// - 顶部 YAML frontmatter：title / date / category / tags / source；
    /// - 正文完全按库内 `note.body` 原样写入（零改写、零裁切、零重排）；
    /// - 本地图片附件写入 `assets/` 子目录并以相对路径引用；无本地数据的附件如实写明原因。
    /// - 全程只读 SwiftData 对象，不写入、不修改任何库数据。
    static func exportAllMarkdown(notes: [Note], to directoryURL: URL) -> MarkdownFolderExportReport {
        let activeNotes = notes
            .filter { !$0.isTrashed }
            .sorted {
                if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
                return $0.id.uuidString < $1.id.uuidString
            }

        let accessing = directoryURL.startAccessingSecurityScopedResource()
        defer {
            if accessing { directoryURL.stopAccessingSecurityScopedResource() }
        }

        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        } catch {
            let reason = "无法创建或访问目标文件夹：\(error.localizedDescription)"
            let allFailed = activeNotes.map {
                MarkdownExportFailure(
                    id: $0.id,
                    title: displayTitle(for: $0),
                    reason: reason
                )
            }
            return MarkdownFolderExportReport(
                directoryURL: directoryURL,
                totalAttempted: activeNotes.count,
                succeededCount: 0,
                exportedAssetCount: 0,
                failures: allFailed,
                unexportedAssets: []
            )
        }

        var usedNamesLowercased = Set<String>()
        if let existing = try? fm.contentsOfDirectory(atPath: directoryURL.path) {
            for name in existing {
                usedNamesLowercased.insert(name.lowercased())
            }
        }

        let assetsDirectory = directoryURL.appendingPathComponent("assets", isDirectory: true)
        var assetsDirCreated = false
        var succeeded = 0
        var exportedAssets = 0
        var failures: [MarkdownExportFailure] = []
        var unexportedAssets: [MarkdownAssetNotice] = []

        for note in activeNotes {
            let noteTitle = displayTitle(for: note)
            do {
                let filename = uniqueMarkdownFilename(for: note.title, usedLowercased: &usedNamesLowercased)
                let fileURL = directoryURL.appendingPathComponent(filename, isDirectory: false)

                // 处理图片附件（有本地图片写到 assets/ 并相对引用；导不出的如实写原因）
                var assetLines: [String] = []
                let sortedAssets = (note.assets ?? []).sorted { a, b in
                    if a.assetKind != b.assetKind {
                        return a.assetKind == .cover
                    }
                    return a.sourceURL < b.sourceURL
                }

                if !sortedAssets.isEmpty {
                    let shortID = String(note.id.uuidString.prefix(8)).lowercased()
                    for (idx, asset) in sortedAssets.enumerated() {
                        let ordinal = idx + 1
                        let kindLabel = asset.assetKind.rawValue
                        if let data = asset.data, !data.isEmpty {
                            let ext = imageExtension(for: data, sourceURL: asset.sourceURL)
                            let assetFileName = "\(shortID)-\(ordinal).\(ext)"
                            let assetURL = assetsDirectory.appendingPathComponent(assetFileName, isDirectory: false)
                            do {
                                if !assetsDirCreated {
                                    try fm.createDirectory(at: assetsDirectory, withIntermediateDirectories: true)
                                    assetsDirCreated = true
                                }
                                try data.write(to: assetURL, options: .atomic)
                                exportedAssets += 1
                                assetLines.append("![\(kindLabel) \(ordinal)](assets/\(assetFileName))")
                            } catch {
                                let reason = "本地图片写入失败：\(error.localizedDescription)"
                                unexportedAssets.append(MarkdownAssetNotice(noteTitle: noteTitle, reason: reason))
                                let sourceSuffix = asset.sourceURL.isEmpty ? "" : "（原链接：\(asset.sourceURL)）"
                                assetLines.append("- [未导出附件] \(kindLabel) \(ordinal)：\(reason)\(sourceSuffix)")
                            }
                        } else {
                            let reason = asset.byteCount > NoteAssetStore.maxBytesPerNote
                                ? "超出单条笔记 20MB 本地附件上限，未保存本地图片数据"
                                : "仅保存了远程图片链接，本地无图片数据可导出"
                            unexportedAssets.append(MarkdownAssetNotice(noteTitle: noteTitle, reason: reason))
                            let sourceSuffix = asset.sourceURL.isEmpty ? "" : "（原链接：\(asset.sourceURL)）"
                            assetLines.append("- [未导出附件] \(kindLabel) \(ordinal)：\(reason)\(sourceSuffix)")
                        }
                    }
                }

                let document = standaloneMarkdownDocument(note: note, assetLines: assetLines)
                try Data(document.utf8).write(to: fileURL, options: .atomic)
                succeeded += 1
            } catch {
                failures.append(MarkdownExportFailure(
                    id: note.id,
                    title: noteTitle,
                    reason: error.localizedDescription
                ))
            }
        }

        return MarkdownFolderExportReport(
            directoryURL: directoryURL,
            totalAttempted: activeNotes.count,
            succeededCount: succeeded,
            exportedAssetCount: exportedAssets,
            failures: failures,
            unexportedAssets: unexportedAssets
        )
    }

    /// 拼装单篇导出文档：YAML frontmatter + `\n\n` + 逐字节原样 `note.body`（+ 可选尾部附件引用区）。
    static func standaloneMarkdownDocument(note: Note, assetLines: [String] = []) -> String {
        var output = yamlFrontmatter(for: note) + "\n\n" + note.body
        if !assetLines.isEmpty {
            output += "\n\n## 图片附件\n\n" + assetLines.joined(separator: "\n\n")
        }
        return output
    }

    /// 生成标准 YAML frontmatter（标题、日期、分类、标签、来源链接）。
    static func yamlFrontmatter(for note: Note) -> String {
        let categoryName = note.category?.name ?? "未分类"
        var lines: [String] = [
            "---",
            "title: \(yamlQuoted(note.title))",
            "date: \(yamlQuoted(note.createdAt.ISO8601Format()))",
            "category: \(yamlQuoted(categoryName))"
        ]
        if note.tags.isEmpty {
            lines.append("tags: []")
        } else {
            lines.append("tags:")
            for tag in note.tags {
                lines.append("  - \(yamlQuoted(tag))")
            }
        }
        lines.append("source: \(yamlQuoted(note.sourceURL))")
        lines.append("---")
        return lines.joined(separator: "\n")
    }

    /// 净化笔记标题作为跨平台安全文件名主干（去除非法路径字符、控制符、首尾点号，限制 UTF-8 字节长度）。
    static func sanitizedFilenameStem(for rawTitle: String, maxUTF8Bytes: Int = 180) -> String {
        let illegal = CharacterSet(charactersIn: "/\\:*?\"<>|")
            .union(.controlCharacters)
            .union(.newlines)
        var cleaned = rawTitle.unicodeScalars.map { scalar in
            illegal.contains(scalar) ? " " : String(scalar)
        }.joined()
        cleaned = cleaned
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))

        if cleaned.isEmpty {
            return "未命名笔记"
        }

        // 按 UTF-8 字节安全截断（确保加上 " (999).md" 仍远低于 APFS/HFS+ 255 字节上限）
        var result = ""
        var bytes = 0
        for ch in cleaned {
            let chBytes = String(ch).utf8.count
            if bytes + chBytes > maxUTF8Bytes { break }
            result.append(ch)
            bytes += chBytes
        }
        result = result.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        return result.isEmpty ? "未命名笔记" : result
    }

    private static func uniqueMarkdownFilename(for rawTitle: String, usedLowercased: inout Set<String>) -> String {
        let stem = sanitizedFilenameStem(for: rawTitle)
        let baseCandidate = "\(stem).md"
        if usedLowercased.insert(baseCandidate.lowercased()).inserted {
            return baseCandidate
        }
        var suffix = 2
        while true {
            let candidate = "\(stem) (\(suffix)).md"
            if usedLowercased.insert(candidate.lowercased()).inserted {
                return candidate
            }
            suffix += 1
        }
    }

    private static func yamlQuoted(_ value: String) -> String {
        var escaped = ""
        escaped.reserveCapacity(value.count + 2)
        escaped.append("\"")
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\\": escaped.append("\\\\")
            case "\"": escaped.append("\\\"")
            case "\n": escaped.append("\\n")
            case "\r": escaped.append("\\r")
            case "\t": escaped.append("\\t")
            default: escaped.unicodeScalars.append(scalar)
            }
        }
        escaped.append("\"")
        return escaped
    }

    private static func imageExtension(for data: Data, sourceURL: String) -> String {
        let bytes = Array(data.prefix(12))
        if bytes.count >= 8,
           bytes[0] == 0x89, bytes[1] == 0x50, bytes[2] == 0x4E, bytes[3] == 0x47 {
            return "png"
        }
        if bytes.count >= 3,
           bytes[0] == 0xFF, bytes[1] == 0xD8, bytes[2] == 0xFF {
            return "jpg"
        }
        if bytes.count >= 6,
           bytes[0] == 0x47, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x38 {
            return "gif"
        }
        if bytes.count >= 12,
           bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46,
           bytes[8] == 0x57, bytes[9] == 0x45, bytes[10] == 0x42, bytes[11] == 0x50 {
            return "webp"
        }
        if bytes.count >= 12,
           bytes[4] == 0x66, bytes[5] == 0x74, bytes[6] == 0x79, bytes[7] == 0x70 {
            let brand = String(bytes: bytes[8..<12], encoding: .ascii)?.lowercased() ?? ""
            if brand.contains("avif") { return "avif" }
            if brand.contains("heic") || brand.contains("heix") || brand.contains("mif1") { return "heic" }
        }
        if let url = URL(string: sourceURL) {
            let ext = url.pathExtension.lowercased()
            if ["jpg", "jpeg", "png", "webp", "gif", "heic", "heif", "avif", "bmp", "tiff", "tif"].contains(ext) {
                return ext == "jpeg" ? "jpg" : ext
            }
        }
        return "jpg"
    }

    private static func displayTitle(for note: Note) -> String {
        let trimmed = note.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "未命名笔记" : trimmed
    }

    private static func markdownText(note: Note) -> String {
        """
        # \(note.title)

        \(note.body)

        来源：\(note.sourceURL)
        来源名称：\(note.sourceName)
        作者：\(note.author)
        分类：\(note.category?.name ?? "未分类")
        标签：\(note.tags.joined(separator: ", "))
        导入状态：\(note.importStatus)
        收藏：\(note.favorite ? "是" : "否")
        置顶：\(note.pinned ? "是" : "否")
        创建：\(note.createdAt.ISO8601Format())
        更新：\(note.updatedAt.ISO8601Format())

        ## 摘要
        \(note.summary)

        ## 要点
        \(note.keyPoints.map { "- " + $0 }.joined(separator: "\n"))

        ## 为什么保存
        \(note.reason)
        """
    }

    private static func write(_ data: Data, extension suffix: String) throws -> URL {
        let directory = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask,
                                                    appropriateFor: nil, create: true)
        let url = directory.appendingPathComponent("KnowledgeApp-\(UUID().uuidString).\(suffix)")
        try data.write(to: url, options: .withoutOverwriting)
        return url
    }
}
