import Foundation

// MARK: - AI 核实真假数据模型与 DeepSeek 联网核查服务

/// 总体与分条核实结论（严格四档）。
enum FactCheckVerdict: String, Codable, CaseIterable, Sendable {
    case verified = "属实"
    case partiallyTrue = "部分属实"
    case uncertain = "存疑"
    case falsehood = "不实"

    var label: String { rawValue }

    var symbolName: String {
        switch self {
        case .verified: return "checkmark.seal.fill"
        case .partiallyTrue: return "exclamationmark.triangle.fill"
        case .uncertain: return "questionmark.circle.fill"
        case .falsehood: return "xmark.octagon.fill"
        }
    }

    static func parse(_ raw: String?) -> FactCheckVerdict {
        let normalized = (raw ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        switch normalized {
        case "属实", "真实", "基本属实", "true", "verified", "accurate":
            return .verified
        case "部分属实", "半真半假", "partially_true", "partially true", "mixed":
            return .partiallyTrue
        case "不实", "虚假", "失实", "谣言", "false", "falsehood", "misleading", "fake":
            return .falsehood
        default:
            if normalized.contains("部分") { return .partiallyTrue }
            if normalized.contains("不实") || normalized.contains("虚假") || normalized.contains("谣言") { return .falsehood }
            if normalized.contains("属实") { return .verified }
            return .uncertain
        }
    }
}

/// 可信度等级（高 / 中 / 低）。
enum FactCheckConfidence: String, Codable, Sendable {
    case high = "高"
    case medium = "中"
    case low = "低"

    var label: String { rawValue }

    static func parse(_ raw: String?, score: Int?) -> FactCheckConfidence {
        let normalized = (raw ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if normalized.contains("高") || normalized == "high" { return .high }
        if normalized.contains("低") || normalized == "low" { return .low }
        if normalized.contains("中") || normalized == "medium" { return .medium }
        if let score {
            if score >= 75 { return .high }
            if score >= 45 { return .medium }
            return .low
        }
        return .medium
    }
}

/// 逐条拆解的可核实陈述与依据。
struct FactCheckClaim: Identifiable, Equatable, Sendable {
    let id: UUID
    let statement: String
    let verdict: FactCheckVerdict
    let evidence: String
    let sourceTitle: String?
    let sourceURL: URL?

    init(
        id: UUID = UUID(),
        statement: String,
        verdict: FactCheckVerdict,
        evidence: String,
        sourceTitle: String? = nil,
        sourceURL: URL? = nil
    ) {
        self.id = id
        self.statement = statement
        self.verdict = verdict
        self.evidence = evidence
        self.sourceTitle = sourceTitle
        self.sourceURL = sourceURL
    }
}

/// 核实报告引用的可点击外部出处。
struct FactCheckSource: Identifiable, Equatable, Sendable {
    let id: UUID
    let title: String
    let url: URL
    let publisher: String?
    let publishedDate: String?

    init(
        id: UUID = UUID(),
        title: String,
        url: URL,
        publisher: String? = nil,
        publishedDate: String? = nil
    ) {
        self.id = id
        self.title = title
        self.url = url
        self.publisher = publisher
        self.publishedDate = publishedDate
    }
}

/// 单次联网核实的完整报告。
struct FactCheckReport: Identifiable, Equatable, Sendable {
    let id: UUID
    let verdict: FactCheckVerdict
    let confidence: FactCheckConfidence
    let confidenceScore: Int?
    let summary: String
    let claims: [FactCheckClaim]
    let sources: [FactCheckSource]
    let checkedAt: Date
    let modelUsed: String
    let usedWebSearch: Bool
    let usedReadURL: Bool
    let disclaimer: String

