import AppKit
import AVFoundation
import ImageIO
import PDFKit
import Vision

/// File actions from the actions wheel. Every action writes a new file; originals stay untouched (except `move`).
public enum Actions {
    public static func canCompress(_ url: URL) -> Bool {
        switch Formats.kind(of: url) {
        case .image?: return ["jpg", "heic", "avif", "webp"].contains(Formats.normalized(url.pathExtension))
        case .video?, .audio?, .pdf?: return true
        default: return false
        }
    }

    @discardableResult
    public static func compress(_ src: URL) throws -> URL {
        let suffix = " (komprimiert)"
        switch Formats.kind(of: src) {
        case .image? where canCompress(src):
            return try Converter.convertImage(src, to: Formats.normalized(src.pathExtension), quality: 0.6, suffix: suffix)
        case .image?:
            throw QCError("\(src.pathExtension.uppercased()) ist verlustfrei. Für kleinere Dateien in JPG, HEIC oder WebP umwandeln.")
        case .video?:
            let fit = "scale=w='min(1920,iw)':h='min(1920,ih)':force_original_aspect_ratio=decrease:force_divisible_by=2"
            return try Converter.ffmpeg(src, "mp4", args: [
                "-vf", fit, "-c:v", "libx264", "-crf", "28", "-preset", "medium", "-pix_fmt", "yuv420p",
                "-c:a", "aac", "-b:a", "128k", "-movflags", "+faststart",
            ], suffix: suffix)
        case .audio?:
            return try Converter.ffmpeg(src, "m4a", args: ["-vn", "-c:a", "aac", "-b:a", "128k"], suffix: suffix)
        case .pdf?:
            let doc = try Converter.openPDF(src)
            let out = Formats.outputURL(for: src, ext: "pdf", suffix: suffix)
            guard doc.write(to: out, withOptions: [.saveImagesAsJPEGOption: true, .optimizeImagesForScreenOption: true]) else {
                throw QCError("Das komprimierte PDF konnte nicht erstellt werden.")
            }
            return out
        default:
            throw QCError("Diese Datei kann nicht komprimiert werden.")
        }
    }

    @discardableResult
    public static func stripMetadata(_ src: URL) throws -> URL {
        let suffix = " (ohne Metadaten)"
        let ext = src.pathExtension
        switch Formats.kind(of: src) {
        case .image?:
            if let out = try? losslessStrip(src, suffix: suffix) { return out }
            // Formats ImageIO can't copy losslessly (e.g. WebP) are re-encoded without metadata.
            if Formats.normalized(ext) == "webp" {
                return try Converter.convertImage(src, to: "webp", quality: 0.95, suffix: suffix) // cwebp drops metadata
            }
            let image = try Converter.loadImage(src)
            let out = Formats.outputURL(for: src, ext: ext, suffix: suffix)
            try Converter.writeImage(image.cgImage, to: out, type: .init(filenameExtension: ext) ?? .png,
                                     properties: [kCGImageDestinationLossyCompressionQuality: 0.95])
            return out
        case .video?, .audio?:
            return try Converter.ffmpeg(src, ext, args: [
                "-map", "0:v?", "-map", "0:a?", "-map", "0:s?", "-map_metadata", "-1", "-map_chapters", "-1",
                "-c", "copy", "-fflags", "+bitexact",
            ], suffix: suffix)
        case .pdf?:
            let doc = try Converter.openPDF(src)
            doc.documentAttributes = [:]
            let out = Formats.outputURL(for: src, ext: ext, suffix: suffix)
            guard doc.write(to: out) else { throw QCError("Das PDF konnte nicht gespeichert werden.") }
            return out
        default:
            throw QCError("Für diesen Dateityp gibt es keine Metadaten zum Entfernen.")
        }
    }

    /// Copies the compressed image data as-is and replaces all metadata with just the orientation.
    private static func losslessStrip(_ src: URL, suffix: String) throws -> URL {
        guard let source = CGImageSourceCreateWithURL(src as CFURL, nil), let type = CGImageSourceGetType(source) else {
            throw QCError("Das Bild konnte nicht gelesen werden.")
        }
        let out = Formats.outputURL(for: src, ext: src.pathExtension, suffix: suffix)
        guard let dest = CGImageDestinationCreateWithURL(out as CFURL, type, 1, nil) else { throw QCError("") }
        let meta = CGImageMetadataCreateMutable()
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        if let orientation = props?[kCGImagePropertyOrientation] {
            CGImageMetadataSetValueMatchingImageProperty(meta, kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFOrientation,
                                                         orientation as CFTypeRef)
        }
        let opts: [CFString: Any] = [
            kCGImageDestinationMetadata: meta, kCGImageDestinationMergeMetadata: false,
            kCGImageMetadataShouldExcludeGPS: true, kCGImageMetadataShouldExcludeXMP: true,
        ]
        guard CGImageDestinationCopyImageSource(dest, source, opts as CFDictionary, nil) else {
            try? FileManager.default.removeItem(at: out)
            throw QCError("")
        }
        return out
    }

    /// QR codes (and other barcodes) found in images or on PDF pages.
    public static func readQRCodes(_ urls: [URL]) throws -> [String] {
        var found: [String] = []
        for url in urls {
            for image in try Converter.pageImages(url) {
                let request = VNDetectBarcodesRequest()
                try VNImageRequestHandler(cgImage: image).perform([request])
                for text in (request.results ?? []).compactMap(\.payloadStringValue) where !found.contains(text) {
                    found.append(text)
                }
            }
        }
        return found
    }

