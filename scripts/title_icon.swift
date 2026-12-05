// Picks the cleanest title-screen frame from a hi-res capture and makes the
// app icon from it. scripts/capture_title.sh runs the game to capture the
// frames and then this; it can also be run by hand:
//
//     swiftc -O scripts/title_icon.swift -o /tmp/title_icon
//     /tmp/title_icon <capture dir> <output dir>
//
// The capture dir holds frame_NNNNNN.bmp files written by the renderer
// (DT_CAPTURE_DIR, see dt_plume.cpp): top-down 32-bit BGRA. Written to the
// output dir:
//   title.png        the chosen frame, full size: no PRESS START BUTTON
//   icon.png         1024 x 1024, opaque, square: iPhone / iPad (the system
//                    rounds the corners) and Windows
//   icon_mac.png     1024 x 1024: the same as a macOS icon, a rounded square
//                    on Apple's icon grid (824 points of 1024) with a shadow
//   icon_back.png    1024 x 1024, the icon without its logo (visionOS back layer)
//   icon_front.png   1024 x 1024, the logo alone on transparent (front layer)
//
// The icon: the title screen's rainbow stripe along the top edge, the same
// mirrored along the bottom (the real bottom band carries the (C)SEGA line),
// and the whole logo on white between them, filling the width. The checkered
// bands above and below the stripes are left out.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct Frame {
    let width: Int
    let height: Int
    var rgba: [UInt8]   // row 0 at the top, alpha 255

    func pixel(_ x: Int, _ y: Int) -> (UInt8, UInt8, UInt8) {
        let i = (y * width + x) * 4
        return (rgba[i], rgba[i + 1], rgba[i + 2])
    }
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(("title_icon: " + message + "\n").data(using: .utf8)!)
    exit(1)
}

// The renderer's BMP: BITMAPINFOHEADER, 32 bpp BGRA, negative height = top-down.
// Its alpha byte is whatever the render target held, so it is ignored.
func loadBMP(_ path: String) -> Frame? {
    guard let data = FileManager.default.contents(atPath: path), data.count > 54 else { return nil }
    return data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Frame? in
        func u32(_ at: Int) -> UInt32 { raw.loadUnaligned(fromByteOffset: at, as: UInt32.self) }
        guard raw[0] == 0x42, raw[1] == 0x4D, raw.loadUnaligned(fromByteOffset: 28, as: UInt16.self) == 32
        else { return nil }
        let offset = Int(u32(10))
        let width = Int(Int32(bitPattern: u32(18)))
        let signedHeight = Int(Int32(bitPattern: u32(22)))
        let height = abs(signedHeight)
        guard width > 0, height > 0, data.count >= offset + width * height * 4 else { return nil }
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            let srcRow = signedHeight < 0 ? y : height - 1 - y
            let src = offset + srcRow * width * 4
            let dst = y * width * 4
            for x in 0..<width {
                rgba[dst + x * 4 + 0] = raw[src + x * 4 + 2]
                rgba[dst + x * 4 + 1] = raw[src + x * 4 + 1]
                rgba[dst + x * 4 + 2] = raw[src + x * 4 + 0]
            }
        }
        return Frame(width: width, height: height, rgba: rgba)
    }
}

func isWhite(_ p: (UInt8, UInt8, UInt8), _ floor: UInt8 = 235) -> Bool {
    p.0 >= floor && p.1 >= floor && p.2 >= floor
}

// Counts over a normalized rectangle, sampled every `step` pixels.
func count(_ f: Frame, _ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double,
           step: Int = 2, _ test: ((UInt8, UInt8, UInt8)) -> Bool) -> Int {
    var n = 0
    for y in stride(from: Int(y0 * Double(f.height)), to: Int(y1 * Double(f.height)), by: step) {
        for x in stride(from: Int(x0 * Double(f.width)), to: Int(x1 * Double(f.width)), by: step) {
            if test(f.pixel(x, y)) { n += 1 }
        }
    }
    return n
}

// ---- choose the frame -------------------------------------------------------

let args = CommandLine.arguments
guard args.count == 3 else { fail("usage: title_icon <capture dir> <output dir>") }
let captureDir = args[1]
let outDir = args[2]
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

let names = ((try? FileManager.default.contentsOfDirectory(atPath: captureDir)) ?? [])
    .filter { $0.hasPrefix("frame_") && $0.hasSuffix(".bmp") }.sorted()
