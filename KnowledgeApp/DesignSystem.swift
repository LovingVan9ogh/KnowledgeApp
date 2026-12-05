import SwiftUI
import Observation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// MARK: - V2 未来科技感外观与配色设置（默认深色星曜冷蓝，保留第十二轮 Notion 浅色）

enum AppearanceMode: String, CaseIterable, Identifiable {
    case dark
    case light
    case system

    var id: String { rawValue }

    var label: String {
        switch self {
        case .dark: return "深色"
        case .light: return "浅色"
        case .system: return "跟随系统"
        }
    }

    var preferredColorScheme: ColorScheme? {
        switch self {
        case .dark: return .dark
        case .light: return .light
        case .system: return nil
        }
    }
}

enum DarkAccentStyle: String, CaseIterable, Identifiable {
    case obsidianCyan
    case neuralAurora

    var id: String { rawValue }

    var label: String {
        switch self {
        case .obsidianCyan: return "星曜冷蓝"
        case .neuralAurora: return "量子极光"
        }
    }

    var accentHex: UInt32 {
        switch self {
        case .obsidianCyan: return 0x38BDF8
        case .neuralAurora: return 0x67E8F9
        }
    }

    var solidHex: UInt32 {
        switch self {
        case .obsidianCyan: return 0x0A84FF
        case .neuralAurora: return 0x6366F1
        }
    }

    var secondaryHex: UInt32 {
        switch self {
        case .obsidianCyan: return 0x818CF8
        case .neuralAurora: return 0xC084FC
        }
    }

    var neuralColors: [Color] {
        switch self {
        case .obsidianCyan:
            return [Color(hex: 0x38BDF8), Color(hex: 0x6366F1), Color(hex: 0x22D3EE)]
        case .neuralAurora:
            return [Color(hex: 0x22D3EE), Color(hex: 0x818CF8), Color(hex: 0xC084FC)]
        }
    }
}

enum AppTheme {
    static let appearanceKey = "theme.appearanceMode"
    static let darkAccentKey = "theme.darkAccentStyle"

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            appearanceKey: AppearanceMode.dark.rawValue,
            darkAccentKey: DarkAccentStyle.obsidianCyan.rawValue
        ])
    }

    static var currentAppearance: AppearanceMode {
        AppearanceMode(rawValue: UserDefaults.standard.string(forKey: appearanceKey) ?? "") ?? .dark
    }

    static var currentDarkAccent: DarkAccentStyle {
        DarkAccentStyle(rawValue: UserDefaults.standard.string(forKey: darkAccentKey) ?? "") ?? .obsidianCyan
    }

    /// 第十二轮 Notion 纯净浅色十六进制 token（完整保留，不删除）。
    enum NotionLightHex {
        static let background: UInt32 = 0xFFFFFF
        static let sidebarBackground: UInt32 = 0xF7F7F5
        static let cardBackground: UInt32 = 0xFFFFFF
        static let ink: UInt32 = 0x37352F
        static let secondary: UInt32 = 0x787774
        static let tertiary: UInt32 = 0x9F9F9E
        static let hairline: UInt32 = 0xE9E9E8
        static let accent: UInt32 = 0x2383E2
    }

    /// V2 深色未来科技风十六进制 token（深空曜石 + 高对比正文）。
    enum V2DarkHex {
        static let canvas: UInt32 = 0x05070B
        static let screen: UInt32 = 0x080B12
        static let sidebar: UInt32 = 0x0B0F17
        static let surface: UInt32 = 0x121826
        static let dock: UInt32 = 0x0F1420
        static let ink: UInt32 = 0xF3F6FC
        static let secondary: UInt32 = 0x98A4BC
        static let tertiary: UInt32 = 0x64718B
        static let hairline: UInt32 = 0x1E293B
    }

    enum Semantic {
        static let localGreen = Color(hex: 0x34D399)
        static let partialAmber = Color(hex: 0xFBBF24)
        static let videoPurple = Color(hex: 0xC084FC)
    }
}

@MainActor
@Observable
final class ThemeStore {
    var appearanceMode: AppearanceMode {
        didSet {
            UserDefaults.standard.set(appearanceMode.rawValue, forKey: AppTheme.appearanceKey)
            #if os(macOS)
            applyMacAppearance()
            #endif
        }
    }

