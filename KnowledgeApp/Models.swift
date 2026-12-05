import Foundation
import SwiftData

@Model
final class Note {
    var id: UUID = UUID()
    var title: String = ""
    var body: String = ""
    var sourceURL: String = ""
    var sourceName: String = ""
    var author: String = ""
    var category: Category?
    @Relationship(inverse: \NoteLink.first) var firstLinks: [NoteLink]? = nil
    @Relationship(inverse: \NoteLink.second) var secondLinks: [NoteLink]? = nil
    var tags: [String] = []
    // 三份标签名单（2026-11-16 周衡定）：autoTags 是整理算出来的，
    // userTags 是用户自己加的，suppressedAutoTags 是用户删掉的自动标签；
    // 展示和搜索用的 tags 由它们合成。
    var autoTags: [String] = []
    var userTags: [String] = []
    var suppressedAutoTags: [String] = []
    // 用户手动挪过分类的标记：提议引擎只移动没被手动分过类的笔记。
    var manuallyClassified: Bool = false
    var reason: String = ""
    var favorite: Bool = false
    var pinned: Bool = false
    // 垃圾桶（2026-11-18 第六轮）：删笔记先进垃圾桶，不直接删。
    // isTrashed + trashedAt 入库时间，启动时按保留天数自动彻底删除。
    var isTrashed: Bool = false
    var trashedAt: Date? = nil
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    var summary: String = ""
    var keyPoints: [String] = []
    var importStatus: String = ImportStatus.titleOnly.rawValue
    var sourceKind: String = NoteSourceKind.webpage.rawValue
    var bodyTruncated: Bool = false
    var snapshotRemark: String = ""
    /// 整理来源（2026-12-02 阶段 1）：记录真实整理引擎（"on-device" / "api:<model>" / "local" / "" 存量旧笔记）。
    var organizationSource: String = ""
    @Relationship(deleteRule: .cascade, inverse: \NoteAsset.note) var assets: [NoteAsset]? = nil

    init(title: String, sourceURL: String, category: Category?, status: ImportStatus) {
        self.title = title
        self.sourceURL = sourceURL
        self.category = category
        self.importStatus = status.rawValue
    }

    /// 展示与搜索用的 tags 由三份名单合成：用户加的 + 自动标签里没被屏蔽的。
    func refreshTags() {
        var seen = Set<String>()
        var merged: [String] = []
        for tag in userTags + autoTags.filter({ !suppressedAutoTags.contains($0) }) {
            if seen.insert(tag).inserted { merged.append(tag) }
        }
        tags = merged
    }

    var noteSourceKind: NoteSourceKind {
        NoteSourceKind(rawValue: sourceKind) ?? .webpage
    }

    var organizationProvenance: OrganizationProvenance {
        OrganizationProvenance(rawValue: organizationSource)
    }

    var previewAsset: NoteAsset? {
        let items = assets ?? []
        return items.first(where: { $0.assetKind == .cover && $0.isStoredLocally })
            ?? items.first(where: { $0.assetKind == .image && $0.isStoredLocally })
    }
}

enum ImportStatus: String {
    case fullText = "全文"
    case titleOnly = "仅标题"
    case failed = "失败"
}

/// 笔记整理来源：区分 Apple 本机模型、自带 API（含具体模型名）与本地规则（LOCAL）。
enum OrganizationProvenance: Equatable, Sendable {
    case onDevice
    case api(model: String)
    case local
    case unknown

    init(rawValue: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "on-device" {
            self = .onDevice
        } else if trimmed == "local" {
            self = .local
        } else if trimmed.hasPrefix("api:") {
            let model = String(trimmed.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines)
            self = .api(model: model)
        } else if trimmed == "api" {
            self = .api(model: "")
        } else {
            self = .unknown
        }
    }

    var rawValue: String {
        switch self {
        case .onDevice: return "on-device"
        case .api(let model):
            let cleaned = model.trimmingCharacters(in: .whitespacesAndNewlines)
            return cleaned.isEmpty ? "api:" : "api:\(cleaned)"
        case .local: return "local"
        case .unknown: return ""
        }
    }

    /// 详情页与提炼舱展示的完整来源标签。
    var displayLabel: String {
        switch self {
        case .onDevice: return "本机模型"
        case .api(let model): return model.isEmpty ? "API" : "API·\(model)"
        case .local: return "本地规则 (LOCAL)"
        case .unknown: return ""
        }
    }

    /// 等宽徽章文案。
    var monoBadge: String {
        switch self {
        case .onDevice: return "ON-DEVICE"
        case .api(let model): return model.isEmpty ? "API" : "API·\(model)"
        case .local: return "LOCAL"
        case .unknown: return ""
        }
    }

    var isAPI: Bool {
        if case .api = self { return true }
        return false
    }
}

enum NoteSourceKind: String, Codable, Sendable {
    case webpage = "网页"
    case weibo = "微博"
    case video = "视频"
    case loginWall = "登录墙"
    case document = "文档"
}