guard !names.isEmpty else { fail("no frame_*.bmp in \(captureDir)") }

// PRESS START BUTTON sits on the white just above the bottom rainbow stripe;
// the logo is black ink across the middle. The title screen has both the
// logo and, in the bottom band, the yellow (C)SEGA line.
struct Score { let name: String; let text: Int; let ink: Int; let sega: Int }
var scores: [Score] = []
for name in names {
    guard let f = loadBMP(captureDir + "/" + name) else { print("  \(name): unreadable"); continue }
    let text = count(f, 0.30, 0.815, 0.70, 0.852) { !isWhite($0, 200) }
    let ink = count(f, 0.15, 0.16, 0.85, 0.80) { $0.0 < 60 && $0.1 < 60 && $0.2 < 60 }
    let sega = count(f, 0.43, 0.88, 0.57, 0.95) { $0.0 > 200 && $0.1 > 160 && $0.2 < 90 }
    scores.append(Score(name: name, text: text, ink: ink, sega: sega))
    print("  \(name): press-start \(text), logo ink \(ink), (C)SEGA \(sega)")
}
let titles = scores.filter { $0.sega > 50 && $0.ink > 1000 }
guard let fewestText = titles.map(\.text).min() else { fail("no frame shows the title screen") }
// Of the frames without the prompt, the one with the most ink: the logo fully faded in.
guard let best = titles.filter({ $0.text <= fewestText }).max(by: { $0.ink < $1.ink }) else {
    fail("no title frame")
}
if best.text > 20 { print("  warning: every title frame shows some of PRESS START BUTTON") }
print("chose \(best.name)")
guard let frame = loadBMP(captureDir + "/" + best.name) else { fail("cannot reload \(best.name)") }

// ---- images -----------------------------------------------------------------

let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

func makeImage(_ rgba: [UInt8], _ w: Int, _ h: Int, alpha: Bool) -> CGImage {
    let provider = CGDataProvider(data: Data(rgba) as CFData)!
    let info: CGImageAlphaInfo = alpha ? .last : .noneSkipLast
    return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                   space: sRGB, bitmapInfo: CGBitmapInfo(rawValue: info.rawValue),
                   provider: provider, decode: nil, shouldInterpolate: true,
                   intent: .defaultIntent)!
}

func writePNG(_ image: CGImage, _ name: String) {
    let url = URL(fileURLWithPath: outDir + "/" + name)
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString,
                                                     1, nil) else { fail("cannot write \(name)") }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { fail("cannot write \(name)") }
    print("wrote \(url.path) (\(image.width) x \(image.height))")
}

func canvas(_ size: Int, alpha: Bool) -> CGContext {
    let info: CGImageAlphaInfo = alpha ? .premultipliedLast : .noneSkipLast
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                        bytesPerRow: size * 4, space: sRGB, bitmapInfo: info.rawValue)!
    ctx.interpolationQuality = .high
    return ctx
}

let full = makeImage(frame.rgba, frame.width, frame.height, alpha: false)
writePNG(full, "title.png")

// The white field: down and up from the middle of the frame, in a column left
// of the logo, to the first non-white row.
let column = Int(0.06 * Double(frame.width))
var whiteTop = frame.height / 2
while whiteTop > 0 && isWhite(frame.pixel(column, whiteTop - 1)) { whiteTop -= 1 }
var whiteBottom = frame.height / 2
while whiteBottom < frame.height && isWhite(frame.pixel(column, whiteBottom)) { whiteBottom += 1 }

// The logo: every non-white pixel inside the white field.
var minX = frame.width, minY = frame.height, maxX = -1, maxY = -1
for y in whiteTop..<whiteBottom {
    for x in 0..<frame.width where !isWhite(frame.pixel(x, y), 245) {
        minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
    }
}
guard maxX > minX, maxY > minY else { fail("no logo found in the white field") }
let pad = frame.height / 200   // keep the anti-aliased rim
let logoRect = CGRect(x: max(0, minX - pad), y: max(whiteTop, minY - pad),
                      width: min(frame.width, maxX + pad) - max(0, minX - pad),
                      height: min(whiteBottom, maxY + pad) - max(whiteTop, minY - pad))