    var darkAccentStyle: DarkAccentStyle {
        didSet {
            UserDefaults.standard.set(darkAccentStyle.rawValue, forKey: AppTheme.darkAccentKey)
        }
    }

    init() {
        AppTheme.registerDefaults()
        self.appearanceMode = AppTheme.currentAppearance
        self.darkAccentStyle = AppTheme.currentDarkAccent
        #if os(macOS)
        DispatchQueue.main.async { [weak self] in
            self?.applyMacAppearance()
        }
        #endif
    }

    #if os(macOS)
    /// macOS 仅通过 NSApp.appearance 控制深色 / 浅色 / 跟随系统（不叠 SwiftUI .preferredColorScheme，
    /// 避免从 .light 切回 nil 时 SwiftUI 托管视图残留浅色）；
    /// 同时清空所有已打开窗口（含设置窗口）的 NSWindow.appearance 与 contentView.appearance，
    /// 让所有窗口统一继承 NSApp.appearance，切「跟随系统」时即时透出系统外观。
    func applyMacAppearance() {
        let app = NSApplication.shared
        let target: NSAppearance?
        switch appearanceMode {
        case .dark: target = NSAppearance(named: .darkAqua)
        case .light: target = NSAppearance(named: .aqua)
        case .system: target = nil
        }
        app.appearance = target
        for window in app.windows {
            window.appearance = nil
            window.contentView?.appearance = nil
        }
    }
    #endif

    func accentColor(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(hex: darkAccentStyle.accentHex) : Color(hex: AppTheme.NotionLightHex.accent)
    }

    func accentSolidColor(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(hex: darkAccentStyle.solidHex) : Color(hex: AppTheme.NotionLightHex.accent)
    }

    var tintColor: Color {
        switch appearanceMode {
        case .light:
            return Color(hex: AppTheme.NotionLightHex.accent)
        case .dark, .system:
            return Color(hex: darkAccentStyle.accentHex)
        }
    }

    func neuralGradient(for scheme: ColorScheme) -> LinearGradient {
        let colors = scheme == .dark
            ? darkAccentStyle.neuralColors
            : [Color(hex: AppTheme.NotionLightHex.accent).opacity(0.65), Color(hex: AppTheme.NotionLightHex.accent).opacity(0.35)]
        return LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

// MARK: - 兼容桥接：保留第十二轮 Notion 命名与浅色 token，深色自动升级为 V2 曜石风

enum Notion {
    enum Palette {
        private static func dynamic(light: UInt32, dark: @escaping () -> UInt32) -> Color {
            #if os(macOS)
            Color(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
                let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                return NSColor(hex: isDark ? dark() : light)
            }))
            #else
            Color(uiColor: UIColor(dynamicProvider: { traits in
                UIColor(hex: traits.userInterfaceStyle == .dark ? dark() : light)
            }))
            #endif
        }

        private static func dynamic(light: UInt32, dark: UInt32) -> Color {
            dynamic(light: light, dark: { dark })
        }

        static let background = dynamic(light: AppTheme.NotionLightHex.background, dark: AppTheme.V2DarkHex.screen)
        static let sidebarBackground = dynamic(light: AppTheme.NotionLightHex.sidebarBackground, dark: AppTheme.V2DarkHex.sidebar)
        static let cardBackground = dynamic(light: AppTheme.NotionLightHex.cardBackground, dark: AppTheme.V2DarkHex.surface)
        static let ink = dynamic(light: AppTheme.NotionLightHex.ink, dark: AppTheme.V2DarkHex.ink)
        /// 不跟深浅走的墨色：浅色模式下与深色模式下保持清晰对比。
        static let inkSolid = Color(hex: AppTheme.NotionLightHex.ink)
        static let secondary = dynamic(light: AppTheme.NotionLightHex.secondary, dark: AppTheme.V2DarkHex.secondary)
        static let tertiary = dynamic(light: AppTheme.NotionLightHex.tertiary, dark: AppTheme.V2DarkHex.tertiary)
        static let hairline = dynamic(light: AppTheme.NotionLightHex.hairline, dark: AppTheme.V2DarkHex.hairline)
        static let accent = dynamic(light: AppTheme.NotionLightHex.accent, dark: { AppTheme.currentDarkAccent.accentHex })
    }

