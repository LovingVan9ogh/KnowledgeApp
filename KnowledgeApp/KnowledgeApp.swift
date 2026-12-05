import SwiftUI
import SwiftData

@main
struct KnowledgeApp: App {
    private let container: ModelContainer
    private let capture: CaptureController
    private let theme: ThemeStore

    init() {
        CaptureSettings.registerDefaults()
        AppTheme.registerDefaults()
        // 2026-11-23 Notion 式改版：右栏默认收起；已存过旧值 true 的一次性改成 false。
        if !UserDefaults.standard.bool(forKey: "detail.railMigrated20261123") {
            UserDefaults.standard.set(false, forKey: "detail.showRail")
            UserDefaults.standard.set(true, forKey: "detail.railMigrated20261123")
        }
        let opened: ModelContainer
        do {
            let schema = Schema([Note.self, Category.self, NoteLink.self, NoteAsset.self])
            opened = try Self.openStore(schema: schema)
            let context = opened.mainContext

            // V2（2026-12-01）：恢复 11 个固定标准分类（「未分类」锁定，空分类正常保留不删）。
            let existingCategories = try context.fetch(FetchDescriptor<Category>())
            var categoryByName: [String: Category] = [:]
            for category in existingCategories where categoryByName[category.name] == nil {
                categoryByName[category.name] = category
            }
            var inserted = false
            for name in Category.seedNames where categoryByName[name] == nil {
                let created = Category(name: name)
                context.insert(created)
                categoryByName[name] = created
                inserted = true
            }

            let notes = try context.fetch(FetchDescriptor<Note>())

            // 一次性幂等分类迁移（2026-12-01）：按确认映射表将旧分类归入 11 固定分类，
            // 仅删 0 条笔记的废弃分类（如 量子、测试、迁移后的 which），确保库中总笔记数严格不变。
            let v2MigrationKey = "migration.v2FixedCategories20261201"
            if !UserDefaults.standard.bool(forKey: v2MigrationKey) {
                let beforeCount = notes.count
                let migrationMap: [String: String] = [
                    "AI 与科技": "AI 与科技",
                    "社交媒体与视频": "社交媒体与视频",
                    "娱乐": "娱乐",
                    "新闻与时事": "新闻与时事",
                    "学习": "学习",
                    "which": "其他",
                    "未分类": "未分类"
                ]
                for note in notes {
                    let currentName = note.category?.name ?? "未分类"
                    if let mappedName = migrationMap[currentName],
                       let target = categoryByName[mappedName] {
                        if note.category !== target {
                            note.category = target
                            inserted = true
                        }
                    } else if note.category == nil, let fallback = categoryByName["未分类"] {
                        note.category = fallback
                        inserted = true
                    }
                }
                LocalOrganizer.migrateCategoryOverride(from: "which", to: "其他")

                let standardSet = Set(Category.standardNames)
                let referencedIDs = Set(notes.compactMap { $0.category?.persistentModelID })
                for category in existingCategories {
                    let isObsolete = !standardSet.contains(category.name)
                    let isDuplicateStandard = standardSet.contains(category.name) && categoryByName[category.name] !== category
                    if (isObsolete || isDuplicateStandard) && !referencedIDs.contains(category.persistentModelID) {
                        context.delete(category)
                        inserted = true
                    }
                }
                assert(notes.count == beforeCount, "V2 分类迁移不得改变笔记总数")
                if inserted {
                    try context.save()
                    inserted = false
                }
                UserDefaults.standard.set(true, forKey: v2MigrationKey)
            }

            // 垃圾桶过期清理（2026-11-18 第六轮）：启动时清掉超过保留期的垃圾桶笔记。
            if TrashService.purgeExpired(notes: notes, context: context) > 0 {
                inserted = true
            }
            // 旧标签首次迁移进 autoTags（2026-11-16 三份名单）：
            // 三份新名单都还是空的、且 tags 里有旧标签时，把旧标签迁进 autoTags。
            for note in notes where note.autoTags.isEmpty && note.userTags.isEmpty
                && note.suppressedAutoTags.isEmpty && !note.tags.isEmpty {
                note.autoTags = note.tags
                note.refreshTags()
                inserted = true
            }
            // 存量去噪（2026-11-16）：旧标签里混进来的虚词（his / he / da 等）
            // 和网址残片从 autoTags 里清掉，展示用的 tags 随之更新。
            // 每次启动都跑一遍，清干净后就是空操作。
            // 2026-11-17：先归一化再去噪（beethoven's → beethoven；which / had 这类
            // 补进停用词表后，存量里的也随启动清理掉）。
            for note in notes {
                let cleaned = OrganizationService.normalize(
                    note.autoTags.map { LocalOrganizer.normalizedTag($0) }
                ).filter { !OrganizationService.isNoiseTag($0) }
                if cleaned != note.autoTags {
                    note.autoTags = cleaned
                    note.refreshTags()
                    inserted = true
                }
            }
            if inserted { try context.save() }
        } catch {
            // Never replace a failed persistent store with an empty store.
            fatalError("无法打开本地资料库：\(error)")
        }
        container = opened
        capture = CaptureController(container: opened)
        theme = ThemeStore()
    }

