import Foundation
import CoreFoundation
#if canImport(WebKit)
import WebKit
#endif
#if os(macOS)
import AppKit
#endif

struct ImportedPage {
    var title: String
    var body: String
    var status: ImportStatus
    var sourceKind: NoteSourceKind = .webpage
    var bodyTruncated: Bool = false
    var snapshotRemark: String = ""
    var assets: [ImportedAsset] = []
}

enum ImportService {
    static let missingTitle = "未抓到标题"
    static let bodyLimit = 100_000
    static let bodyTruncationFooter = "正文已截断，仅保存前 10 万字"
    static let loginWallRemark = "登录墙，未抓到全文"
    static let portalFilteredRemark = "检测到门户或列表页，仅保留标题与链接"
    static let assetsAsLinksRemark = "部分图片仅保留链接"
    static let safariUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"

    private static let fullTextMinimum = 200
    private static let maxImageCandidates = 40
    fileprivate static let videoExtensions: Set<String> = [
        "mp4", "mov", "m4v", "webm", "mkv", "m3u8", "avi", "ts"
    ]

    /// Fetch a snapshot. Share Extension must pass `allowsRendering: false`;
    /// the default also skips WebKit when running inside an appex.
    static func fetchPage(from url: URL, allowsRendering: Bool? = nil) async -> ImportedPage {
        let render = allowsRendering ?? canRender
        let kind = classify(url)

        if isDirectVideoFile(url) || kind == .video {
            return await fetchVideoPage(from: url, allowsRendering: false)
        }

        let fetched = await fetchHTML(from: url)
        if isLoginWall(url: fetched.finalURL ?? url, title: fetched.title, html: fetched.html, statusCode: fetched.statusCode) {
            return loginWallResult(title: fetched.title)
        }

        var title = fetched.title
        var extracted = fetched.html.map { extractContent(in: $0) } ?? .empty
        var sourceHTML = fetched.html
        let resolvedKind = kind

        if fetched.httpOK, extracted.text.count < fullTextMinimum, !extracted.isPortalFiltered, render {
            if let rendered = await renderHTML(from: url) {
                if isLoginWall(url: url, title: pageTitle(in: rendered) ?? title, html: rendered, statusCode: 200) {
                    return loginWallResult(title: title ?? pageTitle(in: rendered))
                }
                if title == nil { title = pageTitle(in: rendered) }
                let renderedContent = extractContent(in: rendered)
                if renderedContent.text.count > extracted.text.count || renderedContent.isPortalFiltered {
                    extracted = renderedContent
                    sourceHTML = rendered
                }
            }
        }

        if resolvedKind == .weibo, extracted.text.isEmpty, let html = sourceHTML {
            let description = metaContent(in: html, attribute: "property", value: "og:description")
                ?? metaContent(in: html, attribute: "name", value: "description")
            if let description, !description.isEmpty {
                extracted = ExtractedContent(text: description, fragment: extracted.fragment, isPortalFiltered: false)
            }
        }

        var body = extracted.text
        // 最后一道：万一还有整段数据块漏网，清掉它、别存垃圾。
        // 宁可正文留空（标仅标题/失败、如实告诉用户），也不让客户看到原始 JSON。
        if isDataBlob(body) { body = "" }
        let truncated = body.count > bodyLimit
        if truncated { body = String(body.prefix(bodyLimit)) }

        let displayTitle = cleanedTitle(title)
        let status: ImportStatus
        if body.count >= fullTextMinimum {
            status = .fullText
        } else if displayTitle != nil || !body.isEmpty {
            status = .titleOnly
        } else {
            status = .failed
        }

        let candidates: [AssetCandidate]
        if extracted.isPortalFiltered && body.isEmpty {
            candidates = []
        } else {
            candidates = imageCandidates(
                in: sourceHTML ?? "",
                contentHTML: extracted.fragment,
                baseURL: fetched.finalURL ?? url,
                kind: resolvedKind
            )
        }
        let assets = await NoteAssetStore.download(candidates, referrer: fetched.finalURL ?? url)
        let remark = remark(for: resolvedKind, assets: assets, portalFiltered: extracted.isPortalFiltered && body.isEmpty)

        return ImportedPage(
            title: displayTitle ?? missingTitle,
            body: body,
            status: status,
            sourceKind: resolvedKind,
            bodyTruncated: truncated,
            snapshotRemark: remark,
            assets: assets
        )
    }

    // Canonical comparison only; the original source URL remains untouched.
    static func canonicalURL(_ value: String) -> String {
        guard var parts = URLComponents(string: value) else { return value }
        parts.host = parts.host?.lowercased()
        parts.scheme = parts.scheme?.lowercased()
        parts.fragment = nil
        while parts.path.hasSuffix("/") { parts.path.removeLast() }
        return parts.string ?? value
    }

    static var canRender: Bool {
        #if canImport(WebKit)
        !Bundle.main.bundlePath.hasSuffix(".appex")
        #else
        false
        #endif
    }

    // MARK: - Source routing

    static func classify(_ url: URL) -> NoteSourceKind {
        let host = (url.host ?? "").lowercased()
        if isWeiboHost(host) { return .weibo }
        if isVideoHost(host) || isDirectVideoFile(url) { return .video }
        return .webpage
    }

    private static func isWeiboHost(_ host: String) -> Bool {
        host == "weibo.com" || host.hasSuffix(".weibo.com")
            || host == "weibo.cn" || host.hasSuffix(".weibo.cn")
            || host == "weibo.com.cn" || host.hasSuffix(".weibo.com.cn")
    }

