import Foundation
import Observation

enum AIProvider: String, CaseIterable, Identifiable {
    case openAI, claude, deepSeek, qwen, kimi, custom
    var id: String { rawValue }
    var name: String {
        switch self {
        case .openAI: return "OpenAI"
        case .claude: return "Claude"
        case .deepSeek: return "DeepSeek"
        case .qwen: return "Qwen"
        case .kimi: return "Kimi"
        case .custom: return "自定义"
        }
    }
    var baseURL: String {
        switch self {
        case .openAI: return "https://api.openai.com/v1"
        case .claude: return "https://api.anthropic.com/v1"
        case .deepSeek: return "https://api.deepseek.com/v1"
        case .qwen: return "https://dashscope.aliyuncs.com/compatible-mode/v1"
        case .kimi: return "https://api.moonshot.cn/v1"
        case .custom: return ""
        }
    }
    var model: String {
        switch self {
        case .openAI: return "gpt-4o-mini"
        case .claude: return "claude-3-5-haiku-latest"
        case .deepSeek: return "deepseek-flash"
        case .qwen: return "qwen-plus"
        case .kimi: return "moonshot-v1-8k"
        case .custom: return ""
        }
    }

    /// 第一档支持公开只读余额接口的服务商（DeepSeek 与 Kimi）。
    var supportsLiveBalanceAPI: Bool {
        self == .deepSeek || self == .kimi
    }

    /// 查不到余额时供用户前往查看的官方控制台地址。
    var billingConsoleURL: URL? {
        switch self {
        case .deepSeek: return URL(string: "https://platform.deepseek.com/usage")
        case .kimi: return URL(string: "https://platform.moonshot.cn/console/account")
        case .openAI: return URL(string: "https://platform.openai.com/settings/organization/billing/overview")
        case .claude: return URL(string: "https://console.anthropic.com/settings/billing")
        case .qwen: return URL(string: "https://bailian.console.aliyun.com/")
        case .custom: return nil
        }
    }
}

/// 单次 API 调用的真实 Token 用量记录（严禁保存 API Key 或笔记正文）。
struct APIUsageRecord: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let timestamp: Date
    let providerName: String
    let model: String
    let purpose: String
    let promptTokens: Int?
    let completionTokens: Int?
    let totalTokens: Int?

    init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        providerName: String,
        model: String,
        purpose: String,
        promptTokens: Int?,
        completionTokens: Int?,
        totalTokens: Int?
    ) {
        self.id = id
        self.timestamp = timestamp
        self.providerName = providerName
        self.model = model
        self.purpose = purpose
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
        if let totalTokens {
            self.totalTokens = totalTokens
        } else if let p = promptTokens, let c = completionTokens {
            self.totalTokens = p + c
        } else {
            self.totalTokens = nil
        }
    }

    var effectiveTotalTokens: Int? {
        if let totalTokens { return totalTokens }
        if let p = promptTokens, let c = completionTokens { return p + c }
        return nil
    }
}

/// 引擎舱 API 调用 Token 记录器（仅记录接口真实返回的 token，不编造价格）。
@MainActor
@Observable
final class APIUsageTracker {
    static let shared = APIUsageTracker()
    static let storageKey = "ai.usageRecords.v1"
    private static let maxStoredRecords = 20

