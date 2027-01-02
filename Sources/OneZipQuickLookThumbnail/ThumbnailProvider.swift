import AppKit
import QuickLookThumbnailing

final class ThumbnailProvider: QLThumbnailProvider {
    override func provideThumbnail(
        for request: QLFileThumbnailRequest,
        _ handler: @escaping (QLThumbnailReply?, Error?) -> Void
    ) {
        // 不为压缩包生成缩略图，访达会直接显示按后缀对应的 OneZip 文件图标。
        handler(nil, nil)
    }
}