enum NoteAssetKind: String, Codable, Sendable {
    case image = "配图"
    case cover = "封面"
    case document = "文档"
}

@Model
final class NoteAsset {
    var sourceURL: String = ""
    var kind: String = NoteAssetKind.image.rawValue
    var byteCount: Int = 0
    @Attribute(.externalStorage) var data: Data?
    var note: Note?

    init(sourceURL: String, kind: NoteAssetKind, byteCount: Int, data: Data?) {
        self.sourceURL = sourceURL
        self.kind = kind.rawValue
        self.byteCount = byteCount
        self.data = data
    }

    var isStoredLocally: Bool { data != nil }
    var assetKind: NoteAssetKind { NoteAssetKind(rawValue: kind) ?? .image }
}

@Model
final class Category {
    var name: String = "未分类"
    /// V2 恢复的 11 个固定标准分类（「未分类」锁定不可删、不可改名；空分类正常保留显示）。
    static let standardNames = [
        "AI 与科技", "社交媒体与视频", "娱乐", "生活", "创作",
        "灵感", "新闻与时事", "工作", "学习", "其他", "未分类"
    ]
    static let seedNames = standardNames
    /// 标签去噪：不把分类名当标签。
    static let tagStopNames = standardNames
    @Relationship(inverse: \Note.category) var notes: [Note]? = nil
    var isLocked: Bool { name == "未分类" }

    init(name: String) { self.name = name }

    /// 侧栏 / 分类选择器 / iOS 分类芯片里出现的分类名：
    /// 固定列出 11 个标准分类（空分类正常显示，未分类锁定），
    /// 若仍有非标准分类存在在库笔记，追加在末尾以免隐藏任何笔记。
    static func usedNames(notes: [Note]) -> [String] {
        let standardSet = Set(standardNames)
        var extraCounts: [String: Int] = [:]
        // 垃圾桶里的笔记不计入任何分类（2026-11-18 第六轮）。
        for note in notes where !note.isTrashed {
            if let name = note.category?.name, !standardSet.contains(name) {
                extraCounts[name, default: 0] += 1
            }
        }
        let extras = extraCounts.keys.sorted {
            let a = extraCounts[$0] ?? 0, b = extraCounts[$1] ?? 0
            if a != b { return a > b }
            return $0.localizedCompare($1) == .orderedAscending
        }
        return standardNames + extras
    }
}

@Model
final class NoteLink {
    // A single edge is traversable in either direction; endpoints are optional
    // so deleting a note can nullify its references without deleting another note.
    // 约定：first 为发起/提及笔记，second 为目标笔记；反向链接在 second 上展示 first 与 contextSnippet。
    var first: Note?
    var second: Note?
    var contextSnippet: String = ""
    var createdAt: Date = Date()

    init(first: Note, second: Note, contextSnippet: String = "", createdAt: Date = Date()) {
        self.first = first
        self.second = second
        self.contextSnippet = contextSnippet
        self.createdAt = createdAt
    }

    func otherNote(relativeTo note: Note) -> Note? {
        if first?.id == note.id { return second }
        if second?.id == note.id { return first }
        return nil
    }
}

/// 垃圾桶（2026-11-18 第六轮，用户亲定）：
/// 删笔记先进垃圾桶，不直接删；默认 90 天后自动彻底删除，
/// 天数用户在设置里自己选（7 / 30 / 90 / 180 天，或 0 = 永不自动删除）。
enum TrashService {
    static let retentionKey = "trash.retentionDays"
    static let defaultRetentionDays = 90
    static let retentionOptions = [7, 30, 90, 180, 0]

    static var retentionDays: Int {
        UserDefaults.standard.object(forKey: retentionKey) as? Int ?? defaultRetentionDays
    }

    /// 设置里显示的保留期文案。
    static var retentionText: String {
        retentionDays == 0 ? "永不自动删除" : "\(retentionDays) 天后自动彻底删除"
    }

    /// 移到垃圾桶：分类保留不动，恢复时回原分类。
    static func trash(_ note: Note) {
        note.isTrashed = true
        note.trashedAt = Date()
    }

    static func restore(_ note: Note) {
        note.isTrashed = false
        note.trashedAt = nil
    }

    /// 启动时清掉过期的垃圾桶笔记，返回彻底删除的条数。
    /// trashedAt 为空的旧数据先补时间、不直接删（防误删）。
    @discardableResult
    static func purgeExpired(notes: [Note], context: ModelContext) -> Int {
        let days = retentionDays
        var removed = 0
        var healed = false
        for note in notes where note.isTrashed {
            guard let trashedAt = note.trashedAt else {
                note.trashedAt = Date()
                healed = true
                continue
            }
            if days > 0, trashedAt < Date().addingTimeInterval(-TimeInterval(days * 86400)) {
                context.delete(note)
                removed += 1
            }
        }
        if removed > 0 || healed {
            try? context.save()
        }
        return removed
    }
}
