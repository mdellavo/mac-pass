// Draws the app icon and writes Support/AppIcon.icns. Run with scripts/make-icon.sh.
// Original artwork drawn with Core Graphics (no SF Symbols: their license excludes app icons).
import AppKit
import CoreGraphics

let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true) // an .iconset folder

func drawIcon(size: CGFloat) -> NSBitmapImageRep {
    let pixels = Int(size)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    let cg = context.cgContext
    cg.scaleBy(x: size / 1024, y: size / 1024)

    // macOS icon grid: an 824-point rounded square centred on a 1024 canvas, with a soft shadow.
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)
    cg.saveGState()
    cg.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: CGColor(gray: 0, alpha: 0.35))
    cg.addPath(tilePath)
    cg.setFillColor(CGColor(red: 0.13, green: 0.19, blue: 0.47, alpha: 1))
    cg.fillPath()
    cg.restoreGState()

    // Background gradient: indigo at the bottom to a brighter blue at the top.
    cg.saveGState()
    cg.addPath(tilePath)
    cg.clip()
    let colors = [CGColor(red: 0.15, green: 0.20, blue: 0.55, alpha: 1),
                  CGColor(red: 0.24, green: 0.45, blue: 0.93, alpha: 1)] as CFArray
    let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])!
    cg.drawLinearGradient(gradient, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])
    // A faint highlight across the top.
    cg.setFillColor(CGColor(gray: 1, alpha: 0.07))
    cg.fillEllipse(in: CGRect(x: -100, y: 560, width: 1224, height: 700))
    cg.restoreGState()

    // The key, tilted 45°: a round bow with a hole, a shaft, and two teeth.
    cg.saveGState()
    cg.translateBy(x: 512, y: 512)
    cg.rotate(by: -.pi / 4)
    let key = CGMutablePath()
    let bowCenter = CGPoint(x: -150, y: 0)
    key.addEllipse(in: CGRect(x: bowCenter.x - 150, y: -150, width: 300, height: 300))
    key.addRoundedRect(in: CGRect(x: -20, y: -42, width: 360, height: 84), cornerWidth: 20, cornerHeight: 20)
    key.addRect(CGRect(x: 230, y: -150, width: 62, height: 120))
    key.addRect(CGRect(x: 130, y: -128, width: 56, height: 98))
    cg.setShadow(offset: CGSize(width: 0, height: -8), blur: 18, color: CGColor(gray: 0, alpha: 0.3))
    cg.beginTransparencyLayer(auxiliaryInfo: nil)
    cg.addPath(key)
    cg.setFillColor(CGColor(red: 1, green: 0.98, blue: 0.93, alpha: 1))
    cg.fillPath()
    // The hole in the bow.
    cg.setBlendMode(.clear)
    cg.fillEllipse(in: CGRect(x: bowCenter.x - 62 - 40, y: -62, width: 124, height: 124))
    cg.endTransparencyLayer()
    cg.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
for (points, scales) in [(16, [1, 2]), (32, [1, 2]), (128, [1, 2]), (256, [1, 2]), (512, [1, 2])] {
    for scale in scales {
        let rep = drawIcon(size: CGFloat(points * scale))
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try rep.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name))
    }
}