    private static func isVideoHost(_ host: String) -> Bool {
        let markers = [
            "douyin.com", "iesdouyin.com", "tiktok.com",
            "kuaishou.com", "kuaishou.cn", "kwai.com",
            "youtube.com", "youtu.be",
            "bilibili.com", "b23.tv",
            "ixigua.com", "iqiyi.com", "youku.com", "mgtv.com"
        ]
        if host == "v.qq.com" || host.hasSuffix(".v.qq.com") { return true }
        return markers.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    private static func isDirectVideoFile(_ url: URL) -> Bool {
        videoExtensions.contains(url.pathExtension.lowercased())
    }

    private static func fetchVideoPage(from url: URL, allowsRendering: Bool) async -> ImportedPage {
        if isDirectVideoFile(url) {
            let name = url.deletingPathExtension().lastPathComponent
            let title = cleanedTitle(name.removingPercentEncoding ?? name)
            return ImportedPage(
                title: title ?? missingTitle,
                body: "",
                status: title == nil ? .failed : .titleOnly,
                sourceKind: .video
            )
        }

        let fetched = await fetchHTML(from: url)
        var html = fetched.html
        var title = fetched.title
        if (title == nil || description(in: html) == nil), allowsRendering, let rendered = await renderHTML(from: url) {
            html = rendered
            if title == nil { title = pageTitle(in: rendered) }
        }

        let pageHTML = html ?? ""
        let player = youTubePlayerDetails(in: pageHTML)
        title = preferredTitle(from: [player?.title, title, pageTitle(in: pageHTML)].compactMap { $0 })
        let blurb = player?.description ?? description(in: pageHTML) ?? ""
        if isLoginWall(url: fetched.finalURL ?? url, title: title, html: html, statusCode: fetched.statusCode) {
            return loginWallResult(title: title)
        }

        var candidates: [AssetCandidate] = []
        let cover = player?.cover ?? coverImageURL(in: pageHTML, baseURL: fetched.finalURL ?? url)
        if let cover {
            candidates.append(AssetCandidate(sourceURL: cover, kind: .cover))
        }
        let assets = await NoteAssetStore.download(candidates, referrer: fetched.finalURL ?? url)
        let displayTitle = cleanedTitle(title)
        let status: ImportStatus
        if displayTitle != nil && !blurb.isEmpty {
            status = .fullText
        } else if displayTitle != nil || !blurb.isEmpty || !assets.isEmpty {
            status = .titleOnly
        } else {
            status = .failed
        }
        return ImportedPage(
            title: displayTitle ?? missingTitle,
            body: blurb,
            status: status,
            sourceKind: .video,
            snapshotRemark: remark(for: .video, assets: assets),
            assets: assets
        )
    }

    private static func loginWallResult(title: String?) -> ImportedPage {
        let display = cleanedTitle(title)
        let usable = display != nil && !isLoginTitle(display!)
        return ImportedPage(
            title: usable ? display! : missingTitle,
            body: "",
            status: .titleOnly,
            sourceKind: .loginWall,
            snapshotRemark: loginWallRemark
        )
    }

    private static func isLoginWall(url: URL, title: String?, html: String?, statusCode: Int) -> Bool {
        if (401...403).contains(statusCode) { return true }
        let path = url.path.lowercased()
        let host = (url.host ?? "").lowercased()
        let loginPath = path.contains("/login") || path.contains("/signin") || path.contains("/sign-in")
            || path.contains("/passport") || path.contains("/signup") || path.contains("/sign-up")
            || path.contains("/account/login") || host.hasPrefix("login.") || host.hasPrefix("passport.")
            || host.hasPrefix("auth.")
        let titleText = cleanedTitle(title) ?? ""
        let titleLooksLikeLogin = isLoginTitle(titleText)
        let text = html.map { extractContent(in: $0).text } ?? ""
        if loginPath && text.count < fullTextMinimum { return true }
        if titleLooksLikeLogin && text.count < fullTextMinimum { return true }
        if text.count >= fullTextMinimum { return false }
        guard let html else { return false }
        let lowered = html.lowercased()
        let hasPassword = lowered.contains("type=\"password\"") || lowered.contains("type='password'")
        let hasLoginWord = lowered.contains("登录") || lowered.contains("登陆")
            || lowered.contains("sign in") || lowered.contains("log in")
            || lowered.contains("请先登录") || lowered.contains("会员可见")
        return hasPassword && hasLoginWord && text.count < fullTextMinimum
    }

    private static func isLoginTitle(_ title: String) -> Bool {
        let value = title.lowercased()
        let keys = ["登录", "登陸", "登陆", "请先登录", "sign in", "log in", "login", "sign-in"]
        return keys.contains { value == $0 || value.hasPrefix($0 + " ") || value.hasPrefix($0 + " -") || value.hasPrefix($0 + " |") }
    }

    private static func remark(for kind: NoteSourceKind, assets: [ImportedAsset], portalFiltered: Bool = false) -> String {
        var parts: [String] = []
        if kind == .loginWall { parts.append(loginWallRemark) }
        if portalFiltered { parts.append(portalFilteredRemark) }
        if assets.contains(where: { $0.data == nil }) { parts.append(assetsAsLinksRemark) }
        return parts.joined(separator: " ")
    }

    // MARK: - Fetch

    private struct FetchedHTML {
        var html: String?
        var title: String?
        var httpOK: Bool
        var finalURL: URL?
        var statusCode: Int
    }

    private static func fetchHTML(from url: URL) async -> FetchedHTML {
        do {
            var request = URLRequest(url: url)
            request.timeoutInterval = 20
            request.setValue(safariUserAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("text/html,application/xhtml+xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
            request.setValue("zh-CN,zh;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
            let (data, response) = try await URLSession.shared.data(for: request)
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            let finalURL = http?.url ?? url
            if (401...403).contains(status) {
                let html = http.flatMap { decodeHTML(data: data, response: $0) }
                return FetchedHTML(html: html, title: html.flatMap { pageTitle(in: $0) }, httpOK: false, finalURL: finalURL, statusCode: status)
            }
            guard let http, (200..<300).contains(status), !data.isEmpty else {
                return FetchedHTML(html: nil, title: nil, httpOK: false, finalURL: finalURL, statusCode: status)
            }

            let mime = (http.mimeType ?? "").lowercased()
            let looksLikeHTML = mime.isEmpty
                || mime == "text/html"
                || mime == "application/xhtml+xml"
                || mime.hasPrefix("text/")
            guard looksLikeHTML else {
                return FetchedHTML(html: nil, title: nil, httpOK: false, finalURL: finalURL, statusCode: status)
            }

            guard let html = decodeHTML(data: data, response: http) else {
                return FetchedHTML(html: nil, title: nil, httpOK: true, finalURL: finalURL, statusCode: status)
            }
            return FetchedHTML(html: html, title: pageTitle(in: html), httpOK: true, finalURL: finalURL, statusCode: status)
        } catch {
            return FetchedHTML(html: nil, title: nil, httpOK: false, finalURL: url, statusCode: 0)
        }
    }

    private static func renderHTML(from url: URL) async -> String? {
        #if canImport(WebKit)
        await RenderedPageLoader.shared.load(url: url, userAgent: safariUserAgent, timeout: 12)
        #else
        return nil
        #endif
    }

        // MARK: - Charset

    private static let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
        CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))

    private static let gbAliases: Set<String> = [
        "gbk", "gb2312", "gb_2312", "gb_2312-80", "gb2312-80",
        "gb18030", "windows-936", "cp936", "csiso58gb231280", "csgb2312",
        "x-gbk", "chinese"
    ]

    static func decodeHTML(data: Data, response: HTTPURLResponse) -> String? {
        let declared = declaredCharset(in: data, response: response)
        var encodings: [String.Encoding] = []
        func append(_ encoding: String.Encoding?) {
            guard let encoding, !encodings.contains(encoding) else { return }
            encodings.append(encoding)
        }
        append(encoding(forCharset: declared))
        append(.utf8)
        append(gb18030)
        append(.windowsCP1252)
        append(.isoLatin1)
        for encoding in encodings {
            if let html = String(data: data, encoding: encoding) {
                return html
            }
        }
        return nil
    }

    static func encoding(forCharset name: String?) -> String.Encoding? {
        guard let name, !name.isEmpty else { return nil }
        let folded = name.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            .lowercased()
        if gbAliases.contains(folded) { return gb18030 }
        let cfEncoding = CFStringConvertIANACharSetNameToEncoding(folded as CFString)
        guard cfEncoding != kCFStringEncodingInvalidId else { return nil }
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cfEncoding))
    }

