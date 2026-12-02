import Foundation
import UniformTypeIdentifiers

public enum FileKind: Sendable { case image, video, audio, pdf, document }

public struct QCError: LocalizedError {
    public let errorDescription: String?
    public init(_ message: String) { errorDescription = message }
}

public enum Formats {
    static let videoExts: Set = ["mp4", "mov", "m4v", "mkv", "webm", "avi", "wmv", "flv", "mpg", "mpeg", "3gp", "ts", "mts", "m2ts"]
    static let audioExts: Set = ["mp3", "m4a", "aac", "wav", "flac", "ogg", "oga", "opus", "aiff", "wma", "caf"]
    static let documentExts: Set = ["docx", "doc", "rtf", "rtfd", "odt", "html", "txt", "md", "webarchive"]

    public static let imageTargets = ["jpg", "png", "heic", "webp", "avif", "tiff", "gif", "bmp", "ico", "pdf"]
    public static let videoTargets = ["mp4", "mov", "mkv", "webm", "gif", "mp3", "m4a", "wav"]
    public static let audioTargets = ["mp3", "m4a", "wav", "flac", "opus", "aiff"]
    public static let pdfTargets = ["png", "jpg", "heic", "txt", "rtf", "docx"]
    public static let documentTargets = ["pdf", "docx", "rtf", "odt", "html", "txt", "doc"]

    public static func normalized(_ ext: String) -> String {
        let e = ext.lowercased()
        return ["jpeg": "jpg", "tif": "tiff", "htm": "html", "aif": "aiff", "markdown": "md", "heif": "heic"][e] ?? e
    }

    public static func kind(of url: URL) -> FileKind? {
        let ext = normalized(url.pathExtension)
        if ext.isEmpty { return nil }
        if ext == "pdf" { return .pdf }
        if videoExts.contains(ext) { return .video }
        if audioExts.contains(ext) { return .audio }
        if documentExts.contains(ext) { return .document }
        if ext == "webp" || ext == "avif" { return .image }
        if let type = UTType(filenameExtension: ext), type.conforms(to: .image) { return .image }
        return nil
    }

    public static func targets(for url: URL) -> [String] {
        let ext = normalized(url.pathExtension)
        let list: [String]
        switch kind(of: url) {
        case .image?: list = ext == "gif" ? imageTargets + ["mp4", "webm"] : imageTargets
        case .video?: list = videoTargets
        case .audio?: list = audioTargets
        case .pdf?: list = pdfTargets
        case .document?: list = documentTargets
        case nil: return []
        }
        return list.filter { $0 != ext }
    }

    /// Formats every file can be converted to, in the order of the first file.
    public static func targets(for urls: [URL]) -> [String] {
        guard let first = urls.first else { return [] }
        let others = urls.dropFirst().map { Set(targets(for: $0)) }
        return targets(for: first).filter { t in others.allSatisfy { $0.contains(t) } }
    }

    /// Where new files go, picked in the settings: nil = next to the original.
    public static var outputFolder: URL? {
        let dir: FileManager.SearchPathDirectory? = switch UserDefaults.standard.string(forKey: "outputFolder") {
        case "desktop": .desktopDirectory
        case "downloads": .downloadsDirectory
        default: nil
        }
        return dir.flatMap { FileManager.default.urls(for: $0, in: .userDomainMask).first }
    }

    /// "Foto.png" + "jpg" → "Foto.jpg" next to the original (or in `outputFolder`), or "Foto 2.jpg" if that name is taken.
    /// An empty `ext` yields a folder name.
    public static func outputURL(for src: URL, ext: String, suffix: String = "", in dir: URL? = nil) -> URL {
        let folder = dir ?? outputFolder ?? src.deletingLastPathComponent()
        let base = src.deletingPathExtension().lastPathComponent + suffix
        var n = 1
        while true {
            let name = n == 1 ? base : "\(base) \(n)"
            let url = ext.isEmpty
                ? folder.appendingPathComponent(name, isDirectory: true)
                : folder.appendingPathComponent(name).appendingPathExtension(ext)
            if !FileManager.default.fileExists(atPath: url.path) { return url }
            n += 1
        }
    }
}

public enum WheelGeometry {
    /// Segment under the offset (dx right, dy up) from the wheel center.
    /// Segment 0 is centered at 12 o'clock, the rest follow clockwise; the hole and the outside are nil.
    public static func index(dx: Double, dy: Double, count: Int, inner: Double, outer: Double) -> Int? {
        let r = (dx * dx + dy * dy).squareRoot()
        guard count > 0, r >= inner, r <= outer else { return nil }
        let step = 2 * Double.pi / Double(count)
        var a = atan2(dx, dy) + step / 2
        if a < 0 { a += 2 * .pi }
        return Int(a / step) % count
    }
}