    enum Font {
        static let pageTitle = SwiftUI.Font.system(size: 32, weight: .bold)
        static let h1 = SwiftUI.Font.system(size: 24, weight: .semibold)
        static let h2 = SwiftUI.Font.system(size: 20, weight: .semibold)
        static let body = SwiftUI.Font.system(size: 16)
        static let secondary = SwiftUI.Font.system(size: 13)
        static let caption = SwiftUI.Font.system(size: 12)
        static let sectionLabel = SwiftUI.Font.system(size: 11, weight: .semibold)
        static let listTitle = SwiftUI.Font.system(size: 15, weight: .semibold)
        static let sidebarName = SwiftUI.Font.system(size: 14)
        static let outlineTitle = SwiftUI.Font.system(size: 14, weight: .semibold)
        static let outlineRow = SwiftUI.Font.system(size: 14)
        static let monoMeta = SwiftUI.Font.system(size: 11, weight: .medium, design: .monospaced)
    }

    enum Space {
        static let s8: CGFloat = 8
        static let s16: CGFloat = 16
        static let s24: CGFloat = 24
        static let s32: CGFloat = 32
    }
}

// MARK: - Hex Color Extensions

extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

#if os(macOS)
extension NSColor {
    convenience init(hex: UInt32) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}
#else
extension UIColor {
    convenience init(hex: UInt32) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}
#endif

// MARK: - V2 空间光场、玻璃分层与限定流光修饰符

struct AmbientBackgroundView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(ThemeStore.self) private var theme

    var body: some View {
        ZStack {
            Notion.Palette.background
            if colorScheme == .dark {
                GeometryReader { geo in
                    let accent = Color(hex: theme.darkAccentStyle.accentHex)
                    let secondary = Color(hex: theme.darkAccentStyle.secondaryHex)
                    Circle()
                        .fill(accent.opacity(0.13))
                        .frame(width: min(geo.size.width * 0.7, 420), height: min(geo.size.width * 0.7, 420))
                        .blur(radius: 70)
                        .position(x: geo.size.width * 0.85, y: 40)
                    Circle()
                        .fill(secondary.opacity(0.10))
                        .frame(width: min(geo.size.width * 0.65, 360), height: min(geo.size.width * 0.65, 360))
                        .blur(radius: 75)
                        .position(x: geo.size.width * 0.12, y: geo.size.height * 0.25)
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

struct GlassCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    var cornerRadius: CGFloat = 16
    var highlighted: Bool = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background {
                if colorScheme == .dark {
                    ZStack {
                        shape.fill(Color(hex: AppTheme.V2DarkHex.surface).opacity(0.76))
                        shape.fill(.ultraThinMaterial.opacity(0.45))
                    }
                } else {
                    shape.fill(Notion.Palette.cardBackground)
                }
            }
            .overlay {
                if colorScheme == .dark {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: highlighted
                                ? [Notion.Palette.accent.opacity(0.45), Color.white.opacity(0.12)]
                                : [Color.white.opacity(0.14), Color.white.opacity(0.04)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: highlighted ? 1.0 : 0.75
                    )
                } else {
                    shape.strokeBorder(
                        highlighted ? Notion.Palette.accent.opacity(0.45) : Notion.Palette.hairline,
                        lineWidth: 1
                    )
                }
            }
    }
}

/// 神经流光描边修饰符：按规范严格仅用于「AI 提炼舱」「剪贴板感知条」「星图容器」三处。
struct NeuralPodModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(ThemeStore.self) private var theme
    var cornerRadius: CGFloat = 18

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background {
                if colorScheme == .dark {
                    shape.fill(
                        LinearGradient(
                            colors: [
                                Color(hex: 0x101A2E).opacity(0.90),
                                Color(hex: 0x0B101C).opacity(0.94)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                } else {
                    shape.fill(Notion.Palette.cardBackground)
                }
            }
            .overlay {
                shape.strokeBorder(
                    theme.neuralGradient(for: colorScheme).opacity(colorScheme == .dark ? 0.58 : 0.45),
                    lineWidth: 1.0
                )
            }
            .shadow(
                color: colorScheme == .dark
                    ? theme.accentColor(for: colorScheme).opacity(0.18)
                    : Color.black.opacity(0.05),
                radius: 14,
                y: 6
            )
    }
}

struct PulseDotView: View {
    var color: Color = AppTheme.Semantic.localGreen
    var size: CGFloat = 6
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulsing = false

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
            .shadow(color: color.opacity(0.7), radius: 4)
            .scaleEffect(pulsing ? 0.8 : 1.0)
            .opacity(pulsing ? 0.55 : 1.0)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 1.8).repeatForever(autoreverses: true)) {
                    pulsing = true
                }
            }
    }
}