    static let standardDisclaimer =
        "AI 核实结果基于实时联网检索综合生成，仅供参考，不作为最终定论；未检索到可靠信源的内容均如实标注，绝不编造出处。"
}

/// 核实服务的配置检查状态（用于 UI 展示与无 Key 提示）。
enum FactCheckConfigurationStatus: Equatable, Sendable {
    case ready(model: String)
    case missingAPIKey
    case unsupportedProvider(currentProviderName: String)
}

enum FactCheckError: LocalizedError, Equatable {
    case emptyInput
    case invalidURL
    case missingAPIKey
    case unsupportedProvider(currentProviderName: String)
    case invalidModelOutput
    case requestFailed(String)

    var errorDescription: String? {
        switch self {
        case .emptyInput:
            return "请粘贴需要核实的新闻正文，或填入一个有效链接。"
        case .invalidURL:
            return "新闻链接格式无效，请输入以 https:// 或 http:// 开头的完整网址。"
        case .missingAPIKey:
            return "尚未配置 DeepSeek API Key。请前往「设置 → AI 引擎舱」选择 DeepSeek 并填写你的 API Key 后再核实。"
        case .unsupportedProvider(let current):
            return "实时联网核实依赖 DeepSeek（deepseek-flash 内置联网搜索与网页读取），当前配置的是 \(current)。请前往「设置 → AI 引擎舱」填写 DeepSeek API Key 后再使用。"
        case .invalidModelOutput:
            return "模型返回内容无法解析为核实报告，请稍后重试。"
        case .requestFailed(let reason):
            return reason
        }
    }
}

/// 联网核实内容真假服务：
/// - 严格要求用户自行配置的 DeepSeek Key（不编造假结果、不静默降级为离线猜测）；
/// - 强制使用 `deepseek-flash` 并声明 `deepseek_web_search`（以及在有链接时声明 `deepseek_read_url`）；
/// - 合并模型 JSON 里的出处与 DeepSeek 服务端返回的 `annotations` 引用，校验 URL 后再展示。
enum FactCheckService {
    /// 检查当前是否已满足联网核实的 Key 条件（不触网、不读取或暴露 Key 明文）。
    static func configurationStatus(defaults: UserDefaults = .standard) -> FactCheckConfigurationStatus {
        if let client = APIClient.configuredDeepSeekForWebTools(defaults: defaults) {
            return .ready(model: client.model)
        }
        if let other = APIClient.configured(defaults: defaults) {
            return .unsupportedProvider(currentProviderName: other.providerName.isEmpty ? "其他服务商" : other.providerName)
        }
        return .missingAPIKey
    }