    private static func declaredCharset(in data: Data, response: HTTPURLResponse) -> String? {
        if let contentType = response.value(forHTTPHeaderField: "Content-Type"),
           let charset = charset(in: contentType) {
            return charset
        }

        // Map each byte to its Latin-1 scalar so even an incomplete multibyte
        // character at the end of the prefix cannot prevent the ASCII scan.
        let prefix = String(String.UnicodeScalarView(data.prefix(16 * 1024).map {
            UnicodeScalar(Int($0))!
        }))
        for tag in rawMatches(#"<meta\b[^>]*>"#, in: prefix) {
            let attributes = attributes(in: tag)
            if let charset = attributes["charset"], !charset.isEmpty {
                return charset.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if attributes["http-equiv"]?.lowercased() == "content-type",
               let content = attributes["content"],
               let charset = charset(in: content) {
                return charset
            }
        }
        return nil
    }

    private static func charset(in contentType: String) -> String? {
        capture(#"\bcharset\s*=\s*["']?\s*([^\s;"'>]+)"#, in: contentType)
    }

    // MARK: - Title

    private static func pageTitle(in html: String) -> String? {
        var candidates: [String] = []
        func append(_ value: String?) {
            if let title = cleanedTitle(value) { candidates.append(title) }
        }

        append(metaContent(in: html, attribute: "property", value: "og:title"))
        append(metaContent(in: html, attribute: "name", value: "twitter:title"))
        append(youTubePlayerDetails(in: html)?.title)
        append(jsonLDTitles(in: html).first)
        append(metaContent(in: html, attribute: "name", value: "title"))
        append(capture(#"<title\b[^>]*>(.*?)</title\s*>"#, in: html))
        return preferredTitle(from: candidates)
    }

    private static func preferredTitle(from candidates: [String]) -> String? {
        for candidate in candidates {
            let title = stripSiteSuffix(candidate)
            if !isGenericSiteTitle(title) { return title }
        }
        return nil
    }

    private static func stripSiteSuffix(_ title: String) -> String {
        let suffixes = [
            " - YouTube", " | YouTube", " – YouTube", " — YouTube",
            " - 抖音", " - Douyin", " - TikTok", " | TikTok",
            " - 微博", " - Weibo", " - 哔哩哔哩", " - bilibili"
        ]
        for suffix in suffixes where title.hasSuffix(suffix) {
            let trimmed = String(title.dropLast(suffix.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return title
    }

    private static func isGenericSiteTitle(_ title: String) -> Bool {
        let value = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty || value == "-" { return true }
        let generics: Set<String> = [
            "youtube", "- youtube", "douyin", "tiktok", "抖音",
            "微博", "weibo", "bilibili", "哔哩哔哩", "sina visitor system"
        ]
        return generics.contains(value.lowercased())
    }

    private static func cleanedTitle(_ value: String?) -> String? {
        guard let value else { return nil }
        let title = decodeEntities(value)
            .replacingOccurrences(of: #"<[^>]*>"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? nil : title
    }

    // MARK: - Body

    private struct ExtractedContent {
        var text: String
        var fragment: String
        var isPortalFiltered: Bool = false
        static let empty = ExtractedContent(text: "", fragment: "", isPortalFiltered: false)
    }

    static func extractBody(in html: String) -> String {
        extractContent(in: html).text
    }

    private static func extractContent(in html: String) -> ExtractedContent {
        let structured = jsonLDArticleBodies(in: html)
        let cleaned = stripNonContent(html)
        var specificCandidates: [String] = []

        specificCandidates += balancedElements(tag: "article", in: cleaned) { _ in true }
        specificCandidates += balancedElements(tag: "main", in: cleaned) { _ in true }
        for tag in ["div", "section", "article", "main"] {
            specificCandidates += balancedElements(tag: tag, in: cleaned) { openTag in
                hasRoleMain(openTag) || hasContentHint(openTag)
            }
        }
        specificCandidates += structured

        struct ScoredCandidate {
            let text: String
            let html: String
            let score: Int
            let charCount: Int
            let punctCount: Int
            let linkDensity: Double
            let isSpecific: Bool
        }

        func evaluate(_ fragment: String, isSpecific: Bool) -> ScoredCandidate? {
            let rawText = htmlToText(fragment)
            let text = stripMenuLines(stripDataLines(rawText))
            let result = bodyScoreDetails(text, rawText: rawText, html: fragment)
            guard result.score > 0, !text.isEmpty else { return nil }
            return ScoredCandidate(
                text: text,
                html: fragment,
                score: result.score,
                charCount: result.charCount,
                punctCount: result.punctCount,
                linkDensity: result.linkDensity,
                isSpecific: isSpecific
            )
        }

        let scoredSpecific = specificCandidates
            .compactMap { evaluate($0, isSpecific: true) }
            .sorted { $0.score > $1.score }
        let wholePage = evaluate(cleaned, isSpecific: false)

        // 优先采用语义正文容器（<article>/<main>/contentHints/JSON-LD），避免整页超集把边栏和页脚带进来；
        // 仅当语义容器太短（如仅抓住一个推荐卡片）而整页有远更丰富的低链接正文时，才退回整页候选。
        if let bestSpecific = scoredSpecific.first {
            if let whole = wholePage,
               bestSpecific.charCount < fullTextMinimum,
               whole.charCount >= fullTextMinimum,
               whole.linkDensity < 0.25 {
                return ExtractedContent(text: whole.text, fragment: cleaned, isPortalFiltered: false)
            }
            let fragment = bestSpecific.html.contains("<") ? bestSpecific.html : cleaned
            return ExtractedContent(text: bestSpecific.text, fragment: fragment, isPortalFiltered: false)
        }

        if let whole = wholePage {
            return ExtractedContent(text: whole.text, fragment: cleaned, isPortalFiltered: false)
        }

        // 所有候选均未通过链接占比 / 句末标点密度门槛：
        // 若页面本身已有较多可见文本（说明不是空壳 SPA），诚实判定为门户/列表页并拦下，不再把整页导航灌进正文。
        let rawPageChars = nonSpaceCount(htmlToText(cleaned))
        let isPortal = rawPageChars >= fullTextMinimum
        return ExtractedContent(text: "", fragment: "", isPortalFiltered: isPortal)
    }

    /// 数据块（不是文章）：GeoJSON / 地图数据 / JSON 残留。
    /// 维基这类页面会把整张交互地图的数据（坐标、marker-symbol 等）嵌在源码里，
    /// 它比任何一段正文都长，不拦住就会被当成正文存进来——客户看到原始 JSON 会一脸懵逼。
    /// 所以这种内容绝不能当正文：整段是就整段扔，混在正文里就按行清。
    private static func isDataBlob(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 80 else { return false }
        let lower = trimmed.lowercased()
        let markers = ["featurecollection", "\"marker-symbol\"", "\"marker-color\"",
                       "\"marker-size\"", "\"coordinates\"", "\"geometry\"",
                       "\"type\":\"feature", "\"type\": \"feature",
                       "geohack.php?params=", "\"properties\"", "\"features\""]
        let hits = markers.filter { lower.contains($0) }.count
        if hits >= 2 { return true }
        // 注意：数据块不一定以 { 开头（漏出来时常是半截 JSON），所以按特征键 + 标点密度判，不看首字符。
        let jsonChars = trimmed.filter { "{}[]\" :,".contains($0) || $0.isNumber }.count
        let density = Double(jsonChars) / Double(trimmed.count)
        if hits >= 1 && density > 0.30 { return true }
        if density > 0.55 { return true }
        return false
    }

    /// 逐行清掉 JSON / 地图数据残留行（混进正文里的零星 JSON 行），同时保留段落空行。
    /// 自然语言行不会命中：它们不含 JSON 键（"title": 这种带引号冒号的写法）、
    /// 也不全是标点数字；带坐标的正常地理句子（“位于 27°N 86°E”）会保留。
    private static func stripDataLines(_ text: String) -> String {
        let markers = ["marker-symbol", "marker-color", "marker-size",
                       "\"coordinates\"", "\"geometry\"", "featurecollection",
                       "\"type\":\"feature", "\"type\": \"feature", "geohack.php?params=",
                       "\"title\":", "\"description\":", "\"properties\":", "\"features\":", "\"type\":",
                       "geohack", "params=", "_dim:",
                       // 维基引用模板原文的残留：{{ cite journal }}、CS1 maint 这类。
                       // 正常文章正文里不会出现 {{，出现就是模板原文漏进来了。
                       "{{", "}}", "cs1 maint"]
        let kept = text.components(separatedBy: .newlines).compactMap { line -> String? in
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { return "" }
            let lower = t.lowercased()
            if markers.contains(where: { lower.contains($0) }) { return nil }
            // 一行几乎全是 JSON 标点、坐标数字、且含引号/括号 → 扔掉。
            if t.count >= 20 {
                let jsonChars = t.filter { "{}[]\" :,".contains($0) || $0.isNumber || $0 == "." || $0 == "-" }.count
                if Double(jsonChars) / Double(t.count) > 0.60 && (t.contains("\"") || t.contains("{") || t.contains("[")) { return nil }
            }
            return t
        }
        return collapseBlankLines(kept)
    }

    private static let uiChromeLines: Set<String> = [
        "首页", "返回首页", "返回顶部", "回到顶部", "上一页", "下一页", "尾页", "上一篇", "下一篇",
        "查看更多", "展开全文", "阅读全文", "收起", "分享", "分享到", "微信扫码", "扫一扫",
        "发表评论", "查看评论", "热门评论", "全部评论", "相关推荐", "相关阅读", "相关文章",
        "猜你喜欢", "热门推荐", "精彩推荐", "编辑推荐", "点击下载", "立即下载", "免费下载",
        "客户端", "下载客户端", "公众号", "小程序", "登录", "注册", "退出登录", "忘记密码",
        "收藏", "点赞", "转发", "评论", "举报", "投诉", "广告", "跳过广告", "友情链接", "网站地图",
        "关于我们", "联系我们", "加入我们", "招聘信息", "隐私政策", "用户协议", "免责声明",
        "back to top", "read more", "load more", "show more", "sign up", "log in", "sign in",
        "share", "print", "subscribe", "next page", "previous page", "home",
        "loading", "loading...", "加载中", "加载中...", "加载中…",
        "jump to content", "jump to navigation", "jump to search",
        "toggle the table of contents", "main menu", "personal tools", "views", "tools"
    ]

    /// 清洗混进正文中的导航栏、游戏/条目词串、分页与页脚菜单行，同时保留段落空行。
    static func stripMenuLines(_ text: String) -> String {
        let kept = text.components(separatedBy: .newlines).compactMap { line -> String? in
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { return "" }
            let strippedBullet = t.hasPrefix("• ") ? String(t.dropFirst(2)).trimmingCharacters(in: .whitespaces) : t
            let lower = strippedBullet.lowercased()
            if uiChromeLines.contains(lower) { return nil }
            if NoteTextQuality.isMenuOrLinkNoise(strippedBullet) { return nil }
            // 纯分页/页码行与独立计数行（如「第 1 页 共 10 页」「0 人评论」）
            if strippedBullet.count < 40,
               realSentencePunctCount(in: strippedBullet) == 0,
               (lower.contains("上一页") || lower.contains("下一页")
                || lower.range(of: #"^第\s*\d+\s*页"#, options: .regularExpression) != nil
                || lower.range(of: #"^\d+\s*人(?:评论|参与|赞|点赞|收藏|阅读|看过)$"#, options: .regularExpression) != nil) {
                return nil
            }
            return t
        }
        return collapseBlankLines(kept)
    }

    private static func collapseBlankLines(_ lines: [String]) -> String {
        var result: [String] = []
        var previousBlank = true
        for line in lines {
            if line.isEmpty {
                if !previousBlank {
                    result.append("")
                    previousBlank = true
                }
            } else {
                result.append(line)
                previousBlank = false
            }
        }
        while result.last == "" { result.removeLast() }
        return result.joined(separator: "\n")
    }

    private static let contentHints: Set<String> = [
        "article", "article-body", "article-content", "articlebody", "article_body", "article_content",
        "art_content", "article-main", "post-article",
        "post-content", "post-body", "post_content", "post_body", "entry-content", "entry-body",
        "rich_media", "rich_media_content", "rich_media_area_primary", "js_content", "img-content",
        "post-richtext", "richtext", "wysiwyg", "main-content", "maincontent",
        "story-body", "storybody", "content-body", "contentbody", "article__content",
        "news-content", "newscontent", "text-content", "textcontent", "article-text",
        "mid2l_con", "mid2l_ctt", "markdown-body", "prose", "mw-parser-output"
    ]

    private static let noiseHints: [String] = [
        "nav", "menu", "sidebar", "footer", "header", "comment", "cookie",
        "share", "social", "advert", "advertisement", "adsense", "sponsor",
        "recommend", "related", "copyright", "breadcrumb", "breadcrumbs", "toolbar", "popup",
        "modal", "subscribe", "subscription", "login", "signup", "pagination", "pager", "pages",
        "widget", "hotnews", "hot-news", "sidebar-ad", "ad-slot", "adslot", "adbox", "ad-box",
        "topbar", "top-bar", "topnav", "top-nav", "subnav", "sub-nav", "navbar", "nav-bar",
        "foot", "bottom", "flink", "friendlink", "friend-link", "sitemap",
        "ranking", "ranklist", "hotlist", "hot-list", "gamelist", "game-list",
        "taglist", "tag-list", "catlist", "cat-list", "sharebox", "share-box",
        "commentbox", "comment-box", "relatenews", "relate-news", "recommend-list",
        "banner", "float-bar", "fixed-bar", "navbox", "catlinks", "mw-navigation", "mw-jump-link"
    ]

    private static func hasRoleMain(_ openTag: String) -> Bool {
        let attrs = attributes(in: openTag)
        return attrs["role"]?.lowercased() == "main"
    }

    private static func hasContentHint(_ openTag: String) -> Bool {
        let attrs = attributes(in: openTag)
        let tokens = tokens(from: attrs["id"])
            .union(tokens(from: attrs["class"]))
            .union(tokens(from: attrs["itemprop"]))
        if tokens.contains("articlebody") || tokens.contains("article-body") { return true }
        return !tokens.isDisjoint(with: contentHints)
    }

    private static func tokens(from value: String?) -> Set<String> {
        guard let value, !value.isEmpty else { return [] }
        let parts = value.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "-" && $0 != "_" }
        return Set(parts.map(String.init))
    }

    private static func stripNonContent(_ html: String) -> String {
        var content = html.replacingOccurrences(of: "(?is)<!--.*?-->", with: "", options: .regularExpression)
        for tag in ["script", "style", "noscript", "iframe", "object", "embed", "svg", "canvas", "form"] {
            content = remove(tag: tag, in: content)
        }
        for tag in ["nav", "menu", "header", "footer", "aside", "head"] {
            content = remove(tag: tag, in: content)
        }
        for tag in ["div", "section", "aside", "ul", "table"] {
            let noisy = balancedElements(tag: tag, in: content) { openTag in
                isNoisy(openTag)
            }
            for fragment in noisy {
                if let range = content.range(of: fragment) {
                    // Remove the inner fragment; the wrapper tags will be dropped later.
                    content.replaceSubrange(range, with: "")
                }
            }
        }
        // 参考文献列表不是正文：维基的 <ol class="references"> / <div class="reflist">
        // 是来源清单，混进正文会带出 {{ cite journal }}、CS1 maint 这类原始标记，
        // 还会把 doi、pmid、archived 这类词带进自动标签。
        for tag in ["ol", "div"] {
            let refs = balancedElements(tag: tag, in: content) { openTag in
                let attrs = attributes(in: openTag)
                let tokens = tokens(from: attrs["class"]).union(tokens(from: attrs["id"]))
                return tokens.contains("references") || tokens.contains("reflist")
            }
            for fragment in refs {
                if let range = content.range(of: fragment) {
                    content.replaceSubrange(range, with: "")
                }
            }
        }
        content = stripLinkHeavyLists(in: content)
        return content
    }

    /// 剥离高链接密度的导航/游戏/条目列表 <ul>（链接占比 > 65% 且缺少非链接自然句），
    /// 保留正文里有完整叙述句的普通要点列表（如维基生平条目或文章清单）。
    private static func stripLinkHeavyLists(in html: String) -> String {
        var content = html
        let lists = balancedElements(tag: "ul", in: content) { openTag in
            !hasContentHint(openTag) && !hasRoleMain(openTag)
        }
        for fragment in lists {
            let plain = plainTextCompact(fragment)
            let totalChars = nonSpaceCount(plain)
            guard totalChars >= 16 else { continue }
            let rawLinks = rawMatches(#"(?is)<a\b[^>]*>.*?</a\s*>"#, in: fragment).joined(separator: " ")
            let linkChars = nonSpaceCount(plainTextCompact(rawLinks))
            let density = Double(linkChars) / Double(max(totalChars, 1))
            if density > 0.65 {
                let nonLinkHTML = fragment.replacingOccurrences(
                    of: #"(?is)<a\b[^>]*>.*?</a\s*>"#,
                    with: " ",
                    options: .regularExpression
                )
                let nonLinkText = plainTextCompact(nonLinkHTML)
                let nonLinkPunct = realSentencePunctCount(in: nonLinkText)
                if nonLinkPunct == 0 || nonSpaceCount(nonLinkText) < 50 {
                    if let range = content.range(of: fragment) {
                        content.replaceSubrange(range, with: "")
                    }
                }
            }
        }
        return content
    }

    private static func plainTextCompact(_ html: String) -> String {
        let stripped = html.replacingOccurrences(of: #"<(?:"[^"]*"|'[^']*'|[^>"'])*>"#, with: " ", options: .regularExpression)
        return decodeEntities(stripped)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isNoisy(_ openTag: String) -> Bool {
        if hasContentHint(openTag) || hasRoleMain(openTag) { return false }
        let attrs = attributes(in: openTag)
        let tokens = tokens(from: attrs["id"]).union(tokens(from: attrs["class"]))
        for token in tokens {
            for hint in noiseHints {
                if token == hint
                    || token.hasPrefix(hint + "-") || token.hasSuffix("-" + hint)
                    || token.hasPrefix(hint + "_") || token.hasSuffix("_" + hint) {
                    return true
                }
            }
        }
        return false
    }

    private static func remove(tag: String, in html: String) -> String {
        let pieces = balancedElements(tag: tag, in: html) { _ in true }
        var content = html
        for inner in pieces {
            // Drop the entire element, including its open and close tags, by
            // locating a unique inner occurrence and expanding to the tags.
            if let range = content.range(of: inner) {
                let start = content[..<range.lowerBound]
                let end = content[range.upperBound...]
                let open = start.range(of: "<\(tag)", options: [.backwards, .caseInsensitive])
                let close = end.range(of: "</\(tag)", options: [.caseInsensitive])
                if let open, let close {
                    let closeEnd = end[close.upperBound...].firstIndex(of: ">")
                    if let closeEnd {
                        content.removeSubrange(open.lowerBound..<end.index(after: closeEnd))
                    } else {
                        content.replaceSubrange(range, with: "")
                    }
                } else {
                    content.replaceSubrange(range, with: "")
                }
            }
        }
        if let expression = try? NSRegularExpression(
            pattern: "<\(tag)\\b[^>]*(?:/>|>.*?</\(tag)\\s*>)",
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        ) {
            content = expression.stringByReplacingMatches(
                in: content, range: NSRange(content.startIndex..., in: content), withTemplate: ""
            )
        }
        return content
    }

    private static func jsonLDArticleBodies(in html: String) -> [String] {
        guard let expression = try? NSRegularExpression(
            pattern: #"<script\b[^>]*type\s*=\s*["']application/ld\+json["'][^>]*>(.*?)</script\s*>"#,
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        ) else { return [] }
        let ns = html as NSString
        var bodies: [String] = []
        for match in expression.matches(in: html, range: NSRange(location: 0, length: ns.length)) where match.numberOfRanges > 1 {
            let json = ns.substring(with: match.range(at: 1))
            collectArticleBodies(fromJSON: json, into: &bodies)
        }
        return bodies
    }

    private static func collectArticleBodies(fromJSON json: String, into bodies: inout [String]) {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) else { return }
        collectArticleBodies(from: object, into: &bodies)
    }

    private static func collectArticleBodies(from object: Any, into bodies: inout [String]) {
        if let array = object as? [Any] {
            array.forEach { collectArticleBodies(from: $0, into: &bodies) }
            return
        }
        guard let dict = object as? [String: Any] else { return }
        if let graph = dict["@graph"] {
            collectArticleBodies(from: graph, into: &bodies)
        }
        if let body = dict["articleBody"] as? String {
            let text = decodeEntities(body).trimmingCharacters(in: .whitespacesAndNewlines)
            if text.count >= 80 { bodies.append(text) }
        }
        for value in dict.values {
            if value is [String: Any] || value is [Any] {
                collectArticleBodies(from: value, into: &bodies)
            }
        }
    }

    /// HTML 转纯文本：段落间保留 \n\n 空行（不再黏成字墙）；
    /// 标题前留 \n\n、标题后留单 \n，兼顾阅读排版与详情页大纲启发式识别（headings 检查下一行长度 > 40）。
    private static func htmlToText(_ html: String) -> String {
        var text = html
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        text = text.replacingOccurrences(of: "(?is)<br\\s*/?>", with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(?is)<h[1-6]\b[^>]*>"#, with: "\n\n", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(?is)</h[1-6]\s*>\s*"#, with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(
            of: #"(?is)</(?:p|blockquote|figcaption|pre)\s*>"#,
            with: "\n\n",
            options: .regularExpression
        )
        text = text.replacingOccurrences(
            of: #"(?is)</(?:div|section|article|main|li|tr|dt|dd)\s*>"#,
            with: "\n",
            options: .regularExpression
        )
        text = text.replacingOccurrences(of: #"(?is)<li\b[^>]*>"#, with: "\n• ", options: .regularExpression)
        // 去标签要跳过引号里的 >：有的标签属性值里嵌着整块 JSON（比如维基地图的 data-mw），
        // 里面含 >（如 <br> 的 >），<[^>]+> 会在那提前断开、把后面的 JSON 当正文漏出来。
        text = text.replacingOccurrences(of: #"<(?:"[^"]*"|'[^']*'|[^>"'])*>"#, with: " ", options: .regularExpression)
        text = decodeEntities(text)

        var seen = Set<String>()
        var normalizedLines: [String] = []
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty {
                normalizedLines.append("")
            } else if seen.insert(line).inserted {
                normalizedLines.append(line)
            }
        }

        // 对使用 <div> / <section> 排段的文章（如部分公众号），在完整长自然段后补段落空行；
        // 短标题行与连续项目符号列表保持单换行紧凑。
        var paragraphed: [String] = []
        for idx in normalizedLines.indices {
            let current = normalizedLines[idx]
            paragraphed.append(current)
            guard !current.isEmpty, idx + 1 < normalizedLines.count else { continue }
            let next = normalizedLines[idx + 1]
            guard !next.isEmpty else { continue }
            let isBulletPair = current.hasPrefix("• ") && next.hasPrefix("• ")
            let endsWithSentencePunct = current.last.map { "。！？；.!?;".contains($0) } ?? false
            if !isBulletPair && (current.count >= 45 || (current.count >= 24 && endsWithSentencePunct)) {
                paragraphed.append("")
            }
        }
        return collapseBlankLines(paragraphed)
    }

    private static func nonSpaceCount(_ text: String) -> Int {
        text.reduce(0) { $0 + ($1.isWhitespace ? 0 : 1) }
    }

    /// 统计真实句末标点数量，排除小数点（9.5）、版本号（v2.0）和域名（gamersky.com）中的点号。
    private static func realSentencePunctCount(in text: String) -> Int {
        let chars = Array(text)
        var count = 0
        for i in chars.indices {
            let ch = chars[i]
            if "。！？；!?;".contains(ch) {
                count += 1
            } else if ch == "." {
                let prevIsAlphaNum = i > 0 && (chars[i - 1].isLetter || chars[i - 1].isNumber)
                let nextIsAlphaNum = i + 1 < chars.count && (chars[i + 1].isLetter || chars[i + 1].isNumber)
                if !(prevIsAlphaNum && nextIsAlphaNum) {
                    count += 1
                }
            }
        }
        return count
    }

    private static func bodyScoreDetails(
        _ text: String,
        rawText: String,
        html: String
    ) -> (score: Int, charCount: Int, punctCount: Int, linkDensity: Double) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let charCount = nonSpaceCount(trimmed)
        if charCount < 80 { return (0, charCount, 0, 0) }
        // 数据块（GeoJSON / 地图数据）再长也不当正文。
        if isDataBlob(trimmed) { return (0, charCount, 0, 0) }

        let density: Double
        if html.contains("<") {
            let rawLinks = rawMatches(#"(?is)<a\b[^>]*>.*?</a\s*>"#, in: html).joined(separator: " ")
            let linkChars = nonSpaceCount(plainTextCompact(rawLinks))
            let rawChars = max(nonSpaceCount(rawText), charCount)
            density = Double(linkChars) / Double(max(rawChars, 1))
        } else {
            density = 0
        }
        // 硬门槛 1：超链接文字占比 > 50% 直接判为门户/导航/链接农场，不再按正文存。
        if density > 0.50 { return (0, charCount, 0, density) }

        // 硬门槛 2：句末标点密度判据——拦截全由短标题/栏目/游戏列表堆砌的非正文页。
        let punct = realSentencePunctCount(in: trimmed)
        let punctPer1000 = Double(punct) * 1000.0 / Double(max(charCount, 1))
        if charCount >= 180 && punct == 0 { return (0, charCount, punct, density) }
        if charCount >= 320 && punctPer1000 < 3.0 { return (0, charCount, punct, density) }
        if density > 0.35 && punctPer1000 < 5.0 { return (0, charCount, punct, density) }

        var score = charCount + punct * 40
        if density > 0.35 { score /= 2 }
        return (score, charCount, punct, density)
    }

    private static func bodyScore(_ text: String, html: String) -> Int {
        bodyScoreDetails(text, rawText: text, html: html).score
    }

    // MARK: - HTML helpers

    private static func balancedElements(tag: String, in html: String, matching match: (String) -> Bool) -> [String] {
        guard let open = try? NSRegularExpression(pattern: "<\(tag)\\b[^>]*>", options: [.caseInsensitive]),
              let close = try? NSRegularExpression(pattern: "</\(tag)\\s*>", options: [.caseInsensitive]) else {
            return []
        }
        let ns = html as NSString
        let full = NSRange(location: 0, length: ns.length)
        var results: [String] = []
        var occupied = IndexSet()
        for openMatch in open.matches(in: html, range: full) {
            let range = openMatch.range
            if occupied.contains(integersIn: range.location..<range.location + range.length) { continue }
            let openTag = ns.substring(with: range)
            if openTag.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("/>") { continue }
            if !match(openTag) { continue }
            var depth = 1
            var position = range.location + range.length
            while position < ns.length, depth > 0 {
                let rest = NSRange(location: position, length: ns.length - position)
                let nextOpen = open.firstMatch(in: html, range: rest)
                let nextClose = close.firstMatch(in: html, range: rest)
                if let nextClose, nextOpen == nil || nextClose.range.location <= nextOpen!.range.location {
                    depth -= 1
                    if depth == 0 {
                        let inner = NSRange(
                            location: range.location + range.length,
                            length: nextClose.range.location - (range.location + range.length)
                        )
                        if inner.length > 0 { results.append(ns.substring(with: inner)) }
                        occupied.insert(integersIn: range.location..<nextClose.range.location + nextClose.range.length)
                        break
                    }
                    position = nextClose.range.location + nextClose.range.length
                } else if let nextOpen {
                    depth += 1
                    position = nextOpen.range.location + nextOpen.range.length
                } else {
                    break
                }
            }
        }
        return results
    }

    private static func attributes(in tag: String) -> [String: String] {
        let pattern = #"([^\s=<>/]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))"#
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return [:] }
        var attributes: [String: String] = [:]
        for match in expression.matches(in: tag, range: NSRange(tag.startIndex..., in: tag)) {
            guard let nameRange = Range(match.range(at: 1), in: tag) else { continue }
            for index in 2...4 {
                if let valueRange = Range(match.range(at: index), in: tag) {
                    attributes[String(tag[nameRange]).lowercased()] = String(tag[valueRange])
                    break
                }
            }
        }
        return attributes
    }

    private static func capture(_ pattern: String, in text: String) -> String? {
        guard let expression = try? NSRegularExpression(
            pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]),
              let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    private static func rawMatches(_ pattern: String, in text: String) -> [String] {
        guard let expression = try? NSRegularExpression(
            pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return [] }
        return expression.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            guard let range = Range($0.range, in: text) else { return nil }
            return String(text[range])
        }
    }

    private static func decodeEntities(_ value: String) -> String {
        var title = value
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&nbsp;", with: " ")
        if let expression = try? NSRegularExpression(pattern: #"&#(?:[xX]([0-9a-fA-F]+)|([0-9]+));"#) {
            // Replace backwards so earlier UTF-16 ranges remain valid.
            let matches = expression.matches(in: title, range: NSRange(title.startIndex..., in: title))
            for match in matches.reversed() {
                let isHex = match.range(at: 1).location != NSNotFound
                guard let digitsRange = Range(match.range(at: isHex ? 1 : 2), in: title),
                      let number = UInt32(title[digitsRange], radix: isHex ? 16 : 10),
                      let scalar = UnicodeScalar(number),
                      let range = Range(match.range, in: title) else { continue }
                title.replaceSubrange(range, with: String(Character(scalar)))
            }
        }
        return title
    }
    // MARK: - Metadata and images

    private static func description(in html: String?) -> String? {
        guard let html, !html.isEmpty else { return nil }
        if let fromPlayer = youTubePlayerDetails(in: html)?.description, !fromPlayer.isEmpty {
            return fromPlayer
        }
        let values = [
            metaContent(in: html, attribute: "property", value: "og:description"),
            metaContent(in: html, attribute: "name", value: "twitter:description"),
            metaContent(in: html, attribute: "name", value: "description")
        ].compactMap { cleanedTitle($0) }
        return values.first
    }

    private static func metaContent(in html: String, attribute: String, value: String) -> String? {
        let tags = rawMatches(#"<meta\b[^>]*>"#, in: html).map { attributes(in: $0) }
        for attrs in tags where attrs[attribute]?.lowercased() == value {
            if let content = attrs["content"], let cleaned = cleanedTitle(content) {
                return cleaned
            }
        }
        return nil
    }

    private static func coverImageURL(in html: String, baseURL: URL) -> URL? {
        if let cover = youTubePlayerDetails(in: html)?.cover { return cover }
        let keys = [("property", "og:image"), ("name", "twitter:image"), ("itemprop", "image")]
        for (attribute, value) in keys {
            if let content = metaContent(in: html, attribute: attribute, value: value),
               let url = resolvedURL(content, baseURL: baseURL), isDownloadableImage(url) {
                return url
            }
        }
        return nil
    }

    private struct PlayerDetails {
        var title: String?
        var description: String?
        var cover: URL?
    }

    private static func youTubePlayerDetails(in html: String) -> PlayerDetails? {
        guard html.contains("ytInitialPlayerResponse") || html.contains("ytInitialData") else { return nil }
        let objects = [jsonObject(after: "ytInitialPlayerResponse", in: html),
                       jsonObject(after: "ytInitialData", in: html)].compactMap { $0 }
        var title: String?
        var description: String?
        var cover: URL?
        for object in objects {
            if let details = findDictionary(named: "videoDetails", in: object) {
                if title == nil { title = details["title"] as? String }
                if description == nil { description = details["shortDescription"] as? String }
                if cover == nil, let thumb = details["thumbnail"] as? [String: Any],
                   let thumbs = thumb["thumbnails"] as? [[String: Any]] {
                    let urls = thumbs.compactMap { $0["url"] as? String }
                    if let last = urls.last { cover = URL(string: last) }
                }
            }
        }
        if title == nil && description == nil && cover == nil { return nil }
        return PlayerDetails(title: cleanedTitle(title), description: cleanedTitle(description), cover: cover)
    }

    private static func jsonLDTitles(in html: String) -> [String] {
        guard let expression = try? NSRegularExpression(
            pattern: #"<script\b[^>]*type\s*=\s*["']application/ld\+json["'][^>]*>(.*?)</script\s*>"#,
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        ) else { return [] }
        let ns = html as NSString
        var titles: [String] = []
        for match in expression.matches(in: html, range: NSRange(location: 0, length: ns.length)) where match.numberOfRanges > 1 {
            let json = ns.substring(with: match.range(at: 1))
            guard let data = json.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) else { continue }
            collectTitles(from: object, into: &titles)
        }
        return titles
    }

    private static func collectTitles(from object: Any, into titles: inout [String]) {
        if let array = object as? [Any] {
            array.forEach { collectTitles(from: $0, into: &titles) }
            return
        }
        guard let dict = object as? [String: Any] else { return }
        if let graph = dict["@graph"] { collectTitles(from: graph, into: &titles) }
        for key in ["headline", "name", "title"] {
            if let value = dict[key] as? String, let title = cleanedTitle(value) {
                titles.append(title)
            }
        }
        for value in dict.values {
            if value is [String: Any] || value is [Any] {
                collectTitles(from: value, into: &titles)
            }
        }
    }

    private static func jsonObject(after marker: String, in html: String) -> Any? {
        guard let range = html.range(of: marker) else { return nil }
        let rest = html[range.upperBound...]
        guard let equal = rest.firstIndex(of: "=") else { return nil }
        guard let start = rest[equal...].firstIndex(of: "{") else { return nil }
        var depth = 0
        var inString = false
        var escape = false
        var end = start
        var index = start
        while index < rest.endIndex {
            let ch = rest[index]
            if inString {
                if escape { escape = false }
                else if ch == "\\" { escape = true }
                else if ch == "\"" { inString = false }
            } else {
                if ch == "\"" { inString = true }
                else if ch == "{" { depth += 1 }
                else if ch == "}" {
                    depth -= 1
                    if depth == 0 {
                        end = index
                        break
                    }
                }
            }
            index = rest.index(after: index)
        }
        guard depth == 0 else { return nil }
        let json = String(rest[start...end])
        return try? JSONSerialization.jsonObject(with: Data(json.utf8))
    }

    private static func findDictionary(named name: String, in object: Any) -> [String: Any]? {
        if let dict = object as? [String: Any] {
            if let match = dict[name] as? [String: Any] { return match }
            for value in dict.values {
                if let found = findDictionary(named: name, in: value) { return found }
            }
        } else if let array = object as? [Any] {
            for value in array {
                if let found = findDictionary(named: name, in: value) { return found }
            }
        }
        return nil
    }

    private static func imageCandidates(
        in pageHTML: String,
        contentHTML: String,
        baseURL: URL,
        kind: NoteSourceKind
    ) -> [AssetCandidate] {
        if kind == .loginWall { return [] }
        var candidates: [AssetCandidate] = []
        var seen = Set<String>()

        func append(_ url: URL, kind assetKind: NoteAssetKind) {
            let key = url.absoluteString
            guard !seen.contains(key), isDownloadableImage(url) else { return }
            seen.insert(key)
            candidates.append(AssetCandidate(sourceURL: url, kind: assetKind))
        }

        if kind == .video {
            if let cover = coverImageURL(in: pageHTML, baseURL: baseURL) {
                append(cover, kind: .cover)
            }
            return Array(candidates.prefix(maxImageCandidates))
        }

        let source = contentHTML.isEmpty ? stripNonContent(pageHTML) : contentHTML
        for tag in rawMatches(#"(?is)<img\b[^>]*>"#, in: source) {
            if isDecorativeImage(tag) { continue }
            if let url = imageURL(from: tag, baseURL: baseURL) {
                append(url, kind: .image)
            }
        }
        if kind == .weibo, let cover = coverImageURL(in: pageHTML, baseURL: baseURL) {
            append(cover, kind: .image)
        }
        return Array(candidates.prefix(maxImageCandidates))
    }

    private static func imageURL(from tag: String, baseURL: URL) -> URL? {
        let attrs = attributes(in: tag)
        var raw: String?
        if let srcset = attrs["srcset"] ?? attrs["data-srcset"], let picked = largestSrcset(srcset) {
            raw = picked
        }
        for key in ["data-src", "data-original", "data-lazy-src", "data-url", "data-actualsrc", "src"] {
            if raw == nil, let value = attrs[key], !value.isEmpty { raw = value }
        }
        guard let raw else { return nil }
        return resolvedURL(raw, baseURL: baseURL)
    }

    private static func largestSrcset(_ srcset: String) -> String? {
        var best: (url: String, score: Double) = ("", -1)
        for item in srcset.split(separator: ",") {
            let parts = item.split { $0.isWhitespace }.map(String.init).filter { !$0.isEmpty }
            guard let url = parts.first else { continue }
            var score = 1.0
            if let descriptor = parts.dropFirst().first {
                if descriptor.hasSuffix("w"), let width = Double(descriptor.dropLast()) {
                    score = width
                } else if descriptor.hasSuffix("x"), let scale = Double(descriptor.dropLast()) {
                    score = scale * 1000
                }
            }
            if score > best.score { best = (url, score) }
        }
        return best.score >= 0 ? best.url : nil
    }

    private static func isDecorativeImage(_ tag: String) -> Bool {
        let attrs = attributes(in: tag)
        func dimension(_ keys: [String]) -> Int? {
            for key in keys {
                if let value = attrs[key]?.replacingOccurrences(of: "px", with: ""),
                   let number = Int(value) {
                    return number
                }
            }
            return nil
        }
        let width = dimension(["width", "data-width"])
        let height = dimension(["height", "data-height"])
        if let width, let height, width > 0, height > 0, max(width, height) < 64 {
            return true
        }
        let haystack = (
            (attrs["class"] ?? "") + " " + (attrs["id"] ?? "") + " " +
            (attrs["alt"] ?? "") + " " + (attrs["src"] ?? "") + " " + (attrs["data-src"] ?? "")
        ).lowercased()
        let noise = ["favicon", "sprite", "spacer", "pixel", "emoji", "badge", "icon"]
        if noise.contains(where: { haystack.contains($0) }) { return true }
        if haystack.contains("/ad/") || haystack.contains("/ads/") || haystack.contains("advert") {
            return true
        }
        if (haystack.contains("logo") || haystack.contains("avatar")) && (width ?? 0) < 128 && (height ?? 0) < 128 {
            return true
        }
        return false
    }

    private static func resolvedURL(_ raw: String, baseURL: URL) -> URL? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty,
              !value.lowercased().hasPrefix("javascript:"),
              !value.lowercased().hasPrefix("data:") else { return nil }
        return URL(string: value, relativeTo: baseURL)?.absoluteURL
    }

    private static func isDownloadableImage(_ url: URL) -> Bool {
        if videoExtensions.contains(url.pathExtension.lowercased()) { return false }
        let ext = url.pathExtension.lowercased()
        if ["svg", "ico", "css", "js", "html", "htm", "mp3", "pdf"].contains(ext) { return false }
        let scheme = url.scheme?.lowercased() ?? ""
        return scheme == "http" || scheme == "https"
    }


}

#if canImport(WebKit)
@MainActor
private final class RenderedPageLoader: NSObject, WKNavigationDelegate {
    static let shared = RenderedPageLoader()

    private let webView: WKWebView
    #if os(macOS)
    private let hostWindow: NSWindow
    #endif
    private var queue: [Job] = []
    private var current: Job?
    private var generation = 0
    private var lastHTML: String?
    private var bestBodyTextLen = -1
    private var timeoutTask: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?

    private struct Job {
        let url: URL
        let timeout: TimeInterval
        let continuation: CheckedContinuation<String?, Never>
    }

    private struct PageSnapshot: Decodable {
        let href: String
        let ready: String
        let bodyTextLen: Int
        let bodySample: String
        let hasMainContainer: Bool
        let mainTextLen: Int
        let htmlLen: Int
        let html: String
    }

    private static let snapshotScript = """
    (function() {
      var href = (window.location && window.location.href) ? window.location.href : '';
      var ready = document.readyState || '';
      var bodyText = (document.body && document.body.innerText) ? document.body.innerText.trim() : '';
      var mainEl = document.querySelector('article, main, [role="main"], .rich_media_content, #js_content, .mw-parser-output, .markdown-body');
      var mainText = (mainEl && mainEl.innerText) ? mainEl.innerText.trim() : '';
      var html = document.documentElement ? document.documentElement.outerHTML : '';
      return JSON.stringify({
        href: href,
        ready: ready,
        bodyTextLen: bodyText.length,
        bodySample: bodyText.slice(0, 320),
        hasMainContainer: Boolean(mainEl),
        mainTextLen: mainText.length,
        htmlLen: html.length,
        html: html
      });
    })()
    """

    private static func isShellPlaceholder(sample: String, bodyTextLen: Int) -> Bool {
        guard bodyTextLen < 450 else { return false }
        let lower = sample.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.isEmpty { return true }
        if ["loading", "loading...", "loading…", "加载中", "加载中...", "加载中…"].contains(lower) {
            return true
        }
        let markers = [
            "requires javascript", "enable javascript", "turn on javascript",
            "javascript is required", "javascript is disabled", "without javascript",
            "请开启 javascript", "请启用 javascript", "需要启用 javascript", "需要开启 javascript",
            "please wait"
        ]
        return markers.contains { lower.contains($0) }
    }

    private override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        #if os(iOS) || os(visionOS)
        configuration.allowsInlineMediaPlayback = false
        configuration.allowsAirPlayForMediaPlayback = false
        #endif
        configuration.userContentController.addUserScript(
            WKUserScript(
                source: """
                document.addEventListener('DOMContentLoaded', function() {
                  document.querySelectorAll('video, audio').forEach(function(el) {
                    el.autoplay = false;
                    el.pause();
                    el.removeAttribute('autoplay');
                    el.preload = 'none';
                  });
                });
                """,
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: false
            )
        )
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768), configuration: configuration)
        self.webView = view
        #if os(macOS)
        let window = NSWindow(
            contentRect: NSRect(x: -4000, y: -4000, width: 1024, height: 768),
            styleMask: [.borderless],
            backing: .buffered,
            defer: true
        )
        window.isReleasedWhenClosed = false
        window.isExcludedFromWindowsMenu = true
        window.collectionBehavior = [.ignoresCycle, .transient, .stationary]
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 1024, height: 768))
        window.contentView = host
        host.addSubview(view)
        view.frame = host.bounds
        view.autoresizingMask = [.width, .height]
        self.hostWindow = window
        #endif
        super.init()
        webView.navigationDelegate = self
    }

    func load(url: URL, userAgent: String, timeout: TimeInterval) async -> String? {
        await withCheckedContinuation { continuation in
            queue.append(Job(url: url, timeout: timeout, continuation: continuation))
            webView.customUserAgent = userAgent
            pump()
        }
    }

    private func pump() {
        guard current == nil, let job = queue.first else { return }
        queue.removeFirst()
        current = job
        lastHTML = nil
        bestBodyTextLen = -1
        generation += 1
        let token = generation
        webView.stopLoading()
        webView.load(URLRequest(url: job.url, timeoutInterval: job.timeout))
        timeoutTask = Task { [weak self] in
            let nanoseconds = UInt64(job.timeout * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanoseconds)
            self?.finish(token: token, html: self?.lastHTML)
        }
        startPolling(token: token)
    }

    private func startPolling(token: Int) {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            var lastSignature: (bodyLen: Int, mainLen: Int, htmlLen: Int) = (-1, -1, -1)
            var stableRounds = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard let self, self.generation == token, self.current != nil else { return }
                guard let snapshot = await self.snapshotPage() else { continue }
                let lowerHref = snapshot.href.lowercased()
                // 跳过尚未切离 about:blank 或空文档的过渡快照，避免把空壳提前收工。
                guard !lowerHref.isEmpty, lowerHref != "about:blank", !snapshot.html.isEmpty else {
                    stableRounds = 0
                    continue
                }
                if snapshot.bodyTextLen >= self.bestBodyTextLen {
                    self.bestBodyTextLen = snapshot.bodyTextLen
                    self.lastHTML = snapshot.html
                }

                // 仍是 JS 壳子占位文案（如「This page requires JavaScript」）或文档尚在 loading，绝不提前收工。
                if snapshot.ready == "loading"
                    || Self.isShellPlaceholder(sample: snapshot.bodySample, bodyTextLen: snapshot.bodyTextLen) {
                    stableRounds = 0
                    lastSignature = (snapshot.bodyTextLen, snapshot.mainTextLen, snapshot.htmlLen)
                    continue
                }

                let signature = (snapshot.bodyTextLen, snapshot.mainTextLen, snapshot.htmlLen)
                if signature == lastSignature {
                    stableRounds += 1
                } else {
                    stableRounds = 0
                    lastSignature = signature
                }

                // 真实正文已渲染出来（整页可见文本 ≥ 1000 字，或 article/main 等语义容器已有 ≥ 300 字正文）
                // 且连续稳定两轮（0.8 秒），立即收工，不拖到 12 秒超时。
                let hasSubstantialContent = snapshot.bodyTextLen >= 1000 || snapshot.mainTextLen >= 300
                if hasSubstantialContent && stableRounds >= 2 {
                    self.finish(token: token, html: snapshot.html)
                    return
                }

                // 较短的非壳页面（如短文章或登录页，且语义主容器不是空的等待态）：
                // readyState 完成后连续稳定 5 轮（2.0 秒）即可收工。
                let waitingForEmptyMain = snapshot.hasMainContainer && snapshot.mainTextLen < 120
                if snapshot.ready == "complete", snapshot.bodyTextLen >= 300, !waitingForEmptyMain, stableRounds >= 5 {
                    self.finish(token: token, html: snapshot.html)
                    return
                }
            }
        }
    }

    private func snapshotPage() async -> PageSnapshot? {
        await withCheckedContinuation { continuation in
            webView.evaluateJavaScript(Self.snapshotScript) { result, _ in
                guard let json = result as? String,
                      let data = json.data(using: .utf8),
                      let parsed = try? JSONDecoder().decode(PageSnapshot.self, from: data) else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: parsed)
            }
        }
    }

    private func finish(token: Int, html: String?) {
        guard generation == token, let job = current else { return }
        generation += 1
        timeoutTask?.cancel()
        pollTask?.cancel()
        timeoutTask = nil
        pollTask = nil
        current = nil
        lastHTML = nil
        bestBodyTextLen = -1
        webView.stopLoading()
        webView.load(URLRequest(url: URL(string: "about:blank")!))
        job.continuation.resume(returning: html)
        pump()
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let mime = (navigationResponse.response.mimeType ?? "").lowercased()
        let path = navigationResponse.response.url?.pathExtension.lowercased() ?? ""
        if mime.hasPrefix("video/") || mime.hasPrefix("audio/")
            || mime.contains("mpegurl") || mime == "application/vnd.apple.mpegurl"
            || ImportService.videoExtensions.contains(path) {
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code == NSURLErrorCancelled { return }
        let token = generation
        if bestBodyTextLen >= 300, let html = lastHTML, !html.isEmpty {
            finish(token: token, html: html)
        }
        // Keep polling until timeout if the first navigation failed but a later one may succeed.
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code == NSURLErrorCancelled { return }
        let token = generation
        if bestBodyTextLen >= 300, let html = lastHTML, !html.isEmpty {
            finish(token: token, html: html)
        }
    }
}
#endif