/// 顶栏「● 本机」隐私状态胶囊（点击可看数据不出设备说明）。
struct LocalPrivacyPill: View {
    @Environment(\.colorScheme) private var colorScheme
    @State private var showingInfo = false

    var body: some View {
        Button { showingInfo.toggle() } label: {
            HStack(spacing: 5) {
                PulseDotView(color: AppTheme.Semantic.localGreen, size: 5.5)
                Text("本机")
                    .font(Notion.Font.monoMeta)
                    .foregroundStyle(colorScheme == .dark ? AppTheme.Semantic.localGreen : Color(hex: 0x15803D))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                Capsule().fill(AppTheme.Semantic.localGreen.opacity(colorScheme == .dark ? 0.14 : 0.12))
            )
            .overlay(
                Capsule().strokeBorder(AppTheme.Semantic.localGreen.opacity(0.32), lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
        .help("本机运行 · 数据不出设备")
        .popover(isPresented: $showingInfo) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "lock.shield.fill")
                        .foregroundStyle(AppTheme.Semantic.localGreen)
                    Text("数据不出设备")
                        .font(.headline)
                        .foregroundStyle(Notion.Palette.ink)
                }
                Text("默认所有抓取、整理与检索均在本地完成；未填写自定义 API key 时，笔记内容不会发送到任何外部服务器。")
                    .font(Notion.Font.secondary)
                    .foregroundStyle(Notion.Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(width: 260)
        }
    }
}

/// 笔记状态诚实角标：区分已提炼 / 仅标题 / 视频仅标题 / 失败。
struct NoteStatusChip: View {
    let note: Note
    @Environment(\.colorScheme) private var colorScheme
    @Environment(ThemeStore.self) private var theme

    private var descriptor: (text: String, icon: String?, color: Color)? {
        if note.importStatus == ImportStatus.failed.rawValue {
            return ("未抓到", "exclamationmark.circle", Notion.Palette.secondary)
        }
        if note.noteSourceKind == .video && note.importStatus != ImportStatus.fullText.rawValue {
            return ("视频 · 仅标题", "play.rectangle", AppTheme.Semantic.videoPurple)
        }
        if note.noteSourceKind == .document && note.importStatus != ImportStatus.fullText.rawValue {
            return ("文档 · 仅原文", "doc.text", AppTheme.Semantic.partialAmber)
        }
        if note.importStatus == ImportStatus.titleOnly.rawValue {
            return ("仅标题", "exclamationmark.triangle", AppTheme.Semantic.partialAmber)
        }
        if note.noteSourceKind == .document {
            if note.organizationProvenance.isAPI {
                return ("文档 · API", "doc.text", theme.accentColor(for: colorScheme))
            }
            if note.organizationProvenance == .onDevice {
                return ("文档 · 已提炼", "doc.text", theme.accentColor(for: colorScheme))
            }
            return ("文档", "doc.text", Notion.Palette.secondary)
        }
        if note.organizationProvenance.isAPI {
            return ("API", "network", theme.accentColor(for: colorScheme))
        }
        if note.organizationProvenance == .onDevice || NoteTextQuality.distillation(for: note).tier == .aiSynthesized {
            return ("已提炼", "sparkles", theme.accentColor(for: colorScheme))
        }
        return nil
    }

