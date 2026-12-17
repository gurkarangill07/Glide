// From the source directory, run: swift MakeIcon.swift [scratch-directory]
// All coordinates are in a 1024-point, top-left-origin design space.
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

private let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
private func color(_ rgb: Int, _ alpha: CGFloat = 1) -> CGColor {
    let components = [CGFloat((rgb >> 16) & 255) / 255, CGFloat((rgb >> 8) & 255) / 255,
                      CGFloat(rgb & 255) / 255, alpha]
    return CGColor(colorSpace: srgb, components: components)!
}

private func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

private func context(_ size: Int) -> CGContext {
    CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
              space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}

private func artwork(size: Int) -> CGImage {
    let c = context(size)
    let scale = CGFloat(size)/1024
    c.scaleBy(x: scale, y: scale)
    c.translateBy(x: 0, y: 1024)
    c.scaleBy(x: 1, y: -1)

    func fill(_ path: CGPath, _ value: CGColor) {
        c.setFillColor(value)
        c.addPath(path)
        c.fillPath()
    }
    func shade(_ path: CGPath, _ start: CGPoint, _ end: CGPoint, _ colors: [CGColor]) {
        c.saveGState()
        c.addPath(path)
        c.clip()
        let gradient = CGGradient(colorsSpace: srgb, colors: colors as CFArray, locations: nil)!
        c.drawLinearGradient(gradient, start: start, end: end,
                             options: [.drawsAfterEndLocation, .drawsBeforeStartLocation])
        c.restoreGState()
    }
    func glow(_ origin: CGPoint, _ radius: CGFloat, _ rgb: Int, _ strength: CGFloat) {
        let colors = [color(rgb, strength), color(rgb, strength*0.42), color(rgb, 0)]
        let gradient = CGGradient(colorsSpace: srgb, colors: colors as CFArray, locations: nil)!
        c.drawRadialGradient(gradient, startCenter: origin, startRadius: 0,
                             endCenter: origin, endRadius: radius, options: [])
    }
    func shadow(_ path: CGPath, _ y: CGFloat, _ blur: CGFloat, _ value: CGColor, _ base: CGColor) {
        c.saveGState()
        c.setShadow(offset: CGSize(width: 0, height: -y*scale), blur: blur*scale, color: value)
        fill(path, base)
        c.restoreGState()
    }
    func edge(_ path: CGPath, _ width: CGFloat, _ value: CGColor) {
        c.addPath(path)
        c.setLineWidth(width)
        c.setStrokeColor(value)
        c.setLineJoin(.round)
        c.strokePath()
    }

    // Continuous corners, inset to the macOS optical grid.
    let tile = CGMutablePath()
    tile.move(to: pt(357, 100))
    tile.addLine(to: pt(667, 100))
    tile.addCurve(to: pt(869, 155), control1: pt(769, 100), control2: pt(821, 109))
    tile.addCurve(to: pt(924, 357), control1: pt(915, 203), control2: pt(924, 255))
    tile.addLine(to: pt(924, 667))
    tile.addCurve(to: pt(869, 869), control1: pt(924, 769), control2: pt(915, 821))
    tile.addCurve(to: pt(667, 924), control1: pt(821, 915), control2: pt(769, 924))
    tile.addLine(to: pt(357, 924))
    tile.addCurve(to: pt(155, 869), control1: pt(255, 924), control2: pt(203, 915))
    tile.addCurve(to: pt(100, 667), control1: pt(109, 821), control2: pt(100, 769))
    tile.addLine(to: pt(100, 357))
    tile.addCurve(to: pt(155, 155), control1: pt(100, 255), control2: pt(109, 203))
    tile.addCurve(to: pt(357, 100), control1: pt(203, 109), control2: pt(255, 100))
    tile.closeSubpath()
    shadow(tile, 12, 24, color(0x111539, 0.25), color(0x4334CF))
    shade(tile, pt(280, 96), pt(663, 940), [color(0x5495FF), color(0x414BF0), color(0x3412B7)])
    c.addPath(tile)
    c.clip()
    glow(pt(121, 184), 560, 0x6FEFFF, 0.70)
    glow(pt(888, 174), 627, 0xBD79FF, 0.80)
    glow(pt(115, 713), 476, 0x124EFF, 0.65)
    glow(pt(824, 873), 398, 0x772CFF, 0.68)
    let reflection = CGMutablePath()
    reflection.move(to: pt(89, 700))
    reflection.addCurve(to: pt(941, 214), control1: pt(435, 599), control2: pt(776, 417))
    reflection.addLine(to: pt(948, 80))
    reflection.addLine(to: pt(82, 80))
    reflection.closeSubpath()
    shade(reflection, pt(112, 655), pt(735, 212), [color(0x9BEFFF, 0.17), color(0xDBFAFF, 0)])
    edge(tile, 12, color(0xFFFFFF, 0.09))
    edge(tile, 4, color(0xEDFFFF, 0.29))

    // The shadow follows one silhouette. Adjacent facets overlap inside that clip.
    let nose = pt(807, 224)
    let crease = pt(388, 545)
    let hem = pt(491, 589)
    let tail = pt(429, 731)
    let wing = CGMutablePath()
    wing.move(to: pt(235, 451))
    wing.addLine(to: pt(769, 232))
    wing.addCurve(to: pt(800, 259), control1: pt(794, 222), control2: pt(807, 234))
    wing.addLine(to: pt(664, 746))
    wing.addCurve(to: pt(619, 759), control1: pt(657, 771), control2: pt(640, 776))
    wing.addLine(to: pt(526, 641))
    wing.addLine(to: pt(449, 722))
    wing.addCurve(to: pt(416, 710), control1: pt(434, 738), control2: pt(419, 733))
    wing.addLine(to: crease)
    wing.addLine(to: pt(233, 493))
    wing.addCurve(to: pt(235, 451), control1: pt(210, 485), control2: pt(211, 461))
    wing.closeSubpath()
    shadow(wing, 35, 56, color(0x120C65, 0.40), color(0x653ECD))
    shadow(wing, 9, 14, color(0x120C65, 0.25), color(0x653ECD))
    c.addPath(wing)
    c.clip()

    func facet(_ points: [CGPoint], _ a: CGPoint, _ b: CGPoint, _ colors: [CGColor]) {
        let path = CGMutablePath()
        path.addLines(between: points)
        path.closeSubpath()
        shade(path, a, b, colors)
    }
    shade(wing, nose, tail, [color(0xC7EDFF), color(0x8994FF), color(0x6152DC)])
    facet([tail, hem, pt(550, 652), pt(452, 748), pt(416, 744)], hem, pt(456, 716),
          [color(0x493BAF), color(0x9375FC)])
    facet([pt(160, 446), pt(840, 158), nose, crease, pt(160, 494)], pt(465, 318), pt(522, 511),
          [color(0xF5FFFF), color(0xFFFFFF), color(0xBBEFFF)])
    facet([nose, hem, pt(644, 831), pt(868, 267)], pt(557, 429), pt(718, 676),
          [color(0xFFFFFF), color(0xDDFFFF), color(0xA7D8FF), color(0xC9B7FF)])
    edge(wing, 6, color(0xFFFFFF, 0.25))
    return c.makeImage()!
}

let scratch = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? ".build")
let iconset = scratch.appendingPathComponent("Glide.iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
let master = artwork(size: 2048)
for side in [16, 32, 128, 256, 512] {
    for multiplier in [1, 2] {
        let pixels = side * multiplier
        let suffix = multiplier == 2 ? "@2x" : ""
        let file = iconset.appendingPathComponent("icon_\(side)x\(side)\(suffix).png")
        let target = context(pixels)
        target.interpolationQuality = .high
        target.draw(master, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
        let destination = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, target.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(destination))
    }
}
let result = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Glide.icns")
let converter = Process()
converter.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
converter.arguments = ["-c", "icns", iconset.path, "-o", result.path]
try converter.run()
converter.waitUntilExit()
guard converter.terminationStatus == 0 else {
    fputs("iconutil could not package the PNGs at \(iconset.path). Run this script from Terminal.\n", stderr)
    exit(1)
}
print(result.path)