// The rainbow stripe: up from the white field to the first grey row (the
// checkered band is black, white and greys; the stripe is all colour).
func isGrey(_ p: (UInt8, UInt8, UInt8)) -> Bool {
    Int(max(p.0, p.1, p.2)) - Int(min(p.0, p.1, p.2)) < 24
}
var stripeTop = whiteTop
while stripeTop > 0 && !isGrey(frame.pixel(column, stripeTop - 1)) { stripeTop -= 1 }
guard whiteTop - stripeTop > 4 else { fail("no rainbow stripe above the white field") }
print("white field rows \(whiteTop)..<\(whiteBottom), stripe rows \(stripeTop)..<\(whiteTop), logo \(logoRect)")

let size = 1024
let s = Double(size) / Double(frame.height)          // the stripe keeps the frame's proportions
let bandH = Double(whiteTop - stripeTop) * s
// A square's width of the stripe from the middle: it is the same all across.
let bandSrc = CGRect(x: (frame.width - frame.height) / 2, y: stripeTop,
                     width: frame.height, height: whiteTop - stripeTop)
let band = full.cropping(to: bandSrc)!
let logo = full.cropping(to: logoRect)!

// The logo fills the width bar a 4% margin each side; never taller than the field allows.
let fieldH = Double(size) - 2 * bandH
let fit = min(0.92 * Double(size) / logoRect.width, 0.84 * fieldH / logoRect.height)
let logoW = logoRect.width * fit, logoH = logoRect.height * fit
// CG's origin is bottom left: the field runs from bandH up to size - bandH.
let logoDst = CGRect(x: (Double(size) - logoW) / 2, y: bandH + (fieldH - logoH) / 2,
                     width: logoW, height: logoH)

func drawBands(_ ctx: CGContext) {
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
    ctx.draw(band, in: CGRect(x: 0, y: Double(size) - bandH, width: Double(size), height: bandH))
    ctx.saveGState()   // the bottom stripe: the top one upside down
    ctx.translateBy(x: 0, y: bandH)
    ctx.scaleBy(x: 1, y: -1)
    ctx.draw(band, in: CGRect(x: 0, y: 0, width: Double(size), height: bandH))
    ctx.restoreGState()
}

let iconCtx = canvas(size, alpha: false)
drawBands(iconCtx)
iconCtx.draw(logo, in: logoDst)
writePNG(iconCtx.makeImage()!, "icon.png")

let backCtx = canvas(size, alpha: false)
drawBands(backCtx)
writePNG(backCtx.makeImage()!, "icon_back.png")

// The front layer: the logo with its white taken out ("colour to alpha"), so
// its anti-aliased edges blend onto whatever is behind it.
var cut = [UInt8](repeating: 0, count: Int(logoRect.width) * Int(logoRect.height) * 4)
let lw = Int(logoRect.width)
for y in 0..<Int(logoRect.height) {
    for x in 0..<lw {
        let p = frame.pixel(Int(logoRect.minX) + x, Int(logoRect.minY) + y)
        let a = Double(max(255 - Int(p.0), 255 - Int(p.1), 255 - Int(p.2))) / 255
        let i = (y * lw + x) * 4
        guard a > 0 else { continue }
        func unwhite(_ c: UInt8) -> UInt8 {
            UInt8(max(0, min(255, (255 - (255 - Double(c)) / a).rounded())))
        }
        cut[i] = unwhite(p.0); cut[i + 1] = unwhite(p.1); cut[i + 2] = unwhite(p.2)
        cut[i + 3] = UInt8((a * 255).rounded())
    }
}
let frontCtx = canvas(size, alpha: true)
frontCtx.draw(makeImage(cut, lw, Int(logoRect.height), alpha: true), in: logoDst)
writePNG(frontCtx.makeImage()!, "icon_front.png")

// macOS: the square inset to Apple's grid (an 824 x 824 rounded square in a
// 1024 canvas), with the drop shadow macOS icons carry.
let macCtx = canvas(size, alpha: true)
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let rounded = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)
macCtx.saveGState()
macCtx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28,
                 color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.35))
macCtx.addPath(rounded)
macCtx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
macCtx.fillPath()
macCtx.restoreGState()
macCtx.addPath(rounded)
macCtx.clip()
macCtx.draw(iconCtx.makeImage()!, in: tile)
writePNG(macCtx.makeImage()!, "icon_mac.png")
