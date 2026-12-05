#if os(macOS)
import SwiftUI
import AppKit

/// Mac 列表行尾的方图：有本地图才显示，没图不留空位。约 52pt，系统圆角。
struct MacRowThumbnail: View {
    let note: Note

    var body: some View {
        if let asset = note.previewAsset, let data = asset.data, let image = NSImage(data: data) {
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 52, height: 52)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .accessibilityHidden(true)
        }
    }
}

/// Mac 详情里的图：跟正文同宽、竖排，不轮播、不做播放器。
/// 视频类只显示封面，点封面打开原页；超过 20MB 或登录墙的只留一行可点链接。
struct MacNoteMediaSection: View {
    let note: Note
    @Environment(\.openURL) private var openURL

    private var assets: [NoteAsset] {
        // 原文 PDF 附件（.document）由文档分支保管，不在图片画廊里按图片解码展示。
        let items = (note.assets ?? []).filter { $0.assetKind != .document }
        if note.noteSourceKind == .video {
            return items.filter { $0.assetKind == .cover }
        }
        return items
    }

    var body: some View {
        if !assets.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(assets, id: \.persistentModelID) { asset in
                    if let data = asset.data, let image = NSImage(data: data) {
                        imageView(image, asset: asset)
                    } else if let url = URL(string: asset.sourceURL) {
                        Link(destination: url) {
                            Label(asset.assetKind == .cover ? "查看封面" : "查看原图", systemImage: "photo")
                        }
                        .font(.callout)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func imageView(_ image: NSImage, asset: NoteAsset) -> some View {
        let picture = Image(nsImage: image)
            .resizable()
            .scaledToFit()
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

        if note.noteSourceKind == .video, let url = URL(string: note.sourceURL) {
            Button { openURL(url) } label: { picture }
                .buttonStyle(.plain)
                .help("打开原页")
                .accessibilityLabel("封面，打开原页")
        } else {
            picture.accessibilityLabel(asset.assetKind == .cover ? "封面" : "配图")
        }
    }
}

/// 正文末尾的截断说明。
struct MacTruncationFootnote: View {
    let note: Note
    var body: some View {
        if note.bodyTruncated {
            Text(note.noteSourceKind == .document
                 ? PDFDocumentImporter.truncatedRemark
                 : "正文已截断，仅保存前 10 万字")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}
#endif
