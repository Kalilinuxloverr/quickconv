import AppKit
import ImageIO
import PDFKit
import UniformTypeIdentifiers

public enum Tools {
    /// Tools shipped inside the app (QuickConv.app/Contents/Helpers), so it works without Homebrew.
    public static func bundled(_ name: String) -> String? {
        let p = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/\(name)").path
        return FileManager.default.isExecutableFile(atPath: p) ? p : nil
    }

    public static func path(_ name: String) -> String? {
        bundled(name) ?? ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]
            .map { "\($0)/\(name)" }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Runs a command-line tool and waits; stderr goes to a temp file so a chatty tool can never block on a full pipe.
    public static func run(_ name: String, _ args: [String], cwd: URL? = nil) throws {
        guard let exe = name.hasPrefix("/") ? name : path(name) else {
            throw QCError("\(name) fehlt. Installieren mit: brew install \(name == "cwebp" ? "webp" : name)")
        }
        let log = FileManager.default.temporaryDirectory.appendingPathComponent("quickconv-\(UUID().uuidString).log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: log) }
        let handle = try FileHandle(forWritingTo: log)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        if let cwd { p.currentDirectoryURL = cwd }
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = handle
        try p.run()
        p.waitUntilExit()
        try? handle.close()
        guard p.terminationStatus == 0 else {
            let lines = ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").suffix(3)
            throw QCError("\((exe as NSString).lastPathComponent) ist fehlgeschlagen. \(lines.joined(separator: " "))")
        }
    }
}

public enum Converter {
    /// Converts one file and returns the new file (or folder, for multi-page PDFs). The original is never touched.
    @discardableResult
    public static func convert(_ src: URL, to ext: String) throws -> URL {
        let target = Formats.normalized(ext)
        switch Formats.kind(of: src) {
        case .image?:
            if ["mp4", "webm"].contains(target) { return try ffmpeg(src, target) } // animated GIF
            return try convertImage(src, to: target)
        case .video?, .audio?: return try ffmpeg(src, target)
        case .pdf?: return try convertPDF(src, to: target)
        case .document?: return try convertDocument(src, to: target)
        case nil: throw QCError("Dieser Dateityp wird nicht unterstützt.")
        }
    }

    // MARK: Images

    struct LoadedImage { var cgImage: CGImage; var properties: [CFString: Any] }