    var body: some View {
        if let info = descriptor {
            HStack(spacing: 3) {
                if let icon = info.icon {
                    Image(systemName: icon)
                        .font(.system(size: 9, weight: .semibold))
                }
                Text(info.text)
                    .font(.system(size: 10, weight: .medium))
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(info.color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2.5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(info.color.opacity(colorScheme == .dark ? 0.14 : 0.11))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(info.color.opacity(0.24), lineWidth: 0.5)
            )
        }
    }
}

enum CategoryVisual {
    static func icon(for name: String) -> String {
        switch name {
        case "AI 与科技": return "cpu"
        case "社交媒体与视频": return "play.rectangle"
        case "娱乐": return "film"
        case "生活": return "leaf"
        case "创作": return "paintbrush"
        case "灵感": return "lightbulb"
        case "新闻与时事": return "newspaper"
        case "工作": return "briefcase"
        case "学习": return "book"
        case "其他": return "square.grid.2x2"
        case "未分类": return "tray"
        default: return "folder"
        }
    }
}

// MARK: - iOS 17 / macOS 14 ↔ iOS 26 / macOS 26 液态玻璃与按钮兼容层

extension View {
    func v2GlassCard(cornerRadius: CGFloat = 16, highlighted: Bool = false) -> some View {
        modifier(GlassCardModifier(cornerRadius: cornerRadius, highlighted: highlighted))
    }

    /// 仅限用于「AI 提炼舱 / 剪贴板感知条 / 星图容器」三处。
    func v2NeuralPod(cornerRadius: CGFloat = 18) -> some View {
        modifier(NeuralPodModifier(cornerRadius: cornerRadius))
    }

    func v2MonospacedMeta() -> some View {
        self.font(Notion.Font.monoMeta).monospacedDigit()
    }

    @ViewBuilder
    func appGlassCapsule(tint: Color? = nil, interactive: Bool = true, isEnabled: Bool = true) -> some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            self.glassEffect(
                isEnabled
                    ? Glass.regular.tint(tint).interactive(interactive)
                    : Glass.identity,
                in: Capsule()
            )
        } else {
            self
                .background {
                    ZStack {
                        Capsule().fill(.ultraThinMaterial)
                        if let tint { Capsule().fill(tint) }
                    }
                    .opacity(isEnabled ? 1 : 0)
                    .allowsHitTesting(false)
                }
                .overlay {
                    Capsule()
                        .strokeBorder(Notion.Palette.hairline, lineWidth: 0.75)
                        .opacity(isEnabled ? 1 : 0)
                        .allowsHitTesting(false)
                }
        }
    }

    @ViewBuilder
    func appGlassCircle(tint: Color? = nil, interactive: Bool = true) -> some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            if let tint {
                self.glassEffect(interactive ? .regular.tint(tint).interactive() : .regular.tint(tint), in: Circle())
            } else {
                self.glassEffect(interactive ? .regular.interactive() : .regular, in: Circle())
            }
        } else {
            self
                .background {
                    ZStack {
                        Circle().fill(.ultraThinMaterial)
                        if let tint { Circle().fill(tint) }
                    }
                }
                .overlay(Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75))
        }
    }

    @ViewBuilder
    func appGlassRoundedRect(cornerRadius: CGFloat = 12, tint: Color? = nil, interactive: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(iOS 26.0, macOS 26.0, *) {
            if let tint {
                self.glassEffect(interactive ? .regular.tint(tint).interactive() : .regular.tint(tint), in: shape)
            } else {
                self.glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
            }
        } else {
            self
                .background {
                    ZStack {
                        shape.fill(.ultraThinMaterial)
                        if let tint { shape.fill(tint) }
                    }
                }
                .overlay(shape.strokeBorder(Notion.Palette.hairline, lineWidth: 0.75))
        }
    }

    @ViewBuilder
    func appGlassButtonStyle() -> some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            self.buttonStyle(.glass)
        } else {
            self.buttonStyle(.bordered)
        }
    }

    @ViewBuilder
    func appGlassProminentButtonStyle() -> some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            self.buttonStyle(.glassProminent)
        } else {
            self.buttonStyle(.borderedProminent)
        }
    }
}