    /// 执行一次完整的实时联网真假核实。
    static func verify(
        contentText: String,
        sourceURLText: String,
        now: Date = Date(),
        defaults: UserDefaults = .standard
    ) async throws -> FactCheckReport {
        let trimmedText = contentText.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedURL = sourceURLText.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !trimmedText.isEmpty || !trimmedURL.isEmpty else {
            throw FactCheckError.emptyInput
        }

        let validatedInputURL: URL?
        if trimmedURL.isEmpty {
            validatedInputURL = nil
        } else {
            guard let parsed = validatedHTTPURL(from: trimmedURL) else {
                throw FactCheckError.invalidURL
            }
            validatedInputURL = parsed
        }

        guard let client = APIClient.configuredDeepSeekForWebTools(defaults: defaults) else {
            if let other = APIClient.configured(defaults: defaults) {
                throw FactCheckError.unsupportedProvider(
                    currentProviderName: other.providerName.isEmpty ? "其他服务商" : other.providerName
                )
            }
            throw FactCheckError.missingAPIKey
        }

        let textContainsURL = trimmedText.range(of: "https?://", options: .regularExpression) != nil
        let shouldEnableReadURL = validatedInputURL != nil || textContainsURL

        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.dateFormat = "yyyy-MM-dd"
        let todayText = dateFormatter.string(from: now)

        let systemPrompt = """
        你是一名严谨、中立的新闻事实核查员。今天日期是 \(todayText)。
        你必须遵循以下硬性规则：
        1. 必须调用内置联网工具 `deepseek_web_search` 实时上网搜索最新权威消息，交叉核对人物、时间、数字、原始出处和最新进展，绝不能仅凭训练数据里的旧知识作答。
        2. 如果用户提供了链接或正文中包含链接，必须调用 `deepseek_read_url` 直接读取原文内容再核对。
        3. 把待核实内容拆解成 2 到 6 条可独立核查的关键事实点（claims），逐条给出结论与检索依据。
        4. 严格诚实：查不到的事实必须如实标注为「存疑」并直说“未检索到可靠公开信源”，绝不允许编造、猜测或拼凑 URL 出处。
        5. 总体结论 `verdict` 与每条结论只允许使用这四个值之一：属实 / 部分属实 / 存疑 / 不实。
        6. 只返回一个合法 JSON 对象，不要输出 markdown 代码块围栏或额外说明文字，字段格式如下：
        {
          "verdict": "属实|部分属实|存疑|不实",
          "confidence": "高|中|低",
          "confidence_score": 0到100的整数,
          "summary": "2-3句简明综合判断，说明核心事实与时间节点",
          "claims": [
            {
              "statement": "拆解出的可核实关键点",
              "verdict": "属实|部分属实|存疑|不实",
              "evidence": "联网查证的具体依据、日期与对比；查不到请直说未查到可靠信源",
              "source_title": "对应出处标题（无则空字符串）",
              "source_url": "https://...（必须是联网真实检索到的完整链接，无则空字符串）"
            }
          ],
          "sources": [
            {
              "title": "出处标题",
              "url": "https://...",
              "publisher": "媒体或发布机构名（无则空字符串）",
              "published_date": "发布日期如 2026-12-01（无则空字符串）"
            }
          ]
        }
        """

        var promptParts: [String] = []
        if let validatedInputURL {
            promptParts.append("【新闻链接（请优先用 deepseek_read_url 读取原文，再联网交叉核实）】\n\(validatedInputURL.absoluteString)")
        }
        if !trimmedText.isEmpty {
            let clippedBody = trimmedText.count > 12_000 ? String(trimmedText.prefix(12_000)) : trimmedText
            promptParts.append("【待核实正文内容】\n\(clippedBody)")
        }
        let userPrompt = promptParts.joined(separator: "\n\n")

        let completion: APIClient.WebToolCompletionResult
        do {
            completion = try await client.completeWithDeepSeekWebTools(
                systemPrompt: systemPrompt,
                userPrompt: userPrompt,
                includeReadURL: shouldEnableReadURL,
                purpose: "核实真假",
                timeout: 90
            )
        } catch {
            throw FactCheckError.requestFailed(APIClient.briefReason(for: error))
        }

        return try parseReport(
            rawContent: completion.content,
            serverCitations: completion.citations,
            modelUsed: completion.modelUsed,
            usedReadURL: shouldEnableReadURL,
            checkedAt: Date()
        )
    }

    // MARK: - 解析与出处合并

    private struct RawReportPayload: Decodable {
        struct RawClaim: Decodable {
            let statement: String?
            let claim: String?
            let point: String?
            let verdict: String?
            let conclusion: String?
            let evidence: String?
            let reason: String?
            let source_title: String?
            let sourceTitle: String?
            let source_url: String?
            let sourceURL: String?
        }

        struct RawSource: Decodable {
            let title: String?
            let url: String?
            let publisher: String?
            let published_date: String?
            let publishedDate: String?
        }

        let verdict: String?
        let confidence: String?
        let confidence_score: Int?
        let confidenceScore: Int?
        let summary: String?
        let claims: [RawClaim]?
        let sources: [RawSource]?
    }

