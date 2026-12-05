import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// MARK: - AI 核实内容真假独立页（V2 深色科技风 · 最低 iOS 17 / macOS 14）

struct FactCheckView: View {
    var onOpenSettings: (() -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    @Environment(ThemeStore.self) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(macOS)
    @Environment(\.openSettings) private var openSettings
    #endif

    @State private var contentText = ""
    @State private var sourceURLText = ""
    @State private var isChecking = false
    @State private var report: FactCheckReport? = nil
    @State private var errorNotice: FactCheckNotice? = nil
    @State private var configStatus: FactCheckConfigurationStatus = FactCheckService.configurationStatus()
    @State private var activeTask: Task<Void, Never>? = nil

    private struct FactCheckNotice: Equatable {
        let title: String
        let message: String
        let requiresSettings: Bool
    }

    private var canSubmit: Bool {
        !isChecking && (
            !contentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
            !sourceURLText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            #if os(macOS)
            macTopBar
            #endif
            honestyBanner
            Divider().overlay(Notion.Palette.hairline)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    inputSection

                    if let errorNotice {
                        noticeCard(errorNotice)
                    } else if configStatus != .ready(model: AIProvider.deepSeek.model),
                              case .missingAPIKey = configStatus {
                        missingKeyHintBanner
                    } else if case .unsupportedProvider(let current) = configStatus {
                        unsupportedProviderHintBanner(currentProvider: current)
                    }

                    if isChecking {
                        loadingCard
                    }

                    if let report {
                        FactCheckReportSection(report: report)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 18)
                .frame(maxWidth: 740, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { AmbientBackgroundView() }
        #if !os(macOS)
        .navigationTitle("核实真假")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                engineStatusPill
            }
        }
        #endif
        .onAppear {
            refreshConfigStatus()
        }
        #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshConfigStatus()
        }
        #endif
        .onDisappear {
            activeTask?.cancel()
            activeTask = nil
        }
    }

    // MARK: - 顶部栏与诚实说明条

    #if os(macOS)
    private var macTopBar: some View {
        HStack(alignment: .center, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.shield")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(theme.accentColor(for: colorScheme))
                Text("核实真假")
                    .font(.title3.bold())
                    .foregroundStyle(Notion.Palette.ink)
            }
            Text("实时联网交叉验证")
                .v2MonospacedMeta()
                .foregroundStyle(Notion.Palette.tertiary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    Capsule().fill(Notion.Palette.ink.opacity(colorScheme == .dark ? 0.06 : 0.045))
                )
            Spacer(minLength: 8)
            engineStatusPill
            if report != nil && !isChecking {
                Button {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                        report = nil
                        errorNotice = nil
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 11, weight: .medium))
                        Text("清空结果")
                            .font(Notion.Font.caption)
                    }
                    .foregroundStyle(Notion.Palette.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4.5)
                    .background(
                        Capsule().fill(Notion.Palette.ink.opacity(colorScheme == .dark ? 0.07 : 0.05))
                    )
                    .overlay(
                        Capsule().strokeBorder(Notion.Palette.hairline, lineWidth: 0.6)
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }
    #endif

