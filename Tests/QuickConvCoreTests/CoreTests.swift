import AppKit
import CoreImage
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import QuickConvCore

private func tempDir() -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("qc-test-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func size(_ url: URL) -> Int { (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0 }

private func writeTestImage(_ url: URL, type: UTType, gps: Bool = false) throws {
    let ctx = CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 1, alpha: 0.5)) // half transparent
    ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
    var props: [CFString: Any] = [:]
    if gps { props[kCGImagePropertyGPSDictionary] = [kCGImagePropertyGPSLatitude: 52.52, kCGImagePropertyGPSLatitudeRef: "N"] }
    try Converter.writeImage(ctx.makeImage()!, to: url, type: type, properties: props)
}

@Test func formatsAndNaming() throws {
    let png = URL(fileURLWithPath: "/x/a.PNG")
    #expect(Formats.targets(for: png).contains("webp"))
    #expect(!Formats.targets(for: png).contains("png"))
    #expect(Formats.targets(for: [png, URL(fileURLWithPath: "/x/b.mp4")]) == ["gif"])
    #expect(Formats.targets(for: [png, URL(fileURLWithPath: "/x/Ordner")]).isEmpty)
    #expect(Formats.kind(of: URL(fileURLWithPath: "/x/c.mkv")) == .video)
    #expect(Formats.targets(for: URL(fileURLWithPath: "/x/d.gif")).contains("mp4"))

    let dir = tempDir()
    FileManager.default.createFile(atPath: dir.appendingPathComponent("a.jpg").path, contents: Data())
    #expect(Formats.outputURL(for: dir.appendingPathComponent("a.png"), ext: "jpg").lastPathComponent == "a 2.jpg")
    #expect(Formats.outputURL(for: dir.appendingPathComponent("b.png"), ext: "jpg").lastPathComponent == "b.jpg")
}

@Test func wheelGeometry() {
    func at(_ dx: Double, _ dy: Double) -> Int? { WheelGeometry.index(dx: dx, dy: dy, count: 4, inner: 50, outer: 150) }
    #expect(at(0, 100) == 0)   // top
    #expect(at(-30, 100) == 0) // segment 0 is centered on top
    #expect(at(100, 0) == 1)   // right
    #expect(at(0, -100) == 2)  // bottom
    #expect(at(-100, 0) == 3)  // left
    #expect(at(10, 10) == nil) // center hole = cancel
    #expect(at(200, 0) == nil) // outside
}

@Test func convertsImagesAndPDFs() throws {
    let dir = tempDir()
    let png = dir.appendingPathComponent("bild.png")
    try writeTestImage(png, type: .png)
    for target in ["jpg", "heic", "avif", "webp", "tiff", "bmp", "ico", "gif", "pdf"] {
        let out = try Converter.convert(png, to: target)
        #expect(size(out) > 0, "\(target)")
    }
    // JPEG has no alpha: transparent pixels must land on white, not black.
    let jpg = try Converter.loadImage(dir.appendingPathComponent("bild.jpg")).cgImage
    let pixel = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    pixel.draw(jpg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    let red = pixel.data!.load(as: UInt8.self)
    #expect(red > 100, "transparent area turned dark (\(red))")

    let pages = try Converter.convert(dir.appendingPathComponent("bild.pdf"), to: "png")
    #expect(size(pages) > 0)

    let merged = try Actions.mergeToPDF([png, dir.appendingPathComponent("bild.pdf")])
    #expect(PDFDocument(url: merged)?.pageCount == 2)
    #expect(size(try Actions.compress(dir.appendingPathComponent("bild.jpg"))) > 0)
    #expect(size(try Actions.zip([png, merged])) > 0)
}

@Test func stripsGPS() throws {
    let dir = tempDir()
    let jpg = dir.appendingPathComponent("ort.jpg")
    try writeTestImage(jpg, type: .jpeg, gps: true)
    func gps(_ url: URL) -> Any? {
        (CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithURL(url as CFURL, nil)!, 0, nil) as? [CFString: Any])?[kCGImagePropertyGPSDictionary]
    }
    #expect(gps(jpg) != nil)
    #expect(gps(try Actions.stripMetadata(jpg)) == nil)
}

@Test func readsQRCode() throws {
    let dir = tempDir()
    let filter = CIFilter(name: "CIQRCodeGenerator", parameters: ["inputMessage": Data("quickconv".utf8)])!
    let qr = filter.outputImage!.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
    let cg = CIContext().createCGImage(qr, from: qr.extent.insetBy(dx: -40, dy: -40))!
    let url = dir.appendingPathComponent("qr.png")
    try Converter.writeImage(cg, to: url, type: .png, properties: [:])
    #expect(try Actions.readQRCodes([url]) == ["quickconv"])
}

