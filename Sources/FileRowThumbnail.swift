import AppKit
import SwiftUI

/// 与浮窗共用有界后台缩略图缓存；只加载进入 LazyVStack 可见范围的行。
struct FileRowThumbnail: View {
    let url: URL
    let kind: FileKind
    let revision: Int
    @State private var image: CGImage?

    private var isVideo: Bool { kind == .media && ShelfThumbnailStore.isVideo(url) }
    private var supportsPreview: Bool { kind == .image || isVideo }
    private var requestID: String { "\(url.path)|\(revision)" }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            RoundedRectangle(cornerRadius: Palette.Radius.small).fill(Palette.surfaceSecondary)
            if let image {
                Image(decorative: image, scale: 2).resizable().scaledToFill()
                    .frame(width: 44, height: 44).clipped()
            } else {
                Image(systemName: kind.symbol).font(.system(size: 19, weight: .light))
                    .foregroundStyle(Palette.textSecondary)
                    .frame(width: 44, height: 44)
            }
            if isVideo {
                Image(systemName: "play.fill").font(.system(size: 7))
                    .foregroundStyle(.white).padding(4)
                    .background(.black.opacity(0.55), in: Circle()).padding(2)
            }
        }
        .frame(width: 44, height: 44).clipShape(RoundedRectangle(cornerRadius: Palette.Radius.small))
        .accessibilityHidden(true)
        .task(id: requestID) {
            image = nil
            guard supportsPreview else { return }
            guard let result = await ShelfThumbnailStore.shared.load(url),
                  !Task.isCancelled, result.stamp == FileMetadataKey(url) else { return }
            image = result.image
        }
    }
}
