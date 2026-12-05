import Foundation
import SwiftData

struct ImportedAsset: Sendable {
    var sourceURL: String
    var kind: NoteAssetKind
    var byteCount: Int
    var data: Data?
}

struct AssetCandidate: Sendable {
    var sourceURL: URL
    var kind: NoteAssetKind
}

/// Shared download and 20MB metering for note images. Platforms should call
/// `apply(_:to:in:)` after `ImportService.fetchPage`, not reimplement this.
enum NoteAssetStore {
    static let maxBytesPerNote = 20 * 1024 * 1024

    @MainActor
    static func apply(_ page: ImportedPage, to note: Note, in context: ModelContext) {
        note.title = page.title
        note.body = page.body
        note.importStatus = page.status.rawValue
        note.sourceKind = page.sourceKind.rawValue
        note.bodyTruncated = page.bodyTruncated
        attach(page.assets, to: note, in: context)
        note.snapshotRemark = composedRemark(page: page, note: note)
    }

    @MainActor
    static func attach(_ imported: [ImportedAsset], to note: Note, in context: ModelContext) {
        let existing = note.assets ?? []
        var used = existing.reduce(0) { sum, asset in
            sum + (asset.data == nil ? 0 : max(asset.byteCount, asset.data?.count ?? 0))
        }
        var seen = Set(existing.map(\.sourceURL))

        for item in imported {
            if seen.contains(item.sourceURL) { continue }
            seen.insert(item.sourceURL)

            var data = item.data
            var byteCount = item.byteCount
            if let payload = data {
                if used + payload.count > maxBytesPerNote {
                    data = nil
                } else {
                    used += payload.count
                    byteCount = payload.count
                }
            }

            let asset = NoteAsset(
                sourceURL: item.sourceURL,
                kind: item.kind,
                byteCount: byteCount,
                data: data
            )
            asset.note = note
            if note.assets == nil { note.assets = [] }
            note.assets?.append(asset)
            context.insert(asset)
        }
    }

    static func download(
        _ candidates: [AssetCandidate],
        referrer: URL?,
        alreadyStored: Int = 0
    ) async -> [ImportedAsset] {
        var used = alreadyStored
        var results: [ImportedAsset] = []
        var seen = Set<String>()

        for candidate in candidates {
            let key = candidate.sourceURL.absoluteString
            if seen.contains(key) { continue }
            seen.insert(key)

            let remaining = maxBytesPerNote - used
            let asset = await fetch(
                candidate,
                referrer: referrer,
                remaining: remaining
            )
            if let data = asset.data {
                used += data.count
            }
            results.append(asset)
        }
        return results
    }

    static func storedBytes(in assets: [NoteAsset]) -> Int {
        assets.reduce(0) { sum, asset in
            sum + (asset.data == nil ? 0 : max(asset.byteCount, asset.data?.count ?? 0))
        }
    }

    @MainActor
    private static func composedRemark(page: ImportedPage, note: Note) -> String {
        var parts: [String] = []
        if page.sourceKind == .loginWall {
            parts.append(ImportService.loginWallRemark)
        }
        let hasLinkOnly = (note.assets ?? []).contains { !$0.isStoredLocally }
        if hasLinkOnly {
            parts.append(ImportService.assetsAsLinksRemark)
        }
        return parts.joined(separator: " ")
    }

    private static func fetch(
        _ candidate: AssetCandidate,
        referrer: URL?,
        remaining: Int
    ) async -> ImportedAsset {
        let source = candidate.sourceURL.absoluteString
        if remaining <= 0 {
            return ImportedAsset(sourceURL: source, kind: candidate.kind, byteCount: 0, data: nil)
        }

        var request = URLRequest(url: candidate.sourceURL)
        request.timeoutInterval = 20
        request.setValue(ImportService.safariUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("image/avif,image/webp,image/apng,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
        if let referrer {
            request.setValue(referrer.absoluteString, forHTTPHeaderField: "Referer")
        }

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            let mime = (http?.mimeType ?? "").lowercased()
            let looksLikeImage = mime.hasPrefix("image/")
                || mime.isEmpty && isImagePath(candidate.sourceURL)
            guard (200..<300).contains(status) || (status == 0 && !data.isEmpty),
                  looksLikeImage,
                  !data.isEmpty,
                  !looksLikeHTML(data) else {
                return ImportedAsset(sourceURL: source, kind: candidate.kind, byteCount: 0, data: nil)
            }

            if data.count > remaining || data.count > maxBytesPerNote {
                return ImportedAsset(sourceURL: source, kind: candidate.kind, byteCount: data.count, data: nil)
            }
            return ImportedAsset(sourceURL: source, kind: candidate.kind, byteCount: data.count, data: data)
        } catch {
            return ImportedAsset(sourceURL: source, kind: candidate.kind, byteCount: 0, data: nil)
        }
    }

    private static func isImagePath(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ["jpg", "jpeg", "png", "webp", "gif", "heic", "heif", "bmp", "tif", "tiff"].contains(ext)
    }

    private static func looksLikeHTML(_ data: Data) -> Bool {
        let prefix = String(data: data.prefix(64), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
        return prefix.hasPrefix("<!doctype") || prefix.hasPrefix("<html") || prefix.hasPrefix("<head")
    }
}