    static func parseReport(
        rawContent: String,
        serverCitations: [APIClient.WebToolCitation],
        modelUsed: String,
        usedReadURL: Bool,
        checkedAt: Date = Date()
    ) throws -> FactCheckReport {
        let jsonText = extractJSONObject(from: rawContent)
        guard let data = jsonText.data(using: .utf8),
              let payload = try? JSONDecoder().decode(RawReportPayload.self, from: data) else {
            throw FactCheckError.invalidModelOutput
        }

        let verdict = FactCheckVerdict.parse(payload.verdict)
        let rawScore = payload.confidence_score ?? payload.confidenceScore
        let clampedScore = rawScore.map { min(100, max(0, $0)) }
        let confidence = FactCheckConfidence.parse(payload.confidence, score: clampedScore)

        let summaryText = (payload.summary ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedSummary = summaryText.isEmpty ? "已完成联网交叉核查，请结合下方逐条依据与出处链接判断。" : summaryText

        let claims: [FactCheckClaim] = (payload.claims ?? []).compactMap { item in
            let statement = (item.statement ?? item.claim ?? item.point ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !statement.isEmpty else { return nil }
            let itemVerdict = FactCheckVerdict.parse(item.verdict ?? item.conclusion)
            let evidenceRaw = (item.evidence ?? item.reason ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let evidence = evidenceRaw.isEmpty ? "未检索到足以支撑或证伪该条陈述的公开依据。" : evidenceRaw
            let titleRaw = (item.source_title ?? item.sourceTitle ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let url = validatedHTTPURL(from: item.source_url ?? item.sourceURL ?? "")
            return FactCheckClaim(
                statement: statement,
                verdict: itemVerdict,
                evidence: evidence,
                sourceTitle: titleRaw.isEmpty ? nil : titleRaw,
                sourceURL: url
            )
        }

        let resolvedClaims: [FactCheckClaim]
        if claims.isEmpty {
            resolvedClaims = [
                FactCheckClaim(
                    statement: "整体陈述核查",
                    verdict: verdict,
                    evidence: resolvedSummary
                )
            ]
        } else {
            resolvedClaims = claims
        }

        var mergedSources: [FactCheckSource] = []
        var seenURLs: Set<String> = []

        func appendSource(title: String?, url: URL, publisher: String? = nil, publishedDate: String? = nil) {
            let key = url.absoluteString.lowercased()
            guard !seenURLs.contains(key) else { return }
            seenURLs.insert(key)
            let trimmedTitle = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let fallbackTitle = url.host ?? url.absoluteString
            let trimmedPublisher = (publisher ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedDate = (publishedDate ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            mergedSources.append(
                FactCheckSource(
                    title: trimmedTitle.isEmpty ? fallbackTitle : trimmedTitle,
                    url: url,
                    publisher: trimmedPublisher.isEmpty ? nil : trimmedPublisher,
                    publishedDate: trimmedDate.isEmpty ? nil : trimmedDate
                )
            )
        }

        // 1. 优先收录 DeepSeek 服务端真实检索引用（annotations）
        for citation in serverCitations {
            if let url = validatedHTTPURL(from: citation.url) {
                appendSource(title: citation.title, url: url)
            }
        }
        // 2. 合并 JSON sources 字段中的有效链接
        for item in payload.sources ?? [] {
            if let url = validatedHTTPURL(from: item.url ?? "") {
                appendSource(
                    title: item.title,
                    url: url,
                    publisher: item.publisher,
                    publishedDate: item.published_date ?? item.publishedDate
                )
            }
        }
        // 3. 合并逐条 claim 中带出的有效链接
        for claim in resolvedClaims {
            if let url = claim.sourceURL {
                appendSource(title: claim.sourceTitle, url: url)
            }
        }

        return FactCheckReport(
            id: UUID(),
            verdict: verdict,
            confidence: confidence,
            confidenceScore: clampedScore,
            summary: resolvedSummary,
            claims: resolvedClaims,
            sources: mergedSources,
            checkedAt: checkedAt,
            modelUsed: modelUsed,
            usedWebSearch: true,
            usedReadURL: usedReadURL,
            disclaimer: FactCheckReport.standardDisclaimer
        )
    }

    static func validatedHTTPURL(from raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = components.host, !host.isEmpty,
              let url = components.url else {
            return nil
        }
        return url
    }

    private static func extractJSONObject(from text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = trimmed.firstIndex(of: "{"),
           let end = trimmed.lastIndex(of: "}"),
           start <= end {
            return String(trimmed[start...end])
        }
        return trimmed
    }
}
