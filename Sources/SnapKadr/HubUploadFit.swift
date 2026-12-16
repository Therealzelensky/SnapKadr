import Foundation

enum HubUploadFitPlan: Equatable {
    case uploadAsIs
    case shrink
    case reject
}

enum HubUploadFit {
    /// Лимит одного файла на Hub (`MAX_FILE_BYTES`).
    static let maxHubFileBytes = 512 * 1024 * 1024

    /// Файл больше лимита Hub. Видео и аудио сжимаются, остальное отклоняется.
    static func plan(byteCount: Int, mime: String, maxBytes: Int = maxHubFileBytes) -> HubUploadFitPlan {
        if byteCount <= maxBytes { return .uploadAsIs }
        if mime.hasPrefix("video/") || mime.hasPrefix("audio/") { return .shrink }
        return .reject
    }
}
