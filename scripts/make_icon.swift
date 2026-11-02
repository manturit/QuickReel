import AppKit

// Renders the QuickReel app icon into an .iconset folder (argument 1).
let outDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

func render(_ px: Int) -> Data {
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let s = CGFloat(px) / 1024
    ctx.scaleBy(x: s, y: s)

    // Background squircle with a violet gradient.
    let bg = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824),
                    cornerWidth: 185, cornerHeight: 185, transform: nil)
    ctx.saveGState()
    ctx.addPath(bg)
    ctx.clip()
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                              colors: [CGColor(red: 0.45, green: 0.30, blue: 1.0, alpha: 1),
                                       CGColor(red: 0.20, green: 0.10, blue: 0.58, alpha: 1)] as CFArray,
                              locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    ctx.restoreGState()

    // Screen.
    let screen = CGPath(roundedRect: CGRect(x: 220, y: 360, width: 600, height: 400),
                        cornerWidth: 44, cornerHeight: 44, transform: nil)
    ctx.addPath(screen)
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.95))
    ctx.fillPath()
    // Text lines on the screen.
    ctx.setFillColor(CGColor(red: 0.45, green: 0.30, blue: 1.0, alpha: 0.35))
    for (i, w) in [380.0, 300.0, 340.0].enumerated() {
        let line = CGPath(roundedRect: CGRect(x: 280, y: 660 - Double(i) * 70, width: w, height: 30),
                          cornerWidth: 15, cornerHeight: 15, transform: nil)
        ctx.addPath(line)
        ctx.fillPath()
    }
    // Record dot.
    ctx.setFillColor(CGColor(red: 1, green: 0.30, blue: 0.37, alpha: 1))
    ctx.fillEllipse(in: CGRect(x: 718, y: 658, width: 64, height: 64))

    // Camera bubble with a white ring and a person silhouette.
    let bubble = CGRect(x: 170, y: 170, width: 300, height: 300)
    ctx.setFillColor(.white)
    ctx.fillEllipse(in: bubble)
    ctx.setFillColor(CGColor(red: 1, green: 0.30, blue: 0.37, alpha: 1))
    ctx.fillEllipse(in: bubble.insetBy(dx: 18, dy: 18))
    ctx.saveGState()
    ctx.addEllipse(in: bubble.insetBy(dx: 18, dy: 18))
    ctx.clip()
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.95))
    ctx.fillEllipse(in: CGRect(x: 270, y: 300, width: 100, height: 100))
    ctx.fillEllipse(in: CGRect(x: 215, y: 160, width: 210, height: 170))
    ctx.restoreGState()

    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    return rep.representation(using: .png, properties: [:])!
}

let entries: [(String, Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256), ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]
for (name, px) in entries {
    try render(px).write(to: outDir.appendingPathComponent("\(name).png"))
}