    private static func openStore(schema: Schema) throws -> ModelContainer {
        // Preserve M1's default store URL. Both configurations open that same file.
        let local = ModelConfiguration(schema: schema, cloudKitDatabase: .none)
        #if CLOUDKIT_SYNC
        let cloud = ModelConfiguration(schema: schema, url: local.url,
                                       cloudKitDatabase: .private("iCloud.com.xingjie.knowledgeapp"))
        do {
            let container = try ModelContainer(for: schema, configurations: [cloud])
            StorageStatus.message = "已启用 iCloud 同步；同步需要已登录 iCloud 且容器配置有效。"
            return container
        } catch {
            StorageStatus.message = "iCloud 存储初始化失败，使用原本的本地资料库：\(error.localizedDescription)"
            return try ModelContainer(for: schema, configurations: [local])
        }
        #else
        StorageStatus.message = "本地存储。启用 iCloud 需要付费开发者团队，并选择 CloudKit 构建配置。"
        return try ModelContainer(for: schema, configurations: [local])
        #endif
    }

    var body: some Scene {
        WindowGroup {
            ThemeRootContainer(theme: theme) {
                #if os(iOS)
                IOSRootView()
                    .environment(capture)
                    .focusedSceneValue(\.captureController, capture)
                    .frame(minWidth: 320, minHeight: 480)
                #else
                LibraryView()
                    .environment(capture)
                    .focusedSceneValue(\.captureController, capture)
                    .frame(minWidth: 320, minHeight: 480)
                #endif
            }
        }
        .modelContainer(container)
        #if os(macOS)
        .commands { CaptureCommands() }
        #endif
        #if os(macOS)
        Settings {
            ThemeRootContainer(theme: theme) {
                SettingsView()
                    .frame(width: 520, height: 600)
                    .modelContainer(container)
            }
        }
        #endif
    }
}

private struct ThemeRootContainer<Content: View>: View {
    let theme: ThemeStore
    @Environment(\.colorScheme) private var colorScheme
    @ViewBuilder let content: () -> Content

    var body: some View {
        #if os(macOS)
        // macOS 纯走 NSApp.appearance（见 ThemeStore.applyMacAppearance），
        // 不加 .preferredColorScheme，避免切回「跟随系统」(nil) 时被 SwiftUI 钉死在旧外观。
        content()
            .environment(theme)
            .tint(theme.accentColor(for: colorScheme))
            .onAppear { theme.applyMacAppearance() }
            .onChange(of: theme.appearanceMode) { _, _ in theme.applyMacAppearance() }
            .task { ProEntitlementStore.shared.startObserving() }
        #else
        content()
            .environment(theme)
            .preferredColorScheme(theme.appearanceMode.preferredColorScheme)
            .tint(theme.accentColor(for: colorScheme))
            .task { ProEntitlementStore.shared.startObserving() }
        #endif
    }
}

enum StorageStatus {
    static var message = "本地存储。"
}