    /// Images and PDFs → one PDF, in Finder name order.
    @discardableResult
    public static func mergeToPDF(_ urls: [URL]) throws -> URL {
        let sorted = urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        let doc = PDFDocument()
        for url in sorted {
            if Formats.kind(of: url) == .pdf {
                let src = try Converter.openPDF(url)
                for i in 0..<src.pageCount {
                    if let page = src.page(at: i)?.copy() as? PDFPage { doc.insert(page, at: doc.pageCount) }
                }
            } else {
                doc.insert(Converter.pdfPage(for: try Converter.loadImage(url).cgImage), at: doc.pageCount)
            }
        }
        let name = sorted.count == 1 ? sorted[0] : sorted[0].deletingLastPathComponent().appendingPathComponent("Zusammengefügt.pdf")
        let out = Formats.outputURL(for: name, ext: "pdf")
        guard doc.write(to: out) else { throw QCError("Das PDF konnte nicht erstellt werden.") }
        return out
    }

    @discardableResult
    public static func zip(_ urls: [URL]) throws -> URL {
        let dir = urls[0].deletingLastPathComponent()
        if urls.count == 1 {
            let out = Formats.outputURL(for: urls[0], ext: "zip")
            // --keepParent keeps a folder's own name; on a single file it would add the enclosing folder instead.
            let isFolder = (try? urls[0].resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            do { try Tools.run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc"] + (isFolder ? ["--keepParent"] : []) + [urls[0].path, out.path]) }
            catch { try? FileManager.default.removeItem(at: out); throw error }
            return out
        }
        let out = Formats.outputURL(for: dir.appendingPathComponent("Archiv.zip"), ext: "zip")
        let names = urls.map { $0.deletingLastPathComponent() == dir ? $0.lastPathComponent : $0.path }
        do { try Tools.run("/usr/bin/zip", ["-r", "-y", "-q", out.path] + names + ["-x", "*.DS_Store"], cwd: dir) }
        catch { try? FileManager.default.removeItem(at: out); throw error }
        return out
    }

    static let archiveExts: Set = ["zip", "tar", "gz", "tgz", "bz2", "tbz", "xz", "txz", "7z", "rar", "cpio", "xar"]
    public static func isArchive(_ url: URL) -> Bool { archiveExts.contains(url.pathExtension.lowercased()) }

    /// Unpacks into a new folder next to the archive; bsdtar reads ZIP, TAR (.gz/.bz2/.xz), 7z, RAR and more.
    @discardableResult
    public static func unpack(_ src: URL) throws -> URL {
        let name = src.deletingPathExtension().pathExtension.lowercased() == "tar" ? src.deletingPathExtension() : src // x.tar.gz → x
        let dir = Formats.outputURL(for: name, ext: "")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        do { try Tools.run("/usr/bin/tar", ["-xf", src.path, "-C", dir.path]) } catch {
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
        return dir
    }

    /// "2,4 MB · 1920 × 1080 px · 0:42" for the info action.
    public static func info(_ url: URL) -> String {
        var parts: [String] = []
        if let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize {
            parts.append(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))
        }
        switch Formats.kind(of: url) {
        case .image?:
            if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
               let p = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
               let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int {
                parts.append("\(w) × \(h) px")
            }
        case .video?, .audio?:
            let asset = AVURLAsset(url: url)
            if let track = asset.tracks(withMediaType: .video).first {
                let s = track.naturalSize.applying(track.preferredTransform)
                parts.append("\(Int(abs(s.width))) × \(Int(abs(s.height))) px")
            }
            let seconds = CMTimeGetSeconds(asset.duration)
            if seconds.isFinite, seconds > 0 {
                let f = DateComponentsFormatter()
                f.allowedUnits = seconds >= 3600 ? [.hour, .minute, .second] : [.minute, .second]
                f.zeroFormattingBehavior = .pad
                parts.append(f.string(from: seconds.rounded()) ?? "")
            }
        case .pdf?:
            if let doc = PDFDocument(url: url) { parts.append(doc.pageCount == 1 ? "1 Seite" : "\(doc.pageCount) Seiten") }
        default:
            break
        }
        return parts.joined(separator: " · ")
    }

    /// Moves files into `dir`, renaming instead of overwriting on name clashes. Files already in `dir` stay put.
    @discardableResult
    public static func move(_ urls: [URL], to dir: URL) throws -> [URL] {
        var moved: [URL] = []
        for url in urls where url.deletingLastPathComponent().standardizedFileURL != dir.standardizedFileURL {
            var dest = dir.appendingPathComponent(url.lastPathComponent)
            if FileManager.default.fileExists(atPath: dest.path) {
                dest = url.pathExtension.isEmpty // "Makefile 2" (outputURL treats an empty extension as a folder)
                    ? dir.appendingPathComponent(Formats.outputURL(for: url, ext: "", in: dir).lastPathComponent)
                    : Formats.outputURL(for: url, ext: url.pathExtension, in: dir)
            }
            try FileManager.default.moveItem(at: url, to: dest)
            moved.append(dest)
        }
        return moved
    }
}
