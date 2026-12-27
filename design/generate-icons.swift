import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}
func rounded(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> CGPath {
    CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil)
}
func gradient(_ ctx: CGContext, _ path: CGPath, _ colors: [CGColor], _ a: CGPoint, _ b: CGPoint) {
    ctx.saveGState()
    ctx.addPath(path); ctx.clip()
    let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: nil)!
    ctx.drawLinearGradient(g, start: a, end: b, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()
}
func stroke(_ ctx: CGContext, _ path: CGPath, _ c: CGColor, _ width: CGFloat) {
    ctx.addPath(path); ctx.setStrokeColor(c); ctx.setLineWidth(width); ctx.strokePath()
}
func line(_ ctx: CGContext, _ points: [CGPoint], _ c: CGColor, _ width: CGFloat) {
    guard let first = points.first else { return }
    ctx.setLineCap(.round); ctx.setLineJoin(.round); ctx.move(to: first)
    for p in points.dropFirst() { ctx.addLine(to: p) }
    ctx.setStrokeColor(c); ctx.setLineWidth(width); ctx.strokePath()
}
func backdrop(_ ctx: CGContext) {
    let full = rounded(0, 0, 1000, 1000, 0)
    gradient(ctx, full, [color(0x243C76), color(0x172552), color(0x101536)], CGPoint(x: 70,y: 0), CGPoint(x: 860,y: 1000))
    ctx.saveGState()
    ctx.addPath(full); ctx.clip()
    let glow = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: [color(0x22B9BC, 0.37), color(0x22B9BC, 0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 850,y: 800), startRadius: 0,
        endCenter: CGPoint(x: 850,y: 800), endRadius: 600, options: [])
    ctx.restoreGState()
}
func mark(_ ctx: CGContext) {
    // The rear desktop and its stand.
    let stand = CGMutablePath()
    stand.move(to: CGPoint(x: 371,y: 574)); stand.addLine(to: CGPoint(x: 360,y: 646))
    stand.addQuadCurve(to: CGPoint(x: 330,y: 668), control: CGPoint(x: 357,y: 664))
    stand.addLine(to: CGPoint(x: 490,y: 668))
    stand.addQuadCurve(to: CGPoint(x: 460,y: 646), control: CGPoint(x: 463,y: 663))
    stand.addLine(to: CGPoint(x: 449,y: 574)); stand.closeSubpath()
    gradient(ctx, stand, [color(0x8DADFF),color(0x435EAD),color(0x293D79)], CGPoint(x: 350,y: 570), CGPoint(x: 460,y: 680))
    stroke(ctx, stand, color(0xB7D5FF,0.65), 3)
    let rear = rounded(174, 258, 496, 340, 50)
    ctx.saveGState(); ctx.setShadow(offset: CGSize(width: 0,height: 18), blur: 24, color: color(0x050D2E,0.65))
    ctx.addPath(rear); ctx.setFillColor(color(0x182754)); ctx.fillPath(); ctx.restoreGState()
    gradient(ctx, rear, [color(0xE0F4FF),color(0x759BF5),color(0x3B579D),color(0xB2CFFF)],
        CGPoint(x: 185,y: 258), CGPoint(x: 640,y: 620))
    stroke(ctx, rear, color(0xECF8FF,0.8), 3)
    let screen = rounded(192, 276, 460, 300, 35)
    gradient(ctx, screen, [color(0x466DF4),color(0x2557CB),color(0x142A75)], CGPoint(x: 200,y: 270), CGPoint(x: 620,y: 580))
    ctx.saveGState(); ctx.addPath(screen); ctx.clip()
    let wave = CGMutablePath()
    wave.move(to: CGPoint(x: 170,y: 515))
    wave.addCurve(to: CGPoint(x: 680,y: 318), control1: CGPoint(x: 350,y: 525), control2: CGPoint(x: 380,y: 300))
    wave.addLine(to: CGPoint(x: 680,y: 600)); wave.addLine(to: CGPoint(x: 170,y: 600)); wave.closeSubpath()
    gradient(ctx, wave, [color(0x6CA8FF,0.85),color(0x4166E8,0.2)], CGPoint(x: 290,y: 365), CGPoint(x: 540,y: 590))
    ctx.restoreGState()
    stroke(ctx, screen, color(0x14275E,0.8), 3)
    // The tablet sits in front, with its own luminous glass rim.
    let tablet = rounded(510, 425, 326, 246, 42)
    ctx.saveGState(); ctx.setShadow(offset: CGSize(width: 0,height: 15), blur: 23, color: color(0x081335,0.7))
    ctx.addPath(tablet); ctx.setFillColor(color(0x123C59)); ctx.fillPath(); ctx.restoreGState()
    gradient(ctx, tablet, [color(0xE0FFFF),color(0x6AF0E3),color(0x259FAF),color(0x88E7E7)],
        CGPoint(x: 520,y: 425), CGPoint(x: 820,y: 680))
    stroke(ctx, tablet, color(0xE4FFFF,0.95), 3)
    let display = rounded(525, 440, 296, 215, 30)
    gradient(ctx, display, [color(0x71F1D7),color(0x24B5BD),color(0x147697)],
        CGPoint(x: 530,y: 440), CGPoint(x: 820,y: 660))
    stroke(ctx, display, color(0x146681,0.8), 2)
    // An arrow makes the direction of the extended display clear at small sizes.
    line(ctx, [CGPoint(x: 601,y: 548),CGPoint(x: 738,y: 548)], color(0xE5FFF6,0.94), 13)
    line(ctx, [CGPoint(x: 701,y: 511),CGPoint(x: 738,y: 548),CGPoint(x: 701,y: 585)], color(0xE5FFF6,0.94), 13)
}
func render(_ size: Int, kind: String) -> CGImage {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.translateBy(x: 0, y: CGFloat(size)); ctx.scaleBy(x: CGFloat(size)/1000, y: -CGFloat(size)/1000)
    if kind == "mac" {
        let tile = rounded(80, 80, 840, 840, 188)
        ctx.saveGState(); ctx.setShadow(offset: CGSize(width: 0,height: 12), blur: 16, color: color(0x000000,0.3))
        ctx.addPath(tile); ctx.setFillColor(color(0x182451)); ctx.fillPath(); ctx.restoreGState()
        ctx.saveGState(); ctx.addPath(tile); ctx.clip()
        ctx.translateBy(x: 80,y: 80); ctx.scaleBy(x: 0.84,y: 0.84)
        backdrop(ctx); mark(ctx); ctx.restoreGState()
        stroke(ctx, tile, color(0xB9D7FF,0.38), 3)
    } else if kind == "background" {
        backdrop(ctx)
    } else {
        ctx.translateBy(x: 500,y: 500); ctx.scaleBy(x: 0.83,y: 0.83); ctx.translateBy(x: -500,y: -500)
        mark(ctx)
    }
    return ctx.makeImage()!
}
func save(_ image: CGImage, _ path: String) {
    let url = root.appendingPathComponent(path)
    try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, nil)
    precondition(CGImageDestinationFinalize(dest))
}
save(render(1024, kind: "mac"), "design/AndroidSideCar-mac.png")
save(render(432, kind: "background"), "android/app/src/main/res/drawable-nodpi/icon_background.png")
save(render(432, kind: "foreground"), "android/app/src/main/res/drawable-nodpi/icon_foreground.png")
let mac = render(1024, kind: "mac")
for (name, size) in [("icon_16x16",16),("icon_16x16@2x",32),("icon_32x32",32),("icon_32x32@2x",64),
                     ("icon_128x128",128),("icon_128x128@2x",256),("icon_256x256",256),
                     ("icon_256x256@2x",512),("icon_512x512",512),("icon_512x512@2x",1024)] {
    save(render(size, kind: "mac"), "design/AndroidSideCar.iconset/\(name).png")
}
