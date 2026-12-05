import Foundation
import SwiftData
import SwiftUI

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
            for tag in note.tags { groups[tag, default: []].append(note) }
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
struct SuggestionBannerView: View {
    let suggestion: CategorySuggestion
    let onConfirm: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(suggestionText)
                .font(.callout)
                .lineLimit(2)
            Spacer()
            Button("确认", action: onConfirm)
                .buttonStyle(.bordered)
            Button("关掉", action: onDismiss)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }

    private var suggestionText: String {
        if suggestion.isNewCategory {
            return "未分类里有 \(suggestion.noteCount) 条关于「\(suggestion.theme)」的内容，建议新建分类「\(suggestion.targetCategoryName)」。"
        }
        return "未分类里有 \(suggestion.noteCount) 条关于「\(suggestion.theme)」的内容，建议归入「\(suggestion.targetCategoryName)」。"
    }
}