    private var engineStatusPill: some View {
        let accent = theme.accentColor(for: colorScheme)
        let isReady: Bool
        let label: String
        let icon: String
        let tint: Color

        switch configStatus {
        case .ready(let model):
            isReady = true
            label = "联网 · \(model)"
            icon = "globe"
            tint = accent
        case .missingAPIKey:
            isReady = false
            label = "未填 Key"
            icon = "key.slash"
            tint = AppTheme.Semantic.partialAmber
        case .unsupportedProvider:
            isReady = false
            label = "需 DeepSeek Key"
            icon = "exclamationmark.triangle"
            tint = AppTheme.Semantic.partialAmber
        }

        return HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 10.5, weight: .semibold))
            Text(label)
                .v2MonospacedMeta()
                .lineLimit(1)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 10)
        .padding(.vertical, 4.5)
        .background(
            Capsule().fill(tint.opacity(colorScheme == .dark ? (isReady ? 0.14 : 0.16) : 0.10))
        )
        .overlay(
            Capsule().strokeBorder(tint.opacity(colorScheme == .dark ? 0.34 : 0.28), lineWidth: 0.7)
        )
    }

    private var honestyBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "network.badge.shield.half.filled")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(theme.accentColor(for: colorScheme))
            Text("使用 DeepSeek deepseek-flash 实时联网检索与网页读取；AI 判断仅供参考，查无实据将如实说明，不编造出处。")
                .font(Notion.Font.caption)
                .foregroundStyle(Notion.Palette.secondary)
                .lineLimit(2)
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .background(Notion.Palette.ink.opacity(colorScheme == .dark ? 0.03 : 0.02))
    }

    // MARK: - 输入区

    private var inputSection: some View {
        let accent = theme.accentColor(for: colorScheme)
        let charCount = contentText.trimmingCharacters(in: .whitespacesAndNewlines).count

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text("待核实内容")
                    .font(Notion.Font.h2)
                    .foregroundStyle(Notion.Palette.ink)
                if charCount > 0 {
                    Text("\(charCount) 字")
                        .v2MonospacedMeta()
                        .foregroundStyle(Notion.Palette.tertiary)
                }
                Spacer()
                Button {
                    pasteToBody()
                } label: {
                    Label("粘贴", systemImage: "doc.on.clipboard")
                        .font(Notion.Font.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isChecking)

                if !contentText.isEmpty || !sourceURLText.isEmpty {
                    Button {
                        contentText = ""
                        sourceURLText = ""
                        errorNotice = nil
                    } label: {
                        Text("清空")
                            .font(Notion.Font.caption)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Notion.Palette.secondary)
                    .disabled(isChecking)
                }
            }

            ZStack(alignment: .topLeading) {
                TextEditor(text: $contentText)
                    .font(Notion.Font.body)
                    .foregroundStyle(Notion.Palette.ink)
                    .scrollContentBackground(.hidden)
                    .padding(10)
                    .frame(minHeight: 168, maxHeight: 260)
                    .disabled(isChecking)

                if contentText.isEmpty {
                    Text("粘贴新闻正文、社交传闻或需要求证的一段话……")
                        .font(Notion.Font.body)
                        .foregroundStyle(Notion.Palette.tertiary)
                        .padding(.horizontal, 15)
                        .padding(.vertical, 18)
                        .allowsHitTesting(false)
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Notion.Palette.ink.opacity(colorScheme == .dark ? 0.045 : 0.03))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Notion.Palette.hairline, lineWidth: 0.7)
            )

            VStack(alignment: .leading, spacing: 6) {
                Text("新闻链接（可选）")
                    .font(Notion.Font.sectionLabel)
                    .foregroundStyle(Notion.Palette.tertiary)

                HStack(spacing: 8) {
                    Image(systemName: "link")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(accent)
                    TextField("https://...（粘贴原文链接，将调用联网读网页核对）", text: $sourceURLText)
                        .font(Notion.Font.secondary)
                        .textFieldStyle(.plain)
                        #if !os(macOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        #endif
                        .autocorrectionDisabled()
                        .disabled(isChecking)

                    if !sourceURLText.isEmpty && !isChecking {
                        Button {
                            sourceURLText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(Notion.Palette.tertiary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("清空链接")
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Notion.Palette.ink.opacity(colorScheme == .dark ? 0.045 : 0.03))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Notion.Palette.hairline, lineWidth: 0.7)
                )
            }

            HStack(spacing: 12) {
                Button {
                    startFactCheck()
                } label: {
                    HStack(spacing: 8) {
                        if isChecking {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "checkmark.shield.fill")
                                .font(.system(size: 13.5, weight: .semibold))
                        }
                        Text(isChecking ? "正在联网检索核实……" : "核实真假")
                            .font(Notion.Font.listTitle.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                }
                .buttonStyle(.borderedProminent)
                .tint(theme.accentSolidColor(for: colorScheme))
                .disabled(!canSubmit)

                if isChecking {
                    Button("取消") {
                        activeTask?.cancel()
                        activeTask = nil
                        isChecking = false
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .padding(16)
        .v2GlassCard(cornerRadius: 16, highlighted: true)
    }

    // MARK: - 无 Key 提示与错误卡片

    private var missingKeyHintBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "key.slash")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(AppTheme.Semantic.partialAmber)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 6) {
                Text("尚未填写 DeepSeek API Key")
                    .font(Notion.Font.listTitle)
                    .foregroundStyle(Notion.Palette.ink)
                Text("「核实真假」需要调用 DeepSeek（deepseek-flash）实时联网检索。请先前往设置 → AI 引擎舱填入你的 DeepSeek Key；未填 Key 时不会返回模拟结果。")
                    .font(Notion.Font.secondary)
                    .foregroundStyle(Notion.Palette.secondary)
                    .lineSpacing(3)
                openSettingsButton
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .v2GlassCard(cornerRadius: 14)
    }

    private func unsupportedProviderHintBanner(currentProvider: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(AppTheme.Semantic.partialAmber)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 6) {
                Text("当前服务商不支持内置联网核实")
                    .font(Notion.Font.listTitle)
                    .foregroundStyle(Notion.Palette.ink)
                Text("当前配置为 \(currentProvider)。本功能必须使用 DeepSeek（deepseek-flash）内置联网搜索与读网页工具，请到设置 → AI 引擎舱填写 DeepSeek API Key。")
                    .font(Notion.Font.secondary)
                    .foregroundStyle(Notion.Palette.secondary)
                    .lineSpacing(3)
                openSettingsButton
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .v2GlassCard(cornerRadius: 14)
    }

    private func noticeCard(_ notice: FactCheckNotice) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: notice.requiresSettings ? "key.slash.fill" : "exclamationmark.octagon.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(notice.requiresSettings ? AppTheme.Semantic.partialAmber : Color.red)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 6) {
                Text(notice.title)
                    .font(Notion.Font.listTitle)
                    .foregroundStyle(Notion.Palette.ink)
                Text(notice.message)
                    .font(Notion.Font.secondary)
                    .foregroundStyle(Notion.Palette.secondary)
                    .lineSpacing(3)
                if notice.requiresSettings {
                    openSettingsButton
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill((notice.requiresSettings ? AppTheme.Semantic.partialAmber : Color.red).opacity(colorScheme == .dark ? 0.12 : 0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder((notice.requiresSettings ? AppTheme.Semantic.partialAmber : Color.red).opacity(0.35), lineWidth: 0.8)
        )
    }

    private var openSettingsButton: some View {
        Button {
            triggerOpenSettings()
        } label: {
            Label("前往设置填写 API Key", systemImage: "gearshape")
                .font(Notion.Font.caption.weight(.semibold))
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .padding(.top, 2)
    }

    private var loadingCard: some View {
        HStack(spacing: 12) {
            ProgressView()
                .controlSize(.regular)
            VStack(alignment: .leading, spacing: 4) {
                Text("正在调用 deepseek-flash 联网核实")
                    .font(Notion.Font.listTitle)
                    .foregroundStyle(Notion.Palette.ink)
                Text("正在实时搜索权威来源、交叉核对日期与关键事实，通常需要 10–30 秒……")
                    .font(Notion.Font.caption)
                    .foregroundStyle(Notion.Palette.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .v2GlassCard(cornerRadius: 14, highlighted: true)
    }

    // MARK: - 交互逻辑

    private func refreshConfigStatus() {
        configStatus = FactCheckService.configurationStatus()
    }

    private func triggerOpenSettings() {
        if let onOpenSettings {
            onOpenSettings()
            return
        }
        #if os(macOS)
        openSettings()
        #endif
    }

    private func pasteToBody() {
        #if os(macOS)
        let pasted = NSPasteboard.general.string(forType: .string) ?? ""
        #else
        let pasted = UIPasteboard.general.string ?? ""
        #endif
        let trimmed = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if FactCheckService.validatedHTTPURL(from: trimmed) != nil && sourceURLText.isEmpty && contentText.isEmpty {
            sourceURLText = trimmed
        } else {
            contentText = trimmed
        }
        errorNotice = nil
    }

    private func startFactCheck() {
        refreshConfigStatus()
        errorNotice = nil

        let trimmedText = contentText.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedURL = sourceURLText.trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmedText.isEmpty && trimmedURL.isEmpty {
            errorNotice = FactCheckNotice(
                title: "缺少待核实内容",
                message: FactCheckError.emptyInput.localizedDescription,
                requiresSettings: false
            )
            return
        }

        if !trimmedURL.isEmpty && FactCheckService.validatedHTTPURL(from: trimmedURL) == nil {
            errorNotice = FactCheckNotice(
                title: "链接格式有误",
                message: FactCheckError.invalidURL.localizedDescription,
                requiresSettings: false
            )
            return
        }

        switch configStatus {
        case .missingAPIKey:
            report = nil
            errorNotice = FactCheckNotice(
                title: "请先在设置中填写 API Key",
                message: FactCheckError.missingAPIKey.localizedDescription,
                requiresSettings: true
            )
            return
        case .unsupportedProvider(let current):
            report = nil
            errorNotice = FactCheckNotice(
                title: "需要 DeepSeek API Key 才能联网核实",
                message: FactCheckError.unsupportedProvider(currentProviderName: current).localizedDescription,
                requiresSettings: true
            )
            return
        case .ready:
            break
        }

        activeTask?.cancel()
        isChecking = true
        report = nil

        activeTask = Task { @MainActor in
            defer {
                isChecking = false
                activeTask = nil
                refreshConfigStatus()
            }
            do {
                let result = try await FactCheckService.verify(
                    contentText: trimmedText,
                    sourceURLText: trimmedURL
                )
                if Task.isCancelled { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                    report = result
                }
            } catch is CancellationError {
                return
            } catch let error as FactCheckError {
                if Task.isCancelled { return }
                switch error {
                case .missingAPIKey:
                    errorNotice = FactCheckNotice(
                        title: "请先在设置中填写 API Key",
                        message: error.localizedDescription,
                        requiresSettings: true
                    )
                case .unsupportedProvider:
                    errorNotice = FactCheckNotice(
                        title: "需要 DeepSeek API Key 才能联网核实",
                        message: error.localizedDescription,
                        requiresSettings: true
                    )
                default:
                    errorNotice = FactCheckNotice(
                        title: "核实未完成",
                        message: error.localizedDescription,
                        requiresSettings: false
                    )
                }
            } catch {
                if Task.isCancelled { return }
                errorNotice = FactCheckNotice(
                    title: "核实未完成",
                    message: APIClient.briefReason(for: error),
                    requiresSettings: false
                )
            }
        }
    }
}

// MARK: - 核实报告展示区（总体判断 + 可信度 + 逐条拆解 + 出处链接 + 核实时间 + 免责声明）

struct FactCheckReportSection: View {
    let report: FactCheckReport

    @Environment(\.colorScheme) private var colorScheme
    @Environment(ThemeStore.self) private var theme

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    private func verdictColor(_ verdict: FactCheckVerdict) -> Color {
        switch verdict {
        case .verified:
            return colorScheme == .dark ? AppTheme.Semantic.localGreen : Color(hex: 0x15803D)
        case .partiallyTrue:
            return colorScheme == .dark ? AppTheme.Semantic.partialAmber : Color(hex: 0xB45309)
        case .uncertain:
            return theme.accentColor(for: colorScheme)
        case .falsehood:
            return Color.red
        }
    }

    private var confidenceFraction: Double {
        if let score = report.confidenceScore {
            return min(1, max(0, Double(score) / 100.0))
        }
        switch report.confidence {
        case .high: return 0.85
        case .medium: return 0.55
        case .low: return 0.25
        }
    }

    private var confidenceText: String {
        if let score = report.confidenceScore {
            return "\(report.confidence.label)（\(score)%）"
        }
        return report.confidence.label
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            overallVerdictCard
            claimsBreakdownSection
            sourcesSection
            disclaimerCard
        }
    }

    /// 1. 总体判断 + 可信度 + 核实时间
    private var overallVerdictCard: some View {
        let color = verdictColor(report.verdict)

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: report.verdict.symbolName)
                        .font(.system(size: 16, weight: .bold))
                    Text(report.verdict.label)
                        .font(.title3.bold())
                }
                .foregroundStyle(color)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    Capsule().fill(color.opacity(colorScheme == .dark ? 0.16 : 0.12))
                )
                .overlay(
                    Capsule().strokeBorder(color.opacity(0.35), lineWidth: 0.8)
                )

                Spacer()

                VStack(alignment: .trailing, spacing: 3) {
                    Text("可信度")
                        .font(Notion.Font.sectionLabel)
                        .foregroundStyle(Notion.Palette.tertiary)
                    Text(confidenceText)
                        .v2MonospacedMeta()
                        .foregroundStyle(Notion.Palette.ink)
                }
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Notion.Palette.ink.opacity(colorScheme == .dark ? 0.10 : 0.08))
                    Capsule()
                        .fill(color)
                        .frame(width: max(8, geo.size.width * confidenceFraction))
                }
            }
            .frame(height: 6)

            Text(report.summary)
                .font(Notion.Font.body)
                .foregroundStyle(Notion.Palette.ink)
                .lineSpacing(5)
                .textSelection(.enabled)

            Divider().overlay(Notion.Palette.hairline)

            FlowLayout(spacing: 8) {
                metaTag(
                    icon: "clock",
                    text: "核实时间：\(Self.timeFormatter.string(from: report.checkedAt))"
                )
                metaTag(
                    icon: "globe",
                    text: report.usedReadURL ? "联网搜索 + 读网页" : "实时联网搜索"
                )
                metaTag(
                    icon: "cpu",
                    text: report.modelUsed
                )
            }
        }
        .padding(16)
        .v2GlassCard(cornerRadius: 16, highlighted: true)
    }

    private func metaTag(icon: String, text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
            Text(text)
                .v2MonospacedMeta()
        }
        .foregroundStyle(Notion.Palette.secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            Capsule().fill(Notion.Palette.ink.opacity(colorScheme == .dark ? 0.07 : 0.05))
        )
    }

    /// 2. 逐条拆解
    private var claimsBreakdownSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "list.bullet.rectangle.portrait")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(theme.accentColor(for: colorScheme))
                Text("逐条拆解与依据")
                    .font(Notion.Font.h2)
                    .foregroundStyle(Notion.Palette.ink)
                Text("\(report.claims.count) 项")
                    .v2MonospacedMeta()
                    .foregroundStyle(Notion.Palette.tertiary)
            }

            ForEach(Array(report.claims.enumerated()), id: \.element.id) { index, claim in
                let cColor = verdictColor(claim.verdict)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 8) {
                        Text("\(index + 1).")
                            .v2MonospacedMeta()
                            .foregroundStyle(Notion.Palette.tertiary)
                            .padding(.top, 2)
                        Text(claim.statement)
                            .font(Notion.Font.listTitle)
                            .foregroundStyle(Notion.Palette.ink)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)

                        HStack(spacing: 4) {
                            Image(systemName: claim.verdict.symbolName)
                                .font(.system(size: 10, weight: .semibold))
                            Text(claim.verdict.label)
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(cColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            Capsule().fill(cColor.opacity(colorScheme == .dark ? 0.15 : 0.11))
                        )
                    }

                    Text(claim.evidence)
                        .font(Notion.Font.secondary)
                        .foregroundStyle(Notion.Palette.secondary)
                        .lineSpacing(4)
                        .textSelection(.enabled)

                    if let url = claim.sourceURL {
                        Link(destination: url) {
                            HStack(spacing: 5) {
                                Image(systemName: "link")
                                    .font(.system(size: 10, weight: .semibold))
                                Text(claim.sourceTitle ?? (url.host ?? url.absoluteString))
                                    .font(Notion.Font.caption.weight(.medium))
                                    .lineLimit(1)
                                Image(systemName: "arrow.up.right")
                                    .font(.system(size: 9.5, weight: .semibold))
                            }
                            .foregroundStyle(theme.accentColor(for: colorScheme))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(14)
                .v2GlassCard(cornerRadius: 14)
            }
        }
    }

    /// 3. 出处链接（可点击打开）
    private var sourcesSection: some View {
        let accent = theme.accentColor(for: colorScheme)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "link.circle")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(accent)
                Text("出处链接")
                    .font(Notion.Font.h2)
                    .foregroundStyle(Notion.Palette.ink)
                Text("\(report.sources.count) 条")
                    .v2MonospacedMeta()
                    .foregroundStyle(Notion.Palette.tertiary)
            }

            if report.sources.isEmpty {
                Text("本次联网检索未返回可点击的公开出处链接，结论可信度受限，请谨慎采信。")
                    .font(Notion.Font.secondary)
                    .foregroundStyle(Notion.Palette.secondary)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .v2GlassCard(cornerRadius: 14)
            } else {
                ForEach(report.sources) { source in
                    Link(destination: source.url) {
                        HStack(alignment: .center, spacing: 10) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(source.title)
                                    .font(Notion.Font.listTitle)
                                    .foregroundStyle(Notion.Palette.ink)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)

                                HStack(spacing: 6) {
                                    if let publisher = source.publisher {
                                        Text(publisher)
                                    }
                                    if let date = source.publishedDate {
                                        if source.publisher != nil { Text("·") }
                                        Text(date)
                                    }
                                    if source.publisher == nil && source.publishedDate == nil {
                                        Text(source.url.host ?? source.url.absoluteString)
                                    }
                                }
                                .v2MonospacedMeta()
                                .foregroundStyle(Notion.Palette.secondary)
                                .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            Image(systemName: "arrow.up.right.square")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(accent)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                        .v2GlassCard(cornerRadius: 14)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    /// 4. 诚实免责声明
    private var disclaimerCard: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "info.circle")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Notion.Palette.tertiary)
                .padding(.top, 1)
            Text(report.disclaimer)
                .font(Notion.Font.caption)
                .foregroundStyle(Notion.Palette.secondary)
                .lineSpacing(3)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Notion.Palette.ink.opacity(colorScheme == .dark ? 0.04 : 0.03))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Notion.Palette.hairline, lineWidth: 0.6)
        )
    }
}
