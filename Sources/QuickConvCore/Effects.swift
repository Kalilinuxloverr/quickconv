import AppKit
import CoreImage
import PDFKit
import Vision

/// The tools wheel: quick edits that write a new file next to the original.
public enum Effects {
    // MARK: Images, videos, PDFs

    @discardableResult
    public static func rotate(_ src: URL) throws -> URL {
        let suffix = " (gedreht)"
        switch Formats.kind(of: src) {
        case .image?:
            let img = try Converter.loadImage(src)
            let cg = img.cgImage
            let ctx = try canvas(width: cg.height, height: cg.width, like: cg)
            ctx.translateBy(x: 0, y: CGFloat(cg.width))
            ctx.rotate(by: -.pi / 2) // clockwise
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            return try Converter.saveImage(try make(ctx), as: sameFormat(src), next: src, suffix: suffix, properties: img.properties)
        case .video?:
            return try video(src, filter: "transpose=1", suffix: suffix)
        case .pdf?:
            let doc = try Converter.openPDF(src)
            for i in 0..<doc.pageCount { doc.page(at: i).map { $0.rotation = ($0.rotation + 90) % 360 } }
            return try write(doc, next: src, suffix: suffix)
        default:
            throw unsupported
        }
    }

    @discardableResult
    public static func halfSize(_ src: URL) throws -> URL {
        let suffix = " (halbe Größe)"
        switch Formats.kind(of: src) {
        case .image?:
            let img = try Converter.loadImage(src)
            let cg = img.cgImage
            let ctx = try canvas(width: max(1, cg.width / 2), height: max(1, cg.height / 2), like: cg)
            ctx.interpolationQuality = .high
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
            return try Converter.saveImage(try make(ctx), as: sameFormat(src), next: src, suffix: suffix, properties: img.properties)
        case .video?:
            return try video(src, filter: "scale=trunc(iw/4)*2:trunc(ih/4)*2", suffix: suffix)
        default:
            throw unsupported
        }
    }

    @discardableResult
    public static func grayscale(_ src: URL) throws -> URL {
        let suffix = " (Schwarzweiß)"
        switch Formats.kind(of: src) {
        case .image?:
            let img = try Converter.loadImage(src)
            let filter = CIFilter(name: "CIColorControls", parameters: [kCIInputImageKey: CIImage(cgImage: img.cgImage), kCIInputSaturationKey: 0])!
            guard let output = filter.outputImage, let cg = CIContext().createCGImage(output, from: output.extent) else {
                throw QCError("Das Bild konnte nicht bearbeitet werden.")
            }
            return try Converter.saveImage(cg, as: sameFormat(src), next: src, suffix: suffix, properties: img.properties)
        case .video?:
            return try video(src, filter: "hue=s=0", suffix: suffix)
        default:
            throw unsupported
        }
    }

    @discardableResult
    public static func mirror(_ src: URL) throws -> URL {
        let suffix = " (gespiegelt)"
        switch Formats.kind(of: src) {
        case .image?:
            let img = try Converter.loadImage(src)
            let cg = img.cgImage
            let ctx = try canvas(width: cg.width, height: cg.height, like: cg)
            ctx.translateBy(x: CGFloat(cg.width), y: 0)
            ctx.scaleBy(x: -1, y: 1)
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            return try Converter.saveImage(try make(ctx), as: sameFormat(src), next: src, suffix: suffix, properties: img.properties)
        case .video?:
            return try video(src, filter: "hflip", suffix: suffix)
        default:
            throw unsupported
        }
    }

    /// Center crop to 1:1, e.g. for profile pictures and posts.
    @discardableResult
    public static func square(_ src: URL) throws -> URL {
        guard Formats.kind(of: src) == .image else { throw unsupported }
        let img = try Converter.loadImage(src)
        let cg = img.cgImage
        let side = min(cg.width, cg.height)
        guard let cropped = cg.cropping(to: CGRect(x: (cg.width - side) / 2, y: (cg.height - side) / 2, width: side, height: side)) else {
            throw QCError("Das Bild konnte nicht zugeschnitten werden.")
        }
        return try Converter.saveImage(cropped, as: sameFormat(src), next: src, suffix: " (quadratisch)", properties: img.properties)
    }

