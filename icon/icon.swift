// Draws Farside's icon: the moon's far side, lit from behind. Small sizes get a thicker edge and less detail, or they turn into a dark blob.
// swiftc -O icon/icon.swift -o /tmp/icon && /tmp/icon /tmp/Farside.iconset && iconutil -c icns /tmp/Farside.iconset -o icon/Farside.icns
import AppKit
_ = NSApplication.shared
let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
func col(_ h: UInt32, _ a: CGFloat = 1) -> CGColor { CGColor(colorSpace: rgb, components: [CGFloat(h >> 16 & 255) / 255, CGFloat(h >> 8 & 255) / 255, CGFloat(h & 255) / 255, a])! }
func blend(_ c: [CGColor], _ at: [CGFloat]? = nil) -> CGGradient { CGGradient(colorsSpace: rgb, colors: c as CFArray, locations: at)! }
func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> CGRect { CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r) }
let past: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]

/// On a 1024 canvas, inside macOS's rounded square.
func draw(_ c: CGContext, small: Bool, scale: CGFloat) {
    let square = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 186, cornerHeight: 186, transform: nil)
    c.saveGState(); c.setShadow(offset: CGSize(width: 0, height: -10 * scale), blur: 24 * scale, color: col(0, 0.35)); c.addPath(square); c.setFillColor(col(0x0b0f1d)); c.fillPath(); c.restoreGState()
    c.saveGState(); defer { c.restoreGState() }; c.addPath(square); c.clip()
    c.drawLinearGradient(blend([col(0x060814), col(small ? 0x22306a : 0x182247)]), start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: past)
    if !small {
        var s: UInt64 = 5; func next() -> CGFloat { s = s &* 6364136223846793005 &+ 1442695040888963407; return CGFloat(s >> 40) / CGFloat(1 << 24) }
        for _ in 0..<46 { c.setFillColor(col(0xffffff, 0.25 + 0.6 * next())); c.fillEllipse(in: circle(110 + 804 * next(), 110 + 804 * next(), 2 + 4 * next())) }
    }
    c.drawRadialGradient(blend([col(0x9fd0ff, 0.95), col(0x4f8dff, small ? 0.75 : 0.5), col(0x4f8dff, 0)], [0, 0.35, 1]), startCenter: CGPoint(x: 530, y: 530), startRadius: 200, endCenter: CGPoint(x: 550, y: 550), endRadius: small ? 470 : 430, options: [])
    let r: CGFloat = small ? 300 : 268, off: CGFloat = small ? 44 : 13 // how far the dark disc sits from the bright one
    c.setFillColor(col(0xeaf5ff)); c.fillEllipse(in: circle(512 + off, 512 + off, r))
    let x = 512 - off, y = 512 - off
    c.addEllipse(in: circle(x, y, r)); c.clip()
    c.drawLinearGradient(blend([col(small ? 0x33406a : 0x3a4668), col(0x10152a)]), start: CGPoint(x: 700, y: 700), end: CGPoint(x: 330, y: 330), options: past)
    if small { return }
    for (a, b, q) in [(-0.35, 0.38, 0.19), (0.28, 0.12, 0.13), (-0.1, -0.3, 0.24), (0.42, -0.42, 0.11), (-0.62, -0.08, 0.1), (0.12, 0.62, 0.1)] as [(CGFloat, CGFloat, CGFloat)] {
        c.setFillColor(col(0x6a7aa8, 0.35)); c.fillEllipse(in: circle(x + a * r + 5, y + b * r - 6, q * r))
        c.setFillColor(col(0x0c1022, 0.55)); c.fillEllipse(in: circle(x + a * r, y + b * r, q * r))
    }
}
let folder = CommandLine.arguments[1]; try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] { for scale in [1, 2] {
    let n = points * scale, c = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0, space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.scaleBy(x: CGFloat(n) / 1024, y: CGFloat(n) / 1024); draw(c, small: points <= 32, scale: CGFloat(n) / 1024) // shadows ignore scaleBy
    try NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(folder)/icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"))
} }