    private(set) var records: [APIUsageRecord] = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        load()
    }

    private let defaults: UserDefaults

    var totalPromptTokens: Int {
        records.compactMap(\.promptTokens).reduce(0, +)
    }

    var totalCompletionTokens: Int {
        records.compactMap(\.completionTokens).reduce(0, +)
    }

    var totalTokens: Int {
        records.compactMap(\.effectiveTotalTokens).reduce(0, +)
    }

    /// 指定服务商的本地累计 token 消耗（供第二档手工套餐总量进度条使用，不估算金额）。
    func totalTokens(forProviderNamed name: String) -> Int {
        records
            .filter { $0.providerName.localizedCaseInsensitiveCompare(name) == .orderedSame }
            .compactMap(\.effectiveTotalTokens)
            .reduce(0, +)
    }

    var hasAnyTokenNumbers: Bool {
        records.contains { $0.promptTokens != nil || $0.completionTokens != nil || $0.totalTokens != nil }
    }

    func record(
        providerName: String,
        model: String,
        purpose: String,
        promptTokens: Int?,
        completionTokens: Int?,
        totalTokens: Int?
    ) -> APIUsageRecord {
        let entry = APIUsageRecord(
            providerName: providerName,
            model: model,
            purpose: purpose,
            promptTokens: promptTokens,
            completionTokens: completionTokens,
            totalTokens: totalTokens
        )
        records.insert(entry, at: 0)
        if records.count > Self.maxStoredRecords {
            records = Array(records.prefix(Self.maxStoredRecords))
        }
        save()
        return entry
    }

    func clear() {
        records.removeAll()
        defaults.removeObject(forKey: Self.storageKey)
    }

    private func load() {
        guard let data = defaults.data(forKey: Self.storageKey),
              let decoded = try? JSONDecoder().decode([APIUsageRecord].self, from: data) else {
            records = []
            return
        }
        records = decoded
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(records) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }
}

/// 测试连接结果（含耗时与脱敏说明，绝不包含 API Key）。
struct ConnectionTestResult: Sendable, Equatable {
    let success: Bool
    let elapsedSeconds: TimeInterval
    let detail: String
    let usage: APIUsageRecord?
}

/// 第一档服务商（DeepSeek / Kimi）只读余额查询快照（仅存金额与时间，绝不含 Key，绝不进笔记库）。
struct APIBalanceSnapshot: Codable, Equatable, Sendable {
    let providerID: String
    let currency: String
    let remainingAmount: Double
    let isAvailable: Bool
    let fetchedAt: Date

    var currencySymbol: String {
        switch currency.uppercased() {
        case "CNY", "RMB": return "¥"
        case "USD": return "$"
        default: return currency.isEmpty ? "¥" : "\(currency) "
        }
    }
}

/// 套餐 / API 余额进度条持久化存储（复用 UserDefaults，绝不写入笔记库与 Keychain）。
@MainActor
@Observable
final class APIBalanceStore {
    static let shared = APIBalanceStore()
    static let snapshotsKey = "ai.balance.snapshots.v1"
    static let baselinesKey = "ai.balance.baselines.v1"
    static let manualTotalsKey = "ai.balance.manualTotals.v1"