    /// Cuts out the main subject (people, animals, objects) onto a transparent PNG.
    @discardableResult
    public static func removeBackground(_ src: URL) throws -> URL {
        let image = try Converter.loadImage(src).cgImage
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: image)
        try handler.perform([request])
        guard let result = request.results?.first, !result.allInstances.isEmpty else {
            throw QCError("Kein Motiv gefunden, das freigestellt werden kann.")
        }
        let buffer = try result.generateMaskedImage(ofInstances: result.allInstances, from: handler, croppedToInstancesExtent: false)
        let ci = CIImage(cvPixelBuffer: buffer)
        guard let cg = CIContext().createCGImage(ci, from: ci.extent) else { throw QCError("Das Bild konnte nicht freigestellt werden.") }
        return try Converter.saveImage(cg, as: "png", next: src, suffix: " (freigestellt)")
    }

    /// OCR over images and PDF pages (German and English).
    public static func recognizeText(_ urls: [URL]) throws -> String {
        var parts: [String] = []
        for url in urls {
            for image in try Converter.pageImages(url) {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = true
                request.recognitionLanguages = ["de-DE", "en-US"]
                try VNImageRequestHandler(cgImage: image).perform([request])
                parts.append((request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n"))
            }
        }
        let text = parts.filter { !$0.isEmpty }.joined(separator: "\n\n")
        guard !text.isEmpty else { throw QCError("Kein Text gefunden.") }
        return text
    }

    // MARK: Video & audio

    @discardableResult
    public static func mute(_ src: URL) throws -> URL {
        guard Formats.kind(of: src) == .video else { throw unsupported }
        return try Converter.ffmpeg(src, src.pathExtension, args: ["-map", "0:v", "-an", "-c:v", "copy"], suffix: " (ohne Ton)")
    }

    @discardableResult
    public static func speedUp(_ src: URL) throws -> URL {
        switch Formats.kind(of: src) {
        case .video?: return try video(src, filter: "setpts=0.5*PTS", suffix: " (2x)", audio: ["-af", "atempo=2.0"])
        case .audio?: return try Converter.ffmpeg(src, src.pathExtension, args: ["-vn", "-af", "atempo=2.0"], suffix: " (2x)")
        default: throw unsupported
        }
    }

    /// Half speed; audio keeps its pitch.
    @discardableResult
    public static func slowDown(_ src: URL) throws -> URL {
        switch Formats.kind(of: src) {
        case .video?: return try video(src, filter: "setpts=2.0*PTS", suffix: " (Zeitlupe)", audio: ["-af", "atempo=0.5"])
        case .audio?: return try Converter.ffmpeg(src, src.pathExtension, args: ["-vn", "-af", "atempo=0.5"], suffix: " (Zeitlupe)")
        default: throw unsupported
        }
    }

    // ponytail: ffmpeg's reverse filters hold the whole clip in RAM; fine for clips, a long movie needs trimming first.
    @discardableResult
    public static func reverse(_ src: URL) throws -> URL {
        switch Formats.kind(of: src) {
        case .video?: return try video(src, filter: "reverse", suffix: " (rückwärts)", audio: ["-af", "areverse"])
        case .audio?: return try Converter.ffmpeg(src, src.pathExtension, args: ["-vn", "-af", "areverse"], suffix: " (rückwärts)")
        default: throw unsupported
        }
    }

    /// Evens out loudness (EBU R128) so quiet recordings become audible.
    @discardableResult
    public static func normalize(_ src: URL) throws -> URL {
        let loud = ["-af", "loudnorm=I=-16:TP=-1.5:LRA=11", "-ar", "48000"]
        switch Formats.kind(of: src) {
        case .video?: return try Converter.ffmpeg(src, src.pathExtension, args: ["-c:v", "copy"] + loud, suffix: " (lauter)")
        case .audio?: return try Converter.ffmpeg(src, src.pathExtension, args: ["-vn"] + loud, suffix: " (lauter)")
        default: throw unsupported
        }
    }

    /// A representative still frame as JPG.
    @discardableResult
    public static func snapshot(_ src: URL) throws -> URL {
        guard Formats.kind(of: src) == .video else { throw unsupported }
        return try Converter.ffmpeg(src, "jpg", args: ["-vf", "thumbnail", "-frames:v", "1", "-q:v", "2"], suffix: " (Standbild)")
    }

    // MARK: PDF

    /// One PDF per page in a folder next to the original.
    @discardableResult
    public static func splitPages(_ src: URL) throws -> URL {
        let doc = try Converter.openPDF(src)
        let folder = Formats.outputURL(for: src, ext: "", suffix: " (Seiten)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i)?.copy() as? PDFPage else { continue }
            let single = PDFDocument()
            single.insert(page, at: 0)
            guard single.write(to: folder.appendingPathComponent("Seite \(i + 1).pdf")) else {
                try? FileManager.default.removeItem(at: folder)
                throw QCError("Seite \(i + 1) konnte nicht gespeichert werden.")
            }
        }
        return folder
    }

    // MARK: Helpers

    static let unsupported = QCError("Das geht mit diesem Dateityp nicht.")

    /// Edits keep the source format when ImageIO can write it (RAW, SVG … become PNG).
    static func sameFormat(_ src: URL) -> String {
        let ext = Formats.normalized(src.pathExtension)
        return Formats.imageTargets.contains(ext) ? ext : "png"
    }

    /// Re-encodes a video through `filter`, forcing even sizes and yuv420p so every player can open it.
    static func video(_ src: URL, filter: String, suffix: String, audio: [String] = ["-c:a", "copy"]) throws -> URL {
        try Converter.ffmpeg(src, src.pathExtension, args: ["-vf", "\(filter),scale=trunc(iw/2)*2:trunc(ih/2)*2", "-pix_fmt", "yuv420p"] + audio,
                             suffix: suffix)
    }

    static func canvas(width: Int, height: Int, like image: CGImage) throws -> CGContext {
        let space = image.colorSpace?.model == .rgb ? image.colorSpace! : CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw QCError("Das Bild ist zu groß.")
        }
        return ctx
    }

    static func make(_ ctx: CGContext) throws -> CGImage {
        guard let image = ctx.makeImage() else { throw QCError("Das Bild konnte nicht erstellt werden.") }
        return image
    }

    static func write(_ doc: PDFDocument, next src: URL, suffix: String) throws -> URL {
        let out = Formats.outputURL(for: src, ext: "pdf", suffix: suffix)
        guard doc.write(to: out) else { throw QCError("Das PDF konnte nicht gespeichert werden.") }
        return out
    }
}