    /// Decodes the first frame upright (EXIF orientation applied) and keeps its metadata.
    static func loadImage(_ url: URL) throws -> LoadedImage {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(src) > 0 else {
            throw QCError("Das Bild konnte nicht gelesen werden.")
        }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, // no max size = full resolution
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else {
            throw QCError("Das Bild konnte nicht gelesen werden.")
        }
        var props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] ?? [:]
        props[kCGImagePropertyOrientation] = 1
        if var tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            props[kCGImagePropertyTIFFDictionary] = tiff
        }
        props[kCGImagePropertyPixelWidth] = nil
        props[kCGImagePropertyPixelHeight] = nil
        return LoadedImage(cgImage: image, properties: props)
    }

    /// JPG/HEIC/WebP/AVIF quality from the settings, 0.85 unless changed.
    public static var imageQuality: Double {
        let q = UserDefaults.standard.double(forKey: "imageQuality")
        return q > 0 ? min(q, 1) : 0.85
    }

    static func convertImage(_ src: URL, to target: String, quality: Double = Converter.imageQuality, suffix: String = "") throws -> URL {
        let image = try loadImage(src)
        return try saveImage(image.cgImage, as: target, next: src, suffix: suffix, properties: image.properties, quality: quality)
    }

    /// Writes `image` next to `src` as `target` (any image format, WebP or PDF) and returns the new file.
    static func saveImage(_ image: CGImage, as target: String, next src: URL, suffix: String = "",
                          properties: [CFString: Any] = [:], quality: Double = Converter.imageQuality) throws -> URL {
        let out = Formats.outputURL(for: src, ext: target, suffix: suffix)
        switch target {
        case "pdf":
            let doc = PDFDocument()
            doc.insert(pdfPage(for: image), at: 0)
            guard doc.write(to: out) else { throw QCError("Das PDF konnte nicht erstellt werden.") }
        case "webp":
            try encodeWebP(image, to: out, quality: quality)
        default:
            guard let type = UTType(filenameExtension: target) else { throw QCError("\(target.uppercased()) wird nicht unterstützt.") }
            var cg = image
            if ["jpg", "bmp"].contains(target) { cg = flattened(cg) }
            if target == "ico" { cg = iconSquare(cg) }
            var props = properties
            props[kCGImageDestinationLossyCompressionQuality] = quality
            try writeImage(cg, to: out, type: type, properties: props)
        }
        return out
    }

    /// The bundled ffmpeg has libwebp; a Homebrew ffmpeg usually doesn't, so there we use cwebp.
    static func encodeWebP(_ image: CGImage, to out: URL, quality: Double) throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try writeImage(image, to: tmp, type: .png, properties: [:])
        let q = String(Int(quality * 100))
        do {
            if Tools.bundled("ffmpeg") == nil, Tools.path("cwebp") != nil {
                try Tools.run("cwebp", ["-quiet", "-q", q, tmp.path, "-o", out.path])
            } else {
                try Tools.run("ffmpeg", ["-hide_banner", "-loglevel", "error", "-nostdin", "-n", "-i", tmp.path,
                                         "-c:v", "libwebp", "-quality", q, "-frames:v", "1", out.path])
            }
        } catch {
            try? FileManager.default.removeItem(at: out)
            throw error
        }
    }

    /// Images to analyze: the image itself, or every page of a PDF rendered at `scale` × 72 dpi.
    static func pageImages(_ url: URL, scale: CGFloat = 3) throws -> [CGImage] {
        guard Formats.kind(of: url) == .pdf else { return [try loadImage(url).cgImage] }
        let doc = try openPDF(url)
        return (0..<doc.pageCount).compactMap { doc.page(at: $0)?.pageRef }.compactMap { render($0, scale: scale) }
    }

    static func writeImage(_ image: CGImage, to out: URL, type: UTType, properties: [CFString: Any]) throws {
        guard let dest = CGImageDestinationCreateWithURL(out as CFURL, type.identifier as CFString, 1, nil) else {
            throw QCError("\(out.pathExtension.uppercased()) kann nicht geschrieben werden.")
        }
        CGImageDestinationAddImage(dest, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            try? FileManager.default.removeItem(at: out)
            throw QCError("Das Bild konnte nicht gespeichert werden.")
        }
    }

    /// Puts transparent images on white, for formats without alpha (JPEG would turn it black).
    static func flattened(_ image: CGImage) -> CGImage {
        guard ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo) else { return image }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        return redraw(image, canvas: rect.size, into: rect, opaque: true) ?? image
    }

    /// ICO must be square and at most 256 px: fit the image centered on a transparent square.
    static func iconSquare(_ image: CGImage) -> CGImage {
        let side = min(256, max(image.width, image.height))
        let f = Double(side) / Double(max(image.width, image.height))
        let w = Double(image.width) * f, h = Double(image.height) * f
        let rect = CGRect(x: (Double(side) - w) / 2, y: (Double(side) - h) / 2, width: w, height: h)
        return redraw(image, canvas: CGSize(width: side, height: side), into: rect, opaque: false) ?? image
    }

    private static func redraw(_ image: CGImage, canvas: CGSize, into rect: CGRect, opaque: Bool) -> CGImage? {
        let space = image.colorSpace?.model == .rgb ? image.colorSpace! : CGColorSpace(name: CGColorSpace.sRGB)!
        let info = opaque ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast
        guard let ctx = CGContext(data: nil, width: Int(canvas.width), height: Int(canvas.height), bitsPerComponent: 8,
                                  bytesPerRow: 0, space: space, bitmapInfo: info.rawValue) else { return nil }
        if opaque {
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fill(CGRect(origin: .zero, size: canvas))
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: rect)
        return ctx.makeImage()
    }

    /// One PDF page per image, long side fitted to A4 (842 pt) so phone photos don't become poster-sized pages.
    static func pdfPage(for image: CGImage) -> PDFPage {
        let scale = min(1, 842 / CGFloat(max(image.width, image.height, 1)))
        let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        return PDFPage(image: NSImage(cgImage: image, size: size)) ?? PDFPage()
    }

    // MARK: Video & audio

    static let ffmpegArgs: [String: [String]] = {
        let even = ["-vf", "scale=trunc(iw/2)*2:trunc(ih/2)*2"]
        let h264 = even + ["-c:v", "libx264", "-crf", "20", "-preset", "medium", "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "192k"]
        return [
            "mp4": h264 + ["-movflags", "+faststart"],
            "mov": h264,
            "mkv": ["-map", "0:v:0", "-map", "0:a?", "-c", "copy"],
            "webm": ["-c:v", "libvpx-vp9", "-crf", "32", "-b:v", "0", "-row-mt", "1", "-deadline", "good", "-cpu-used", "4",
                     "-c:a", "libopus", "-b:a", "128k"],
            "gif": ["-vf", "fps=15,scale='min(720,iw)':-1:flags=lanczos,split[a][b];[a]palettegen[p];[b][p]paletteuse", "-loop", "0"],
            "mp3": ["-vn", "-c:a", "libmp3lame", "-q:a", "2"],
            "m4a": ["-vn", "-c:a", "aac", "-b:a", "256k"],
            "wav": ["-vn", "-c:a", "pcm_s16le"],
            "flac": ["-vn", "-c:a", "flac"],
            "opus": ["-vn", "-c:a", "libopus", "-b:a", "160k"],
            "aiff": ["-vn", "-c:a", "pcm_s16be"],
        ]
    }()

    static func ffmpeg(_ src: URL, _ ext: String, args: [String]? = nil, suffix: String = "") throws -> URL {
        guard let args = args ?? ffmpegArgs[ext] else { throw QCError("\(ext.uppercased()) wird nicht unterstützt.") }
        let out = Formats.outputURL(for: src, ext: ext, suffix: suffix)
        do {
            try Tools.run("ffmpeg", ["-hide_banner", "-loglevel", "error", "-nostdin", "-n", "-i", src.path] + args + [out.path])
        } catch {
            try? FileManager.default.removeItem(at: out)
            throw error
        }
        return out
    }

    // MARK: PDF

    static func openPDF(_ url: URL) throws -> PDFDocument {
        guard let doc = PDFDocument(url: url), !doc.isLocked, doc.pageCount > 0 else {
            throw QCError("Das PDF kann nicht gelesen werden, ist leer oder passwortgeschützt.")
        }
        return doc
    }

    static func convertPDF(_ src: URL, to target: String) throws -> URL {
        let doc = try openPDF(src)
        switch target {
        case "txt":
            let out = Formats.outputURL(for: src, ext: target)
            try (doc.string ?? "").write(to: out, atomically: true, encoding: .utf8)
            return out
        case "rtf", "docx":
            let out = Formats.outputURL(for: src, ext: target)
            try writeDocument(doc.selectionForEntireDocument?.attributedString ?? NSAttributedString(), to: out, type: target)
            return out
        default:
            guard let type = UTType(filenameExtension: target) else { throw QCError("\(target.uppercased()) wird nicht unterstützt.") }
            // One page → file next to the PDF; several → a folder with "Seite 1.png", "Seite 2.png", …
            let single = doc.pageCount == 1
            let folder = single ? src.deletingLastPathComponent() : Formats.outputURL(for: src, ext: "")
            if !single { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false) }
            var first: URL?
            do {
                for i in 0..<doc.pageCount {
                    guard let page = doc.page(at: i)?.pageRef, let image = render(page, scale: 2) else {
                        throw QCError("Seite \(i + 1) konnte nicht gerendert werden.")
                    }
                    let out = single
                        ? Formats.outputURL(for: src, ext: target)
                        : folder.appendingPathComponent("Seite \(i + 1)").appendingPathExtension(target)
                    try writeImage(image, to: out, type: type, properties: [kCGImageDestinationLossyCompressionQuality: 0.9])
                    first = first ?? out
                }
            } catch {
                if !single { try? FileManager.default.removeItem(at: folder) } // our new folder, never the PDF's own
                throw error
            }
            return single ? first! : folder
        }
    }

    /// Renders a page on white at `scale` × 72 dpi, honoring the page's rotation.
    static func render(_ page: CGPDFPage, scale: CGFloat) -> CGImage? {
        let box = page.getBoxRect(.cropBox)
        let size = page.rotationAngle % 180 == 0 ? box.size : CGSize(width: box.height, height: box.width)
        let w = Int(size.width * scale), h = Int(size.height * scale)
        guard w > 0, h > 0, w * h <= 100_000_000,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.scaleBy(x: scale, y: scale)
        ctx.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: true))
        ctx.drawPDFPage(page)
        return ctx.makeImage()
    }

    // MARK: Documents

    static func convertDocument(_ src: URL, to target: String) throws -> URL {
        let text = try readDocument(src)
        let out = Formats.outputURL(for: src, ext: target)
        try writeDocument(text, to: out, type: target)
        return out
    }

    static func readDocument(_ url: URL) throws -> NSAttributedString {
        let ext = Formats.normalized(url.pathExtension)
        if ext == "txt" || ext == "md" {
            // ponytail: Markdown is read as plain text (formatting marks stay visible); real Markdown rendering is phase 3.
            var encoding = String.Encoding.utf8
            let s = try String(contentsOf: url, usedEncoding: &encoding)
            return NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: 12)])
        }
        let load = { try NSAttributedString(url: url, options: [:], documentAttributes: nil) }
        // HTML import runs WebKit, which only works on the main thread.
        if Thread.isMainThread || !["html", "webarchive"].contains(ext) { return try load() }
        return try DispatchQueue.main.sync(execute: load)
    }

    static func writeDocument(_ text: NSAttributedString, to out: URL, type: String) throws {
        switch type {
        case "pdf":
            try writeTextPDF(text, to: out)
        case "txt":
            try text.string.write(to: out, atomically: true, encoding: .utf8)
        default:
            let types: [String: NSAttributedString.DocumentType] = [
                "docx": .officeOpenXML, "doc": .docFormat, "rtf": .rtf, "odt": .openDocument, "html": .html,
            ]
            guard let docType = types[type] else { throw QCError("\(type.uppercased()) wird nicht unterstützt.") }
            let data = try text.data(from: NSRange(location: 0, length: text.length), documentAttributes: [.documentType: docType])
            try data.write(to: out)
        }
    }

    /// Lays text out on A4 pages with TextKit, so tables and images from DOCX/RTF survive.
    static func writeTextPDF(_ text: NSAttributedString, to out: URL) throws {
        let page = CGSize(width: 595, height: 842), margin: CGFloat = 56
        let storage = NSTextStorage(attributedString: text)
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        var containers: [NSTextContainer] = []
        repeat {
            let container = NSTextContainer(size: CGSize(width: page.width - 2 * margin, height: page.height - 2 * margin))
            layout.addTextContainer(container)
            containers.append(container)
            if containers.count > 1, layout.glyphRange(for: container).length == 0 {
                throw QCError("Der Text konnte nicht vollständig auf PDF-Seiten verteilt werden.")
            }
        } while NSMaxRange(layout.glyphRange(for: containers.last!)) < layout.numberOfGlyphs

        var box = CGRect(origin: .zero, size: page)
        guard let ctx = CGContext(out as CFURL, mediaBox: &box, nil) else { throw QCError("Das PDF konnte nicht erstellt werden.") }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        for container in containers {
            let range = layout.glyphRange(for: container)
            ctx.beginPDFPage(nil)
            ctx.translateBy(x: 0, y: page.height)
            ctx.scaleBy(x: 1, y: -1)
            let origin = CGPoint(x: margin, y: margin)
            layout.drawBackground(forGlyphRange: range, at: origin)
            layout.drawGlyphs(forGlyphRange: range, at: origin)
            ctx.endPDFPage()
        }
        NSGraphicsContext.restoreGraphicsState()
        ctx.closePDF()
    }
}