@Test func convertsDocuments() throws {
    let dir = tempDir()
    let rtf = dir.appendingPathComponent("brief.rtf")
    let text = NSAttributedString(string: String(repeating: "Hallo QuickConv. ", count: 600),
                                  attributes: [.font: NSFont.boldSystemFont(ofSize: 14)])
    try text.data(from: NSRange(location: 0, length: text.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        .write(to: rtf)
    for target in ["docx", "odt", "html", "txt", "doc", "pdf"] {
        #expect(size(try Converter.convert(rtf, to: target)) > 0, "\(target)")
    }
    let pdf = PDFDocument(url: dir.appendingPathComponent("brief.pdf"))!
    #expect(pdf.pageCount >= 2)
    #expect(pdf.string?.contains("Hallo QuickConv") == true)
    #expect(size(try Converter.convert(dir.appendingPathComponent("brief.docx"), to: "pdf")) > 0)
}

@Test func effectsOnImagesAndPDFs() throws {
    let dir = tempDir()
    let png = dir.appendingPathComponent("bild.png")
    try writeTestImage(png, type: .png) // 64 × 48
    func size(_ url: URL) throws -> [Int] { let i = try Converter.loadImage(url).cgImage; return [i.width, i.height] }
    #expect(try size(Effects.rotate(png)) == [48, 64])
    #expect(try size(Effects.halfSize(png)) == [32, 24])
    #expect(try size(Effects.square(png)) == [48, 48])
    #expect(try size(Effects.grayscale(png)) == [64, 48])

    // OCR on rendered text
    let ctx = CGContext(data: nil, width: 700, height: 160, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.setFillColor(.white)
    ctx.fill(CGRect(x: 0, y: 0, width: 700, height: 160))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    NSAttributedString(string: "QuickConv 2026", attributes: [.font: NSFont.boldSystemFont(ofSize: 64), .foregroundColor: NSColor.black])
        .draw(at: CGPoint(x: 20, y: 40))
    NSGraphicsContext.restoreGraphicsState()
    let textPNG = dir.appendingPathComponent("text.png")
    try Converter.writeImage(ctx.makeImage()!, to: textPNG, type: .png, properties: [:])
    #expect(try Effects.recognizeText([textPNG]).contains("QuickConv"))

    // PDF: two pages → split into two files, rotate every page
    let twoPages = try Actions.mergeToPDF([png, textPNG])
    let folder = try Effects.splitPages(twoPages)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["Seite 1.pdf", "Seite 2.pdf"])
    #expect(PDFDocument(url: try Effects.rotate(twoPages))?.page(at: 0)?.rotation == 90)
}

@Test(.enabled(if: Tools.path("ffmpeg") != nil)) func effectsOnVideoAndAudio() throws {
    let dir = tempDir()
    let mp4 = dir.appendingPathComponent("clip.mp4")
    try Tools.run("ffmpeg", ["-loglevel", "error", "-f", "lavfi", "-i", "testsrc=duration=2:size=320x240:rate=15",
                             "-f", "lavfi", "-i", "sine=duration=2", "-shortest", "-c:v", "libx264", "-pix_fmt", "yuv420p",
                             "-c:a", "aac", mp4.path])
    for effect in [Effects.rotate, Effects.halfSize, Effects.grayscale, Effects.mute, Effects.speedUp, Effects.normalize, Effects.snapshot] {
        #expect(size(try effect(mp4)) > 0)
    }
    let mp3 = try Converter.convert(mp4, to: "mp3")
    #expect(size(try Effects.speedUp(mp3)) > 0)
    #expect(size(try Effects.normalize(mp3)) > 0)
}

@Test(.enabled(if: Tools.path("ffmpeg") != nil)) func convertsVideoAndAudio() throws {
    let dir = tempDir()
    let mov = dir.appendingPathComponent("clip.mov")
    try Tools.run("ffmpeg", ["-loglevel", "error", "-f", "lavfi", "-i", "testsrc=duration=1:size=321x241:rate=15",
                             "-f", "lavfi", "-i", "sine=duration=1", "-shortest", "-c:v", "libx264", "-pix_fmt", "yuv444p",
                             "-c:a", "aac", "-metadata", "title=geheim", mov.path])
    for target in ["mp4", "mkv", "webm", "gif", "mp3", "m4a", "wav"] {
        #expect(size(try Converter.convert(mov, to: target)) > 0, "\(target)")
    }
    for target in ["flac", "opus", "aiff"] {
        #expect(size(try Converter.convert(dir.appendingPathComponent("clip.mp3"), to: target)) > 0, "\(target)")
    }
    #expect(size(try Actions.compress(mov)) > 0)
    #expect(size(try Actions.stripMetadata(mov)) > 0)
}

@Test func mirrorUnpackAndInfo() throws {
    let dir = tempDir()
    // Left half red, right half blue → mirrored, the left edge is blue.
    let ctx = CGContext(data: nil, width: 4, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
    ctx.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1)); ctx.fill(CGRect(x: 2, y: 0, width: 2, height: 2))
    let png = dir.appendingPathComponent("farben.png")
    try Converter.writeImage(ctx.makeImage()!, to: png, type: .png, properties: [:])
    let mirrored = try Converter.loadImage(try Effects.mirror(png)).cgImage
    let rep = NSBitmapImageRep(cgImage: mirrored)
    #expect(rep.colorAt(x: 0, y: 0)!.blueComponent > 0.9)
    #expect(rep.colorAt(x: 3, y: 0)!.redComponent > 0.9)

    #expect(Actions.info(png).contains("4 × 2 px"))

    let zip = try Actions.zip([png])
    #expect(Actions.isArchive(zip))
    let folder = try Actions.unpack(zip)
    #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("farben.png").path))
}

@Test func moveRenamesAndSkips() throws {
    let src = tempDir(), dst = tempDir()
    for name in ["a.txt", "Makefile"] {
        try Data("x".utf8).write(to: src.appendingPathComponent(name))
        try Data("old".utf8).write(to: dst.appendingPathComponent(name))
    }
    let moved = try Actions.move([src.appendingPathComponent("a.txt"), src.appendingPathComponent("Makefile")], to: dst)
    #expect(moved.map(\.lastPathComponent) == ["a 2.txt", "Makefile 2"])
    #expect(try String(contentsOf: dst.appendingPathComponent("a.txt"), encoding: .utf8) == "old") // nothing overwritten
    // A file already in the target folder stays where it is instead of becoming "a 3.txt".
    #expect(try Actions.move([dst.appendingPathComponent("a.txt")], to: dst).isEmpty)
}