    private(set) var snapshots: [String: APIBalanceSnapshot] = [:]
    private(set) var baselineAmounts: [String: Double] = [:]
    private(set) var manualTotals: [String: Double] = [:]
    private(set) var isLoadingByProvider: [String: Bool] = [:]
    private(set) var lastRefreshFailedByProvider: [String: Bool] = [:]

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        load()
    }

    func snapshot(for provider: AIProvider) -> APIBalanceSnapshot? {
        snapshots[provider.id]
    }

    func isLoading(for provider: AIProvider) -> Bool {
        isLoadingByProvider[provider.id] == true
    }

    func didLastRefreshFail(for provider: AIProvider) -> Bool {
        lastRefreshFailedByProvider[provider.id] == true
    }

    /// 第一档（DeepSeek / Kimi）进度条分母：优先用用户手填的充值总额，其次首次查到的余额基线。
    func denominatorAmount(for provider: AIProvider) -> Double? {
        if let manual = manualTotals[provider.id], manual > 0 {
            return manual
        }
        if let baseline = baselineAmounts[provider.id], baseline > 0 {
            return baseline
        }
        if let current = snapshots[provider.id]?.remainingAmount, current > 0 {
            return current
        }
        return nil
    }

    /// 第二档（OpenAI / Claude / Qwen / 自定义）用户手填的套餐 token 总量。
    func manualTokenTotal(for provider: AIProvider) -> Int? {
        guard let value = manualTotals[provider.id], value >= 1 else { return nil }
        return Int(value.rounded())
    }

    func manualTotalValue(for provider: AIProvider) -> Double? {
        guard let value = manualTotals[provider.id], value > 0 else { return nil }
        return value
    }

    func setManualTotal(_ value: Double?, for provider: AIProvider) {
        if let value, value > 0, value.isFinite {
            manualTotals[provider.id] = value
        } else {
            manualTotals.removeValue(forKey: provider.id)
        }
        save()
    }

    func recordFetchedSnapshot(_ snapshot: APIBalanceSnapshot) {
        snapshots[snapshot.providerID] = snapshot
        if snapshot.remainingAmount > 0 {
            let existing = baselineAmounts[snapshot.providerID] ?? 0
            if existing <= 0 || snapshot.remainingAmount > existing {
                baselineAmounts[snapshot.providerID] = snapshot.remainingAmount
            }
        }
        lastRefreshFailedByProvider[snapshot.providerID] = false
        save()
    }

    func clearCache(for provider: AIProvider) {
        snapshots.removeValue(forKey: provider.id)
        baselineAmounts.removeValue(forKey: provider.id)
        lastRefreshFailedByProvider.removeValue(forKey: provider.id)
        isLoadingByProvider.removeValue(forKey: provider.id)
        save()
    }

    /// 主动触发一次只读余额查询（仅第一档且有 Key 时发请求；失败静默保留上次数值并标注状态）。
    func refreshBalance(for provider: AIProvider, baseURL: String) async {
        guard provider.supportsLiveBalanceAPI else { return }
        guard isLoadingByProvider[provider.id] != true else { return }
        guard let key = try? KeychainHelper.read(provider: provider.id), !key.isEmpty else {
            return
        }

        let trimmedBase = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedBase = trimmedBase.isEmpty ? provider.baseURL : trimmedBase
        let client = APIClient(providerName: provider.name, baseURL: resolvedBase, model: provider.model, key: key)

        isLoadingByProvider[provider.id] = true
        defer { isLoadingByProvider[provider.id] = false }

        do {
            let fetched = try await client.fetchLiveBalance(for: provider)
            recordFetchedSnapshot(fetched)
        } catch {
            // 查失败时静默保留上次数值并标注失败状态，绝不编造数字、绝不暴露 Key。
            lastRefreshFailedByProvider[provider.id] = true
        }
    }

    private func load() {
        if let data = defaults.data(forKey: Self.snapshotsKey),
           let decoded = try? JSONDecoder().decode([String: APIBalanceSnapshot].self, from: data) {
            snapshots = decoded
        }
        if let data = defaults.data(forKey: Self.baselinesKey),
           let decoded = try? JSONDecoder().decode([String: Double].self, from: data) {
            baselineAmounts = decoded
        }
        if let data = defaults.data(forKey: Self.manualTotalsKey),
           let decoded = try? JSONDecoder().decode([String: Double].self, from: data) {
            manualTotals = decoded
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(snapshots) {
            defaults.set(data, forKey: Self.snapshotsKey)
        }
        if let data = try? JSONEncoder().encode(baselineAmounts) {
            defaults.set(data, forKey: Self.baselinesKey)
        }
        if let data = try? JSONEncoder().encode(manualTotals) {
            defaults.set(data, forKey: Self.manualTotalsKey)
        }
    }
}

struct APIClient {
    let providerName: String
    let baseURL: String
    let model: String
    private let key: String

    init(providerName: String = "", baseURL: String, model: String, key: String) {
        self.providerName = providerName
        self.baseURL = baseURL
        self.model = model
        self.key = key
    }

