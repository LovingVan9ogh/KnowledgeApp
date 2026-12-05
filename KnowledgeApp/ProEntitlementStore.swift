import Foundation
import Observation
import StoreKit

/// Pro 会员权益状态（复用现有 StoreKit 2 `Transaction.currentEntitlements`，不另起付费机制）。
/// 免费版默认 `isPro == false`；退订或权益失效后仅拦截新增文档导入，绝不删除已导入的笔记。
@MainActor
@Observable
final class ProEntitlementStore {
    static let shared = ProEntitlementStore()

    static let monthlyProductID = "com.xingjie.knowledgeapp.pro.monthly"
    static let lifetimeProductID = "com.xingjie.knowledgeapp.pro.lifetime"
    static let proProductIDs: Set<String> = [monthlyProductID, lifetimeProductID]

    #if DEBUG
    static let debugOverrideKey = "pro.debugPreviewOverride"
    #endif

    private(set) var activeEntitlementIDs: Set<String> = []
    private(set) var isRefreshing: Bool = false

    #if DEBUG
    /// 仅 Debug 本地构建可用的会员身份模拟开关（默认 false = 免费版），
    /// 用于在无付费开发者签名环境下验收「免费 → 会员 → 退订」完整链路；
    /// Release 构建完全剔除，仅信任 StoreKit 2 验签权益。
    var debugPreviewOverride: Bool = false {
        didSet {
            defaults.set(debugPreviewOverride, forKey: Self.debugOverrideKey)
        }
    }
    #endif

    private let defaults: UserDefaults
    private var updatesTask: Task<Void, Never>?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        #if DEBUG
        self.debugPreviewOverride = defaults.bool(forKey: Self.debugOverrideKey)
        #endif
    }

    /// 当前是否拥有有效 Pro 会员权益（月度订阅 ¥9.9/月 或 终身买断 ¥199）。
    var isPro: Bool {
        if !activeEntitlementIDs.isDisjoint(with: Self.proProductIDs) {
            return true
        }
        #if DEBUG
        if debugPreviewOverride {
            return true
        }
        #endif
        return false
    }

    /// 是否由 StoreKit 2 真实已验签权益激活（不含 Debug 模拟）。
    var isStoreKitVerifiedPro: Bool {
        !activeEntitlementIDs.isDisjoint(with: Self.proProductIDs)
    }

    /// 启动后监听 StoreKit 2 权益更新并做一次只读查询（绝不发起扣费）。
    func startObserving() {
        guard updatesTask == nil else { return }
        updatesTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.refresh(syncAppStore: false)
            for await update in Transaction.updates {
                if case .verified(let transaction) = update {
                    await transaction.finish()
                }
                await self.refresh(syncAppStore: false)
            }
        }
    }

    /// 只读刷新 StoreKit 2 当前有效权益（绝不触发购买扣费）。
    @discardableResult
    func refresh(syncAppStore: Bool = false) async -> Set<String> {
        isRefreshing = true
        defer { isRefreshing = false }
        if syncAppStore {
            try? await AppStore.sync()
        }
        var owned: Set<String> = []
        for await verification in Transaction.currentEntitlements {
            if case .verified(let tx) = verification,
               tx.revocationDate == nil,
               Self.proProductIDs.contains(tx.productID) {
                owned.insert(tx.productID)
            }
        }
        activeEntitlementIDs = owned
        return owned
    }

    /// 供权益页或自动化测试同步已验签的 StoreKit 2 产品 ID 集合（绝不动用户数据）。
    func applyVerifiedEntitlements(_ productIDs: Set<String>) {
        activeEntitlementIDs = productIDs.intersection(Self.proProductIDs)
    }
}