    private var isAnthropic: Bool {
        URLComponents(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines))?
            .host?.lowercased().contains("anthropic.com") == true
    }

    var isDeepSeek: Bool {
        if providerName == AIProvider.deepSeek.name { return true }
        return URLComponents(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines))?
            .host?.lowercased().contains("deepseek.com") == true
    }

    static var configured: APIClient? {
        configured(defaults: .standard)
    }

    static func configured(defaults: UserDefaults) -> APIClient? {
        let provider = AIProvider(rawValue: defaults.string(forKey: "ai.provider") ?? "") ?? .openAI
        guard let key = try? KeychainHelper.read(provider: provider.id), !key.isEmpty else { return nil }
        let storedURL = defaults.string(forKey: "ai.baseURL")?.trimmingCharacters(in: .whitespacesAndNewlines)
        let storedModel = defaults.string(forKey: "ai.model")?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedURL: String
        if let storedURL, !storedURL.isEmpty {
            resolvedURL = storedURL
        } else {
            resolvedURL = provider.baseURL
        }
        let resolvedModel: String
        if let storedModel, !storedModel.isEmpty {
            resolvedModel = storedModel
        } else {
            resolvedModel = provider.model
        }
        return APIClient(providerName: provider.name, baseURL: resolvedURL, model: resolvedModel, key: key)
    }

    /// 供「核实真假」专用：仅在用户已配置 DeepSeek Key 时返回客户端，
    /// 并强制使用支持内置联网工具（deepseek_web_search / deepseek_read_url）的 `deepseek-flash`。
    static func configuredDeepSeekForWebTools(defaults: UserDefaults = .standard) -> APIClient? {
        guard let key = try? KeychainHelper.read(provider: AIProvider.deepSeek.id), !key.isEmpty else {
            return nil
        }
        let selectedProvider = AIProvider(rawValue: defaults.string(forKey: "ai.provider") ?? "") ?? .openAI
        let resolvedURL: String
        if selectedProvider == .deepSeek,
           let storedURL = defaults.string(forKey: "ai.baseURL")?.trimmingCharacters(in: .whitespacesAndNewlines),
           !storedURL.isEmpty {
            resolvedURL = storedURL
        } else {
            resolvedURL = AIProvider.deepSeek.baseURL
        }
        return APIClient(
            providerName: AIProvider.deepSeek.name,
            baseURL: resolvedURL,
            model: AIProvider.deepSeek.model,
            key: key
        )
    }

    /// 切换服务商时统一同步默认 Base URL 与默认模型，确保与 UI 保持一致。
    @discardableResult
    static func applyProviderSwitch(
        to provider: AIProvider,
        defaults: UserDefaults = .standard
    ) -> (baseURL: String, model: String) {
        defaults.set(provider.rawValue, forKey: "ai.provider")
        defaults.set(provider.baseURL, forKey: "ai.baseURL")
        defaults.set(provider.model, forKey: "ai.model")
        return (provider.baseURL, provider.model)
    }

    // No redirects, persistent URL cache, or cookie storage for AI requests.
    private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var blocked = false

        var didBlockRedirect: Bool {
            lock.lock()
            defer { lock.unlock() }
            return blocked
        }

        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            lock.lock()
            blocked = true
            lock.unlock()
            completionHandler(nil)
        }
    }

    private func buildEndpointURL(path: String) throws -> URL {
        let trimmedBase = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBase.isEmpty else {
            throw ClientError.invalidConfiguration("Base URL 为空，请填写服务商接口地址")
        }
        guard var components = URLComponents(string: trimmedBase),
              ["https", "http"].contains(components.scheme?.lowercased() ?? ""),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else {
            throw ClientError.invalidConfiguration("Base URL 格式无效，请检查地址（需以 https:// 或 http:// 开头）")
        }
        components.path = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        components.path = "/" + ([components.path, path].filter { !$0.isEmpty }.joined(separator: "/"))
        guard let url = components.url else {
            throw ClientError.invalidConfiguration("无法拼出合法接口地址")
        }
        return url
    }

    private func request(path: String, body: Data? = nil, timeout: TimeInterval = 60) async throws -> Data {
        let url = try buildEndpointURL(path: path)
        return try await request(url: url, body: body, timeout: timeout)
    }

    private func request(url: URL, body: Data? = nil, timeout: TimeInterval = 60) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = body == nil ? "GET" : "POST"
        request.httpBody = body
        request.timeoutInterval = timeout
        if isAnthropic {
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        } else {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        let redirectGuard = NoRedirect()
        let session = URLSession(configuration: configuration, delegate: redirectGuard, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let urlError as URLError {
            if redirectGuard.didBlockRedirect {
                throw ClientError.redirectBlocked
            }
            switch urlError.code {
            case .timedOut:
                throw ClientError.timedOut(Int(timeout))
            case .notConnectedToInternet, .networkConnectionLost:
                throw ClientError.networkUnavailable("当前无网络连接")
            case .cannotFindHost, .dnsLookupFailed:
                throw ClientError.networkUnavailable("找不到服务器主机，请检查 Base URL")
            case .cannotConnectToHost:
                throw ClientError.networkUnavailable("无法连接到服务器")
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate:
                throw ClientError.networkUnavailable("HTTPS 证书校验失败")
            default:
                throw ClientError.networkUnavailable("网络请求异常（代码 \(urlError.code.rawValue)）")
            }
        } catch {
            if redirectGuard.didBlockRedirect {
                throw ClientError.redirectBlocked
            }
            throw ClientError.networkUnavailable("网络请求失败")
        }

        if redirectGuard.didBlockRedirect {
            throw ClientError.redirectBlocked
        }
        guard let http = response as? HTTPURLResponse else {
            throw ClientError.invalidResponse
        }
        if (300..<400).contains(http.statusCode) {
            throw ClientError.redirectBlocked
        }
        guard (200..<300).contains(http.statusCode) else {
            throw ClientError.httpStatus(http.statusCode)
        }
        return data
    }

    /// 第一档只读余额查询：
    /// - DeepSeek：`GET https://api.deepseek.com/user/balance`
    /// - Kimi：`GET https://api.moonshot.cn/v1/users/me/balance`（国际站 `api.moonshot.ai`）
    func fetchLiveBalance(for provider: AIProvider, timeout: TimeInterval = 15) async throws -> APIBalanceSnapshot {
        switch provider {
        case .deepSeek:
            let url = try buildDeepSeekBalanceURL()
            let data = try await request(url: url, body: nil, timeout: timeout)
            return try Self.parseDeepSeekBalance(data: data)
        case .kimi:
            let url = try buildEndpointURL(path: "users/me/balance")
            let isInternational = url.host?.lowercased().contains("moonshot.ai") == true
            let data = try await request(url: url, body: nil, timeout: timeout)
            return try Self.parseKimiBalance(data: data, isInternational: isInternational)
        default:
            throw ClientError.invalidConfiguration("该服务商不支持公开余额接口")
        }
    }

    private func buildDeepSeekBalanceURL() throws -> URL {
        let trimmedBase = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBase.isEmpty,
              var components = URLComponents(string: trimmedBase),
              ["https", "http"].contains(components.scheme?.lowercased() ?? ""),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else {
            throw ClientError.invalidConfiguration("Base URL 格式无效")
        }
        var path = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if path == "v1" {
            path = ""
        } else if path.hasSuffix("/v1") {
            path = String(path.dropLast(3))
        }
        components.path = "/" + ([path, "user/balance"].filter { !$0.isEmpty }.joined(separator: "/"))
        guard let url = components.url else {
            throw ClientError.invalidConfiguration("无法拼出 DeepSeek 余额接口地址")
        }
        return url
    }

    static func parseDeepSeekBalance(data: Data, fetchedAt: Date = Date()) throws -> APIBalanceSnapshot {
        struct DeepSeekBalanceResponse: Decodable {
            struct BalanceInfo: Decodable {
                let currency: String?
                let total_balance: String?
            }
            let is_available: Bool?
            let balance_infos: [BalanceInfo]?
        }
        let decoded: DeepSeekBalanceResponse
        do {
            decoded = try JSONDecoder().decode(DeepSeekBalanceResponse.self, from: data)
        } catch {
            throw ClientError.decodingFailed
        }
        let infos = decoded.balance_infos ?? []
        let preferred = infos.first(where: { ($0.currency ?? "").uppercased() == "CNY" }) ?? infos.first
        guard let info = preferred,
              let raw = info.total_balance?.trimmingCharacters(in: .whitespacesAndNewlines),
              let amount = Double(raw),
              amount.isFinite else {
            throw ClientError.invalidResponse
        }
        let currency = (info.currency ?? "CNY").trimmingCharacters(in: .whitespacesAndNewlines)
        return APIBalanceSnapshot(
            providerID: AIProvider.deepSeek.id,
            currency: currency.isEmpty ? "CNY" : currency.uppercased(),
            remainingAmount: max(0, amount),
            isAvailable: decoded.is_available ?? (amount > 0),
            fetchedAt: fetchedAt
        )
    }

    static func parseKimiBalance(
        data: Data,
        isInternational: Bool = false,
        fetchedAt: Date = Date()
    ) throws -> APIBalanceSnapshot {
        struct KimiBalanceResponse: Decodable {
            struct BalanceData: Decodable {
                let available_balance: Double?
                let voucher_balance: Double?
                let cash_balance: Double?
            }
            let code: Int?
            let status: Bool?
            let data: BalanceData?
        }
        let decoded: KimiBalanceResponse
        do {
            decoded = try JSONDecoder().decode(KimiBalanceResponse.self, from: data)
        } catch {
            throw ClientError.decodingFailed
        }
        if let status = decoded.status, !status {
            throw ClientError.invalidResponse
        }
        guard let available = decoded.data?.available_balance, available.isFinite else {
            throw ClientError.invalidResponse
        }
        return APIBalanceSnapshot(
            providerID: AIProvider.kimi.id,
            currency: isInternational ? "USD" : "CNY",
            remainingAmount: max(0, available),
            isAvailable: available > 0,
            fetchedAt: fetchedAt
        )
    }

    /// 最小鉴权连接测试：优先尝试 GET /models（0 token），若服务商不支持 /models（404/405/501）则回退一次 1-token 极小对话探测。
    func testConnection(timeout: TimeInterval = 15) async -> ConnectionTestResult {
        let start = Date()
        do {
            _ = try await request(path: "models", timeout: timeout)
            return ConnectionTestResult(
                success: true,
                elapsedSeconds: Date().timeIntervalSince(start),
                detail: "模型列表鉴权通过",
                usage: nil
            )
        } catch let error as ClientError {
            if case .httpStatus(let code) = error, [404, 405, 501].contains(code) {
                return await runMinimalChatProbe(start: start, timeout: timeout)
            }
            return ConnectionTestResult(
                success: false,
                elapsedSeconds: Date().timeIntervalSince(start),
                detail: Self.briefReason(for: error),
                usage: nil
            )
        } catch {
            return ConnectionTestResult(
                success: false,
                elapsedSeconds: Date().timeIntervalSince(start),
                detail: Self.briefReason(for: error),
                usage: nil
            )
        }
    }

    private func runMinimalChatProbe(start: Date, timeout: TimeInterval) async -> ConnectionTestResult {
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedModel.isEmpty else {
            return ConnectionTestResult(
                success: false,
                elapsedSeconds: Date().timeIntervalSince(start),
                detail: "服务商未开放 /models，且模型名为空，请填写模型名后再测试",
                usage: nil
            )
        }
        do {
            if isAnthropic {
                let body = try JSONSerialization.data(withJSONObject: [
                    "model": trimmedModel,
                    "max_tokens": 1,
                    "messages": [["role": "user", "content": "hi"]]
                ])
                let data = try await request(path: "messages", body: body, timeout: timeout)
                let envelope = try JSONDecoder().decode(AnthropicEnvelope.self, from: data)
                let usage = await recordUsage(
                    purpose: "测试连接",
                    promptTokens: envelope.usage?.input_tokens,
                    completionTokens: envelope.usage?.output_tokens,
                    totalTokens: nil
                )
                return ConnectionTestResult(
                    success: true,
                    elapsedSeconds: Date().timeIntervalSince(start),
                    detail: "最小对话鉴权通过",
                    usage: usage
                )
            } else {
                let body = try JSONSerialization.data(withJSONObject: [
                    "model": trimmedModel,
                    "max_tokens": 1,
                    "messages": [["role": "user", "content": "hi"]]
                ])
                let data = try await request(path: "chat/completions", body: body, timeout: timeout)
                let envelope = try JSONDecoder().decode(Completion.self, from: data)
                let usage = await recordUsage(
                    purpose: "测试连接",
                    promptTokens: envelope.usage?.prompt_tokens,
                    completionTokens: envelope.usage?.completion_tokens,
                    totalTokens: envelope.usage?.total_tokens
                )
                return ConnectionTestResult(
                    success: true,
                    elapsedSeconds: Date().timeIntervalSince(start),
                    detail: "最小对话鉴权通过",
                    usage: usage
                )
            }
        } catch {
            return ConnectionTestResult(
                success: false,
                elapsedSeconds: Date().timeIntervalSince(start),
                detail: Self.briefReason(for: error),
                usage: nil
            )
        }
    }

    func generate<T: Decodable>(
        instructions: String,
        prompt: String,
        shape: String,
        purpose: String = "整理",
        as type: T.Type
    ) async throws -> T {
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedModel.isEmpty else {
            throw ClientError.invalidConfiguration("模型名为空")
        }
        if isAnthropic {
            let body = try JSONSerialization.data(withJSONObject: [
                "model": trimmedModel,
                "max_tokens": 1024,
                "system": instructions + "\n只返回 JSON 对象，不要附加 markdown 代码块，字段格式：" + shape,
                "messages": [["role": "user", "content": prompt]]
            ])
            let data = try await request(path: "messages", body: body, timeout: 60)
            let envelope = try decodeJSON(AnthropicEnvelope.self, from: data)
            _ = await recordUsage(
                purpose: purpose,
                promptTokens: envelope.usage?.input_tokens,
                completionTokens: envelope.usage?.output_tokens,
                totalTokens: nil
            )
            guard let raw = envelope.content.first(where: { $0.type == "text" })?.text else {
                throw ClientError.invalidResponse
            }
            let cleaned = extractJSONObject(from: raw)
            return try decodeJSON(type, from: Data(cleaned.utf8))
        }
        let body = try JSONSerialization.data(withJSONObject: [
            "model": trimmedModel,
            "messages": [["role": "system", "content": instructions + "\n只返回 JSON 对象，字段格式：" + shape],
                         ["role": "user", "content": prompt]],
            "temperature": 0.2,
            "response_format": ["type": "json_object"]
        ])
        let data = try await request(path: "chat/completions", body: body, timeout: 60)
        let envelope = try decodeJSON(Completion.self, from: data)
        _ = await recordUsage(
            purpose: purpose,
            promptTokens: envelope.usage?.prompt_tokens,
            completionTokens: envelope.usage?.completion_tokens,
            totalTokens: envelope.usage?.total_tokens
        )
        guard let content = envelope.choices.first?.message.content else {
            throw ClientError.invalidResponse
        }
        let cleaned = extractJSONObject(from: content)
        return try decodeJSON(type, from: Data(cleaned.utf8))
    }

    struct WebToolCitation: Equatable, Sendable {
        let title: String?
        let url: String
        let citedText: String?
    }

    struct WebToolCompletionResult: Sendable {
        let content: String
        let citations: [WebToolCitation]
        let modelUsed: String
    }

    /// 调用 DeepSeek `deepseek-flash` 内置联网工具（`deepseek_web_search` 与可选 `deepseek_read_url`）。
    /// 注意：只有 `deepseek-flash` 支持内置联网工具，`deepseek-v4-pro` 不支持。
    func completeWithDeepSeekWebTools(
        systemPrompt: String,
        userPrompt: String,
        includeReadURL: Bool,
        purpose: String = "核实真假",
        timeout: TimeInterval = 90
    ) async throws -> WebToolCompletionResult {
        let effectiveModel = AIProvider.deepSeek.model
        var tools: [[String: Any]] = [
            ["type": "deepseek_web_search"]
        ]
        if includeReadURL {
            tools.append(["type": "deepseek_read_url"])
        }
        let payload: [String: Any] = [
            "model": effectiveModel,
            "tools": tools,
            "temperature": 0.1,
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": userPrompt]
            ]
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        let data = try await request(path: "chat/completions", body: body, timeout: timeout)
        let envelope = try decodeJSON(Completion.self, from: data)
        _ = await recordUsage(
            purpose: purpose,
            promptTokens: envelope.usage?.prompt_tokens,
            completionTokens: envelope.usage?.completion_tokens,
            totalTokens: envelope.usage?.total_tokens
        )
        guard let message = envelope.choices.first?.message,
              let content = message.content,
              !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ClientError.invalidResponse
        }
        let citations: [WebToolCitation] = (message.annotations ?? []).compactMap { ann in
            let resolvedURL = ann.url ?? ann.url_citation?.url
            guard let rawURL = resolvedURL?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawURL.isEmpty else { return nil }
            let resolvedTitle = ann.title ?? ann.url_citation?.title
            return WebToolCitation(title: resolvedTitle, url: rawURL, citedText: ann.cited_text)
        }
        return WebToolCompletionResult(
            content: content,
            citations: citations,
            modelUsed: effectiveModel
        )
    }

    private func decodeJSON<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw ClientError.decodingFailed
        }
    }

    private func recordUsage(
        purpose: String,
        promptTokens: Int?,
        completionTokens: Int?,
        totalTokens: Int?
    ) async -> APIUsageRecord {
        let pName = providerName.isEmpty ? (isAnthropic ? "Claude" : "API") : providerName
        let modelName = model.trimmingCharacters(in: .whitespacesAndNewlines)
        return await MainActor.run {
            APIUsageTracker.shared.record(
                providerName: pName,
                model: modelName.isEmpty ? pName : modelName,
                purpose: purpose,
                promptTokens: promptTokens,
                completionTokens: completionTokens,
                totalTokens: totalTokens
            )
        }
    }

    /// 对外统一脱敏错误说明（绝不泄露 Key 或原始响应体）。
    static func briefReason(for error: Error) -> String {
        if let clientError = error as? ClientError {
            return clientError.errorDescription ?? "API 请求失败"
        }
        if let urlError = error as? URLError {
            if urlError.code == .timedOut { return "请求超时" }
            if urlError.code == .notConnectedToInternet { return "当前无网络连接" }
            return "网络异常（\(urlError.code.rawValue)）"
        }
        return "服务商调用失败"
    }

    private func extractJSONObject(from text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = trimmed.firstIndex(of: "{"), let end = trimmed.lastIndex(of: "}"), start <= end {
            return String(trimmed[start...end])
        }
        return trimmed
    }

    private struct Completion: Decodable {
        struct Choice: Decodable {
            struct Annotation: Decodable {
                struct URLCitation: Decodable {
                    let url: String?
                    let title: String?
                }
                let type: String?
                let url: String?
                let title: String?
                let cited_text: String?
                let url_citation: URLCitation?
            }
            struct Message: Decodable {
                let content: String?
                let annotations: [Annotation]?
            }
            let message: Message
        }
        struct Usage: Decodable {
            let prompt_tokens: Int?
            let completion_tokens: Int?
            let total_tokens: Int?
        }
        let choices: [Choice]
        let usage: Usage?
    }

    private struct AnthropicEnvelope: Decodable {
        struct Block: Decodable {
            let type: String
            let text: String?
        }
        struct Usage: Decodable {
            let input_tokens: Int?
            let output_tokens: Int?
        }
        let content: [Block]
        let usage: Usage?
    }

    enum ClientError: LocalizedError, Equatable {
        case invalidConfiguration(String)
        case httpStatus(Int)
        case redirectBlocked
        case timedOut(Int)
        case networkUnavailable(String)
        case invalidResponse
        case decodingFailed

        var errorDescription: String? {
            switch self {
            case .invalidConfiguration(let detail):
                return detail
            case .httpStatus(let code):
                switch code {
                case 401: return "鉴权失败（HTTP 401），请检查 API Key 是否有效"
                case 402: return "账户余额不足（HTTP 402），请充值或切换其他服务商"
                case 403: return "访问被拒绝（HTTP 403），请检查账号权限或模型额度"
                case 404: return "接口路径或模型不存在（HTTP 404），请检查 Base URL 与模型名"
                case 429: return "请求频率受限或余额不足（HTTP 429）"
                case 500...599: return "服务商服务器暂不可用（HTTP \(code)）"
                default: return "服务商返回错误状态（HTTP \(code)）"
                }
            case .redirectBlocked:
                return "服务商返回了重定向，出于安全策略已拒绝跳转"
            case .timedOut(let seconds):
                return "请求超时（超过 \(seconds) 秒）"
            case .networkUnavailable(let detail):
                return detail
            case .invalidResponse:
                return "服务商返回内容为空或结构无效"
            case .decodingFailed:
                return "服务商返回格式不符合预期 JSON"
            }
        }
    }
}
